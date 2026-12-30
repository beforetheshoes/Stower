import Foundation
import StowerData
@testable import StowerFeature
import SwiftSoup
import Testing
import WebKit

/// Guides and manuals run to thousands of sections and footnotes, all linked
/// to one another. Saving one froze the app until iOS closed it.
@Suite
struct LongArticleTests {
    private let sourceURL = URL(string: "https://www.example.com/guide")!

    /// A guide with a table of contents, and a footnote in every section.
    private func guide(sections: Int, script: String = "") -> String {
        let numbers = 1...sections
        let contents = numbers.map { "<li><a href=\"#section-\($0)\">Part \($0) of the guide</a></li>" }
        let body = numbers.map { number in
            """
            <h2 id="section-\(number)">Part \(number) of the guide</h2>
            <p>The surveyor cut mark number \(number) into the wall, and measured every height from it, \
            as the notes say.<sup id="ref-\(number)"><a href="#note-\(number)">\(number)</a></sup></p>
            """
        }
        let notes = numbers.map {
            "<li id=\"note-\($0)\">What the surveyor wrote of mark \($0) that evening. <a href=\"#ref-\($0)\">Back</a></li>"
        }
        return """
            <!doctype html><html><head><title>The surveyor's guide</title></head><body><article><h1>The surveyor's guide</h1>
            <p>What follows is everything that is known of the marks, in the order in which they were cut.</p>
            <ul>\(contents.joined())</ul>\(body.joined())<ol>\(notes.joined())</ol></article><script>\(script)</script></body></html>
            """
    }

    /// Processor time, which other tests running beside this one do not add to.
    private func processorTime(_ work: () throws -> Void) rethrows -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        try work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000_000_000
    }

    @Test(arguments: [
        ("Mark one", "Mark one"),
        ("  Mark \t\r\n one\n", "Mark one"),
        ("Mark\u{A0}one¶ \u{204B}\u{2761}", "Mark one"),
        ("Ma\u{200B}rk &amp; \u{FEFF}höhe", "Mark & höhe"),
        ("Mark  one", "Mark one"),
    ])
    func textIsCleaned(text: String, expected: String) {
        #expect(cleanText(text) == expected)
    }

    // MARK: - Links within the article

    /// Four times the guide is four times the work. It was sixteen, as every
    /// link had the whole article read again.
    @Test(.timeLimit(.minutes(2)))
    func theWorkGrowsWithTheArticleAndNoFaster() throws {
        func work(sections: Int) throws -> Double {
            let html = guide(sections: sections)
            return try processorTime {
                let extraction = try RenderedArticleExtractor.extract(renderedHTML: html, sourceURL: sourceURL)
                #expect(extraction.readerHTML.contains("href=\"#note-\(sections)\""))
            }
        }
        _ = try work(sections: 10)
        let short = try work(sections: 150)
        let long = try work(sections: 600)
        #expect(long < short * 8, "\(short) s for the short guide, \(long) s for the long one")
    }

    private func article(_ body: String) throws -> Element {
        let prose = "<p>The surveyor cut a mark into the wall, and measured every height from it that summer.</p>"
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: "<html><head><title>Marks</title></head><body><article>\(prose)\(body)\(prose)</article></body></html>",
            sourceURL: sourceURL
        )
        return try #require(try SwiftSoup.parse(extraction.readerHTML).select("#stower-reader-article").first())
    }

    @Test
    func linksToPartsOfTheArticleStayInIt() throws {
        let article = try article("""
            <h2 id="höhe">Heights</h2>
            <p>See <a class="here" href="#h%C3%B6he">heights</a>, <a class="gone" href="#widths">widths</a> \
            and <a class="case" href="#HÖHE">HEIGHTS</a> in the same guide.</p>
            """)
        let here = try #require(try article.select("a").first())
        #expect(try here.attr("href") == "#h%C3%B6he")
        #expect(!here.hasAttr("target"))
        #expect(!here.hasAttr("rel"))
        for link in try article.select("a").array().dropFirst() {
            #expect(try link.attr("href").hasPrefix("https://www.example.com/guide#"))
            #expect(try link.attr("target") == "_blank")
        }
    }

    /// An entry can itself be what another entry leads to. Once it is gone,
    /// so is the reason to keep the other.
    @Test
    func anEntryThatLedToARemovedEntryIsRemovedToo() throws {
        let article = try article("""
            <ul class="toc"><li><a href="#entry">To the entry</a></li><li id="entry"><a href="#lost">To nothing</a></li>\
            <li><a href="#kept">To a section</a><ul id="inner"><li><a href="#lost-too">To nothing either</a></li></ul></li></ul>
            <h2 id="kept">A section</h2><p>It also says something of <a href="#inner">the list above</a> in passing.</p>
            """)
        #expect(try article.select("li").array().map { try $0.text() } == ["To a section"])
        #expect(try article.select("p a").first()?.attr("href") == "https://www.example.com/guide#inner")
    }

    // MARK: - Memory

    private struct Remembered {
        weak var element: Element?
        let name: String
    }

    /// SwiftSoup keeps what a query found with the element that was asked,
    /// so one that finds itself is never let go, nor is anything in it. Every
    /// long article saved left hundreds of megabytes in use.
    @Test
    func anArticleIsLetGoOnceItIsRead() throws {
        let extras = """
            <ul class="toc"><li id="entry"><a href="#lost">To nothing</a></li><li><a href="#section-1">To a section</a></li></ul>
            <figure><img src="wall.jpg" width="800" height="600"><figcaption>The wall, with its mark.</figcaption></figure>
            <p><strong>What came next</strong></p><p>They walked on.</p><p><strong>What came after</strong></p><p>They rested.</p>
            <div class="heading">In this guide</div><img src="mark.jpg" width="800" height="600"><p></p><ul><li></li></ul>
            <h3>Related stories</h3><p><a href="/other">Another wall</a></p><a href="/third">A third wall</a>
            """
        let html = guide(sections: 5).replacingOccurrences(of: "</article>", with: extras + "</article>")
        var remembered = [Remembered]()
        try {
            let document = try SwiftSoup.parse(html, sourceURL.absoluteString)
            let article = try #require(try document.select("article").first())
            remembered = try document.getAllElements().array().map { Remembered(element: $0, name: $0.tagName()) }
            try RenderedArticleExtractor.markCaptions(in: article, from: document)
            try RenderedArticleExtractor.removeSiteParts(article)
            try RenderedArticleExtractor.removePageControls(article, sourceURL: sourceURL)
            try RenderedArticleExtractor.removeFurniture(article, facts: .init(title: "The surveyor's guide", hasDate: false), sourceURL: sourceURL)
            try RenderedArticleExtractor.settleShapes(article)
            try RenderedArticleExtractor.settleInternalLinks(article, sourceURL: sourceURL)
            _ = try parseBlocks(root: article, baseURL: sourceURL)
        }()
        #expect(remembered.count > 50)
        let kept = remembered.filter { $0.element != nil }.map(\.name)
        #expect(kept.isEmpty)
    }

    // MARK: - While it is saved

    private func removeStaged(_ captured: CapturedWebArticle) {
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
    }

    private static let keepsChanging = """
        setInterval(() => {
          const paragraph = document.createElement('p');
          paragraph.textContent = 'Then the surveyor walked on to the next wall, and cut another mark.';
          document.querySelector('article').append(paragraph);
        }, 100);
        """

    #if os(macOS)
    /// The app has to answer touches, and iOS when it asks it to quit,
    /// however long an article takes to read.
    ///
    /// Measured in a process of its own: other tests keep the main thread of
    /// this one busy for seconds at a time.
    @Test(.timeLimit(.minutes(3)))
    func theAppAnswersWhileALongArticleIsSaved() async {
        // Swift Testing waits for the other process without giving up its
        // thread. While any `TestStore` exists that would be the main thread,
        // and every test that shows a page would stand still until the article
        // is saved, so the wait gets threads of its own.
        await withTaskExecutorPreference(ThreadsOfItsOwn()) {
            await #expect(processExitsWith: .success) {
                try await LongArticleTests().saveALongArticle()
            }
        }
    }

    private final class ThreadsOfItsOwn: TaskExecutor {
        private let queue = DispatchQueue(label: "LongArticleTests", attributes: .concurrent)

        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }
    #endif

    @MainActor
    private func saveALongArticle() async throws {
        let html = guide(sections: 500, script: Self.keepsChanging)
        let address = sourceURL
        let clock = ContinuousClock()
        let extraction = try await Task.detached {
            try clock.measure { _ = try RenderedArticleExtractor.extract(renderedHTML: html, sourceURL: address) }
        }.value

        let site = try LocalSite(["/": .init(body: html)])
        let start = try await site.start()
        defer { site.stop() }
        let longestWait = Task { @MainActor in
            var longest = Duration.zero
            while !Task.isCancelled {
                let asked = clock.now
                try? await Task.sleep(for: .milliseconds(10))
                longest = max(longest, asked.duration(to: clock.now))
            }
            return longest
        }
        let captured = try await WebArticleCaptureClient.live.capture(start)
        removeStaged(captured)
        longestWait.cancel()
        let waited = await longestWait.value
        #expect(captured.ingestion.plainText.contains("mark number 500"))
        #expect(waited < extraction / 2, "The app did not answer for \(waited); reading the article takes \(extraction)")
    }

    /// Going to the Home Screen cancels a save.
    @Test(.timeLimit(.minutes(2)), arguments: [false, true])
    @MainActor
    func aCancelledSaveStops(isStillLoading: Bool) async throws {
        let site = try LocalSite([
            "/": .init(body: guide(sections: 20, script: Self.keepsChanging), isHeldOpen: isStillLoading),
        ])
        let start = try await site.start()
        defer { site.stop() }
        let clock = ContinuousClock()
        let save = Task { try await WebArticleCaptureClient.live.capture(start) }
        while site.requests.value.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(1))
        let cancelled = clock.now
        save.cancel()
        let result = await save.result
        if let captured = try? result.get() {
            removeStaged(captured)
        }
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(cancelled.duration(to: clock.now) < .seconds(5))
    }
}

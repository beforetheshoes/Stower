import Foundation
@testable import StowerFeature
import Testing

/// Pages that are still busy when they are saved, and whether that is said of
/// the copy. These wait as long as a person would, so they are apart from the
/// other captures, which would otherwise wait for them.
@Suite(.serialized)
struct UnfinishedPageCaptureTests {
    /// On a busy device every question put to the page takes long to answer.
    /// That says nothing about the page, which stands still.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatAnswersSlowlyIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            const start = Date.now();
            const timer = setInterval(() => {
              const end = Date.now() + 1300;
              while (Date.now() < end) {}
              if (Date.now() - start > 9000) clearInterval(timer);
            }, 1);
            """)
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureClient.live.capture(address)
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.processingError == nil)
        #expect(captured.ingestion.processingState == .ready)
    }

    /// Ads bring in one script after another, each in a frame nobody sees.
    /// The article was finished long before.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageWhoseAdsKeepLoadingIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            setInterval(() => {
              const script = document.createElement('script');
              script.textContent = 'window.ad = ' + Date.now();
              document.head.append(script);
              const frame = document.createElement('iframe');
              frame.style.display = 'none';
              document.body.append(frame);
            }, 100);
            """)
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureClient.live.capture(address)
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.processingError == nil)
        #expect(captured.ingestion.processingState == .ready)
    }

    /// Ad slots in and around the article are filled again and again, and a
    /// player counts the seconds. None of it is part of the article.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatOnlyChangesAroundItsArticleIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            const add = (parent, name, className) => {
              const element = document.createElement(name);
              element.className = className;
              return parent.appendChild(element);
            };
            const slot = add(document.querySelector('article'), 'div', 'advertisement');
            const sidebar = add(document.body, 'aside', 'sidebar');
            const clock = add(document.body, 'div', 'player-time');
            let ticks = 0;
            setInterval(() => {
              ticks += 1;
              clock.textContent = 'Playing for ' + 'a while, '.repeat(ticks);
              for (const parent of [slot, sidebar]) add(parent, 'span', 'offer').textContent = 'Buy this now';
            }, 100);
            """)
        let captured = try await capture(["/": page])
        #expect(captured.processingError == nil)
        #expect(captured.processingState == .ready)
        #expect(captured.plainText.contains("The surveyor cut a mark"))
        #expect(!captured.plainText.contains("Buy this now"))
    }

    /// One ad and one tracker that never answer keep the page loading long
    /// after the article is there.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageKeptLoadingByItsAdsIsNotCalledUnfinished() async throws {
        let page = pageOfText(script: """
            const frame = document.createElement('iframe');
            frame.src = '/ad';
            const tracker = new Image(1, 1);
            tracker.src = '/tracker?a=1&b=2';
            document.body.append(frame, tracker);
            """)
        let unanswered = LocalSite.Page(isHeldOpen: true)
        let captured = try await capture(["/": page, "/ad": unanswered, "/tracker?a=1&b=2": unanswered])
        #expect(captured.processingError == nil)
        #expect(captured.processingState == .ready)
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageWhoseTextIsCutOffIsSavedAsUnfinished() async throws {
        var page = pageOfText(script: "")
        page.body = try #require(page.body.components(separatedBy: "</article>").first)
        page.isHeldOpen = true
        let captured = try await capture(["/": page])
        #expect(captured.processingError?.contains("did not finish loading") == true)
        #expect(captured.processingState == .partial)
        #expect(captured.plainText.contains("The surveyor cut a mark"))
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatNeverStopsChangingIsSavedAsUnfinished() async throws {
        let page = pageOfText(script: """
            setInterval(() => {
              const paragraph = document.createElement('p');
              paragraph.textContent = 'Then the surveyor walked on to the next wall, and cut another mark.';
              document.querySelector('article').append(paragraph);
            }, 100);
            """)
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureClient.live.capture(address)
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.processingState == .partial)
        #expect(captured.ingestion.processingError?.contains("kept changing") == true)
    }
}

/// By itself, because it takes every wait there is for a photo, one after
/// another.
struct UnansweredPhotoCaptureTests {
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func anArticleImageThatNeverArrivesIsReported() async throws {
        let page = pageOfText(script: """
            const photo = new Image(640, 480);
            photo.src = '/photo?a=1&b=2';
            document.querySelector('article p').after(photo);
            """)
        let captured = try await capture(["/": page, "/photo?a=1&b=2": LocalSite.Page(isHeldOpen: true)])
        #expect(captured.processingError == "Some images had not finished loading when the page was saved.")
        #expect(captured.processingState == .partial)
    }
}

private func pageOfText(script: String) -> LocalSite.Page {
    let text = String(repeating: "<p>The surveyor cut a mark into the wall, and measured every height from it.</p>", count: 8)
    return LocalSite.Page(
        headers: ["Content-Type: text/html; charset=utf-8"],
        body: """
            <!doctype html><html><head><title>A busy page</title></head><body>
            <article><h1>A busy page</h1>\(text)</article><script>\(script)</script></body></html>
            """
    )
}

/// Captures a site's first page, giving it a few seconds to load.
@MainActor
private func capture(_ pages: [String: LocalSite.Page]) async throws -> IngestionResult {
    let site = try LocalSite(pages)
    let address = try await site.start()
    defer { site.stop() }
    let captured = try await WebArticleCaptureSession.capture(address, loadTimeout: .seconds(4))
    try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
    return captured.ingestion
}

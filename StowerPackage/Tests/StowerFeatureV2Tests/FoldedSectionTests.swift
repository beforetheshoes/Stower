import Foundation
import StowerData
@testable import StowerFeature
import Testing

/// A guide that folds its steps away still says them. What opens a section
/// is on the page for the reader to press; Stower opens it for them.
@MainActor
@Suite(.serialized)
struct FoldedSectionTests {
    private static let paragraph = """
        <p>The keeper wrote down the height of the tide each morning, and after forty years the notebooks filled a wall. Nobody had asked for them, but the harbour was dredged by them, and the bridge was built to clear them.</p>
        """
    private static let styles = "<style>.collapse, .closed { display: none } .open { display: block }</style>"

    private static func document(_ body: String, head: String = "") -> String {
        """
        <!doctype html><html><head><title>Reading the Tide</title>\(styles)\(head)</head><body>\(body)</body></html>
        """
    }

    private static func article(_ body: String, head: String = "") -> String {
        document("<main><h1>Reading the Tide</h1><article><div>\(paragraph)\(paragraph)\(body)</div></article></main>", head: head)
    }

    private func capture(_ html: String) async throws -> CapturedWebArticle {
        let picture = LocalSite.Page(contentType: "image/svg+xml", body: """
            <svg xmlns="http://www.w3.org/2000/svg" width="640" height="400"><rect width="640" height="400"/></svg>
            """)
        let site = try LocalSite(["/post": LocalSite.Page(body: html), "/gauge.svg": picture])
        defer { site.stop() }
        let url = try await site.start().appending(path: "post")
        let captured = try await WebArticleCaptureClient.live.capture(url)
        try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        return captured
    }

    private func headings(in captured: CapturedWebArticle) -> [String] {
        captured.ingestion.document.blocks.compactMap { block -> String? in
            guard case let .heading(_, text) = block else { return nil }
            return text.map { inline in
                guard case let .text(words) = inline else { return "" }
                return words
            }
            .joined()
        }
    }

    // MARK: - A whole page

    /// A city's page: menus with more words than the guide, and the guide's
    /// steps in panels that open one at a time.
    private static let guide: String = {
        let menu = (1...60)
            .map { index in
                """
                <li class="menu-item"><a href="/section/\(index)">Department of Harbour Services, office number \(index)</a>
                <div class="sub collapse"><p>Office \(index) answers questions about moorings, permits, fees and the upkeep of the quay, on every weekday from eight.</p></div></li>
                """
            }
            .joined()
        let steps = (1...7)
            .map { index in
                """
                <div class="card-header panel-heading" id="heading-\(index)"><div class="panel-title">
                <a role="button" data-toggle="collapse" href="#step-\(index)" aria-expanded="false" aria-controls="step-\(index)"> Step \(index) </a>
                </div></div>
                <div role="region" id="step-\(index)" class="card-block panel-collapse collapse" aria-labelledby="heading-\(index)">
                <div class="field field--name-field-accordion-section-body"><p>Instruction \(index): read the gauge, write the number down, wait a quarter of an hour without using any water, and read the gauge again.</p>
                \(index == 6 ? "<img src=\"/gauge.svg\" alt=\"The gauge\">" : "")</div></div>
                """
            }
            .joined()
        return document("""
            <header class="navbar"><nav><ul>\(menu)</ul></nav></header>
            <div role="main" class="main-container"><section class="col-content"><h1 class="page-header">Reading the Tide</h1>
            <article class="node"><div class="content"><div class="field">
            <p>Reading the gauge can save the harbour money. Follow these steps to find out whether the gauge at your mooring is right, at home or away.</p>
            <p>Follow our step-by-step guide to learn more about gauges.</p></div>
            <div class="field--items"><div class="accordion"><div class="card panel">\(steps)</div></div></div></div></article></section></div>
            <footer><nav><ul><li><a href="/contact">Contact</a></li></ul></nav></footer>
            """)
    }()

    @Test(.timeLimit(.minutes(1)))
    func everyFoldedStepOfAGuideIsSavedUnderItsName() async throws {
        let captured = try await capture(Self.guide)
        let text = captured.ingestion.plainText

        for step in 1...7 {
            #expect(text.contains("Instruction \(step): read the gauge"), "Step \(step) is missing")
        }
        #expect(headings(in: captured) == (1...7).map { "Step \($0)" })
        #expect(!text.contains("Harbour Services"))
        #expect(!text.contains("answers questions about moorings"))
        #expect(captured.artifact.warnings.isEmpty)
    }

    /// An article inside the element that is meant for menus.
    @Test(.timeLimit(.minutes(1)))
    func anArticleInsideANavigationElementIsStillFound() async throws {
        let captured = try await capture(Self.document("""
            <nav><ul><li><a href="/a">Moorings</a></li><li><a href="/b">Permits</a></li></ul></nav>
            <div role="navigation"><div class="post"><h2>Reading the Tide</h2>\(Self.paragraph)\(Self.paragraph)\(Self.paragraph)</div></div>
            """))
        #expect(captured.ingestion.plainText.contains("the bridge was built to clear them"))
    }

    // MARK: - Ways to fold

    @Test(.timeLimit(.minutes(1)))
    func sectionsAreOpenedHoweverThePageFoldsThem() async throws {
        let captured = try await capture(Self.article("""
            <div class="faq"><div class="item"><h4><button aria-expanded="true" aria-controls="p0">Already open? <span>−</span></button></h4>
            <div id="p0"><p>Folded zero: the first one is open when the page is.</p></div></div>
            <div class="item"><h4><button aria-expanded="false" aria-controls="p1">Which gauge is it? <span aria-hidden="true">+</span></button></h4>
            <div id="p1" hidden><p>Folded one: the brass gauge at the end of the pier.</p></div></div></div>

            <h3 class="accordion-header"><button class="accordion-button collapsed" data-bs-toggle="collapse" data-bs-target="#p2">When to read it</button></h3>
            <div id="p2" class="collapse"><div><p>Folded two: at slack water, twice a day.</p></div></div>

            <div><button type="button" aria-expanded="false">Who may read it</button></div>
            <div style="display:none"><p>Folded three: anyone who signs the book.</p></div>

            <div role="tablist"><div role="tab" class="closed-title" aria-expanded="false" aria-controls="p4"><a href="">Where to write it</a></div>
            <div role="tabpanel" id="p4" aria-hidden="true" class="closed"><p>Folded four: in the notebook by the door.</p></div></div>

            <div><h4>Why it matters</h4><button aria-expanded="false" aria-controls="p5" aria-label="Expand">+</button></div>
            <div id="p5" style="visibility:hidden"><p>Folded five: the bridge is only just high enough.</p>
            <h5><button aria-expanded="false" aria-controls="p6">How high is that</button></h5>
            <div id="p6" class="closed"><p>Folded six: eleven metres at the highest tide.</p></div></div>

            <div id="p7" class="closed"><p>Folded seven: and that is how the notebooks came to be kept.</p></div>
            <button aria-expanded="false" aria-controls="p7">Read more</button>
            """))
        let text = captured.ingestion.plainText

        for part in ["zero", "one", "two", "three", "four", "five", "six", "seven"] {
            #expect(text.contains("Folded \(part):"), "Section \(part) is missing")
        }
        #expect(headings(in: captured) == [
            "Already open?", "Which gauge is it?", "When to read it", "Who may read it", "Where to write it", "Why it matters", "How high is that",
        ])
        #expect(!text.contains("Read more"))
        // Open in the reader, which has nothing to open them with.
        let reader = try RenderedArticleExtractor.extract(
            renderedHTML: captured.ingestion.sourceHTML,
            sourceURL: #require(URL(string: "https://example.com/post"))
        ).readerHTML
        #expect(reader.contains("Folded six"))
        #expect(!reader.contains("aria-hidden") && !reader.contains(" hidden"))
    }

    /// The words of a video in one box can be more than any one part of the
    /// article around it. They are not the article.
    @Test(.timeLimit(.minutes(1)))
    func aLongFoldIsNotTakenForTheWholeArticle() async throws {
        let parts = ["Dawn", "Morning", "Noon", "Evening", "Dusk", "Midnight"]
            .map { part in
                """
                <div class="topic"><div class="inner"><h2>\(part)</h2><p>\(part) is when the keeper walks to the end of the pier, reads the gauge, and writes the number in the notebook by the door.</p>
                <p>The \(part.lowercased()) reading is compared with the table, and a number that is far from it, high or low, is read a second time.</p>\(Self.paragraph)</div></div>
                """
            }
            .joined()
        let transcript = String(repeating: "<p>Spoken: well, hello, and welcome to the pier, where we have, as you can see, a gauge, a notebook, a door, and a keeper.</p>", count: 25)
        let captured = try await capture(Self.document("""
            <main><h1>Reading the Tide</h1><div class="topic"><div class="inner"><h2>The film</h2><button aria-expanded="false" aria-controls="words">Show transcript</button>
            <div id="words" class="closed"><div>\(transcript)</div></div></div></div>\(parts)</main>
            """))
        #expect(captured.ingestion.plainText.contains("when the keeper walks to the end of the pier"), "\(captured.ingestion.plainText)")
    }

    // MARK: - What stays out

    @Test(.timeLimit(.minutes(1)))
    func whatElseAPageHidesStaysOut() async throws {
        let captured = try await capture(Self.article("""
            <div class="tools"><button aria-expanded="false" aria-controls="n1">Options</button>
            <div id="n1" class="closed" style="position:absolute"><p>Junk one: print this page, or send it to the harbour office.</p></div></div>
            <button aria-expanded="false" aria-haspopup="true" aria-controls="n2">Offices</button><ul id="n2" class="closed"><li>Junk two: the northern office.</li></ul>
            <nav><button aria-expanded="false" aria-controls="n3">Departments</button><div id="n3" class="closed"><p>Junk three: moorings and permits.</p></div></nav>
            <button aria-expanded="false" aria-controls="n4">Terms</button><div id="n4" role="dialog" class="closed"><p>Junk four: the terms of the harbour board.</p></div>

            <p>Which gauge is the oldest one in the harbour?</p>
            <button aria-expanded="false" aria-controls="n5">Show answer</button><div id="n5" class="closed"><p>Junk five: the brass one.</p></div>
            <div class="game"><p>How many metres is the bridge?</p><label><input type="radio" name="q"> Nine</label><label><input type="radio" name="q"> Eleven</label>
            <button aria-expanded="false" aria-controls="n6">Eleven, or nine?</button><div id="n6" class="closed"><p>Junk six: not quite, it is eleven.</p></div></div>

            <div><button role="tab" aria-expanded="true" aria-controls="t1">Metres</button><button role="tab" aria-expanded="false" aria-controls="n7">Feet</button></div>
            <div id="t1"><p>The bridge stands eleven metres above the water.</p></div><div id="n7" class="closed"><p>Junk seven: the bridge stands thirty-six feet above the water.</p></div>

            <div class="closed"><button aria-expanded="false" aria-controls="n8">On a phone</button></div><div id="n8" class="closed"><p>Junk eight: the version for telephones.</p></div>
            <button aria-expanded="false" aria-controls="n9">In short</button><div id="n9" class="closed">\(Self.paragraph)</div>
            <button aria-expanded="false" aria-controls="n10">Sign in for more</button><div id="n10" class="closed"><p>Junk ten: enter the address you registered with.</p></div>
            <button aria-expanded="false" aria-controls="n11">Share</button><div id="n11" class="closed"><ul><li><a href="/x">Junk eleven</a></li><li><a href="/y">By letter</a></li></ul></div>
            <button aria-expanded="false" aria-controls="n12">Comments (2)</button><div id="n12" class="closed"><p>Junk twelve: first!</p></div>
            <div class="closed"><p>Junk thirteen: nothing on the page opens this.</p></div>
            """))
        let text = captured.ingestion.plainText

        #expect(!text.contains("Junk"), "\(text)")
        for label in ["Options", "Offices", "Departments", "Terms", "answer", "Feet", "On a phone", "In short", "Sign in", "Share", "Comments"] {
            #expect(!text.contains(label), "\(label) is in the article")
        }
        #expect(text.contains("eleven metres above the water"))
        #expect(text.components(separatedBy: "the bridge was built to clear them").count == 3)
        #expect(headings(in: captured).isEmpty)
    }

    private static let remainder = """
        <button aria-expanded="false" aria-controls="rest">Continue reading</button>
        <div id="rest" class="closed">\(String(repeating: "<p>Withheld: the harbour board kept its own figures, and for a decade nobody compared the two sets of numbers.</p>", count: 4))</div>
        """

    /// The button is there for members; it does nothing for anyone else.
    @Test(.timeLimit(.minutes(1)))
    func aRemainderForSubscribersIsNotAFoldedSection() async throws {
        let offer = "<div><p>Already a subscriber? <a href=\"/account\">Sign in here</a></p></div>"
        let captured = try await capture(Self.article(Self.remainder + offer))
        #expect(!captured.ingestion.plainText.contains("Withheld"))
        #expect(captured.artifact.warnings == [MembersOnlyWall.partialArticleWarning])
    }

    @Test(.timeLimit(.minutes(1)))
    func anArticleThatIsNotFreeKeepsItsFoldsClosed() async throws {
        let captured = try await capture(Self.article(
            Self.remainder,
            head: "<script type=\"application/ld+json\">{\"@type\":\"NewsArticle\",\"isAccessibleForFree\":false}</script>"
        ))
        #expect(!captured.ingestion.plainText.contains("Withheld"))
    }

    /// Questions folded away at the end look like a remainder that is
    /// withheld, and many a site has something to sell beside them.
    @Test(.timeLimit(.minutes(1)))
    func questionsAtTheEndAreNotTakenForAWithheldRemainder() async throws {
        let questions = (1...4)
            .map { index in
                """
                <h3><button aria-expanded="false" aria-controls="q\(index)">What is question \(index)?</button></h3>
                <div id="q\(index)" class="closed"><p>Folded \(index): the answer takes a sentence or two, as answers at the end of an article usually do.</p></div>
                """
            }
            .joined()
        let captured = try await capture(Self.article(
            questions + "<div><div>Start your free trial</div><a href=\"/signup\">Sign up</a></div>"
        ))
        #expect(captured.artifact.warnings.isEmpty)
        #expect(headings(in: captured) == (1...4).map { "What is question \($0)?" })
        #expect(captured.ingestion.plainText.contains("Folded 4"))
    }
}

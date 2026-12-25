import CoreGraphics
import Foundation
import ImageIO
import StowerData
@testable import StowerFeature
import SwiftSoup
import Testing

/// Stories told with charts and scenes that the page draws itself. Reader
/// View has neither the page's scripts nor its styles, so what they drew is
/// saved as pictures.
@Suite(.serialized)
struct DrawnFigureTests {
    /// What a capture saved, taken apart.
    private struct Saved {
        var ingestion: IngestionResult
        var reader: Document
        var original: Document
        let pictures: [String: Data]

        /// The article in order: the first word of each paragraph, and
        /// "picture" for each saved picture.
        func outline() throws -> [String] {
            try reader.select("#stower-reader-article").select("p, img, svg").array().compactMap { element in
                switch element.tagName() {
                case "img":
                    return pictures[try element.attr("src")] == nil ? "missing" : "picture"
                case "svg":
                    return "drawing"
                default:
                    return try element.text().split(separator: " ").first.map(String.init)
                }
            }
        }

        /// The colour at the middle of each picture, in order.
        func colors() throws -> [String] {
            try reader.select("#stower-reader-article img").array().map { image in
                try DrawnFigureTests.color(of: #require(pictures[try image.attr("src")]))
            }
        }
    }

    private static func color(of picture: Data) throws -> String {
        let source = try #require(CGImageSourceCreateWithData(picture as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let middle = CGPoint(x: image.width / 2, y: image.height / 2)
        context.draw(image, in: CGRect(x: -middle.x, y: -middle.y, width: CGFloat(image.width), height: CGFloat(image.height)))
        let names: [(String, [UInt8])] = [
            ("red", [255, 0, 0]), ("green", [0, 128, 0]), ("blue", [0, 0, 255]), ("white", [255, 255, 255]), ("black", [0, 0, 0]),
        ]
        func distance(_ color: [UInt8]) -> Int { zip(color, pixel).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }
        return names.min { distance($0.1) < distance($1.1) }?.0 ?? ""
    }

    private static func prose(_ words: [String]) -> String {
        words.map { "<p>\($0) the surveyor cut a mark into the wall of the lock house, and measured every height in the valley from it for years.</p>" }
            .joined(separator: "\n")
    }

    private static func page(body: String, style: String = "", script: String = "") -> LocalSite.Page {
        LocalSite.Page(body: """
            <!doctype html><html><head><title>How the valley was measured</title><style>\(style)</style></head>
            <body><main><h1>How the valley was measured</h1>\(body)</main><script>\(script)</script></body></html>
            """)
    }

    @MainActor
    private func capture(_ page: LocalSite.Page, as savedID: UUID? = nil) async throws -> Saved {
        let site = try LocalSite(["/": page])
        let address = try await site.start()
        defer { site.stop() }
        let captured = try await WebArticleCaptureSession.capture(address)
        let itemID = savedID ?? UUID()
        defer {
            if savedID == nil { AssetArchiver.deleteArchive(for: itemID) }
            try? FileManager.default.removeItem(at: captured.artifact.stagedPackageURL.deletingLastPathComponent())
        }
        try ArticleCapturePackage.install(captured.artifact, for: itemID)
        func archive(original: Bool) throws -> (Document, [String: Data]) {
            let url = try #require(ArticleCapturePackage.archiveURL(for: itemID, original: original))
            let data = try Data(contentsOf: url)
            let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            let main = try #require((plist["WebMainResource"] as? [String: Any])?["WebResourceData"] as? Data)
            let resources = plist["WebSubresources"] as? [[String: Any]] ?? []
            let saved = resources.compactMap { resource -> (String, Data)? in
                guard let url = resource["WebResourceURL"] as? String, let data = resource["WebResourceData"] as? Data else { return nil }
                return (url, data)
            }
            return (try SwiftSoup.parse(#require(String(bytes: main, encoding: .utf8))), Dictionary(saved) { first, _ in first })
        }
        let reader = try archive(original: false)
        return Saved(
            ingestion: captured.ingestion,
            reader: reader.0,
            original: try archive(original: true).0,
            pictures: reader.1
        )
    }

    // MARK: - A story behind a button

    /// The Pudding keeps its story hidden until a game has been played.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aStoryHiddenUntilAButtonIsPressedIsSavedInBothViews() async throws {
        let saved = try await capture(Self.page(
            body: """
                <section id="intro">\(Self.prose(["Before"]))<button>skip to results</button></section>
                <section id="post">\(Self.prose((1...9).map { "Afterwards\($0)" }))</section>
                """,
            style: "#post { display: none }"
        ))
        #expect(try saved.outline() == ["Before"] + (1...9).map { "Afterwards\($0)" })
        let post = try #require(try saved.original.select("#post").first())
        #expect(try post.attr("style").contains("display"))
        #expect(saved.ingestion.processingState == .ready)
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func hiddenTextThatIsNotTheStoryStaysHidden() async throws {
        let long = Self.prose((1...14).map { "Cookies\($0)" })
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose((1...6).map { "Visible\($0)" }))
                <div class="closed cookie-preferences">\(long)</div>
                <div class="closed" role="dialog">\(long)</div>
                <div class="closed" id="second-edition">\(Self.prose((1...6).map { "Other\($0)" }))</div>
                """,
            style: ".closed { display: none }"
        ))
        #expect(!saved.ingestion.plainText.contains("Cookies"))
        #expect(!saved.ingestion.plainText.contains("Other1"))
        #expect(try saved.original.select("[style*=display]").isEmpty())
    }

    // MARK: - Figures

    private static let cells = (0..<25).map { _ in "<div class=\"cell\"></div>" }.joined()

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func figuresThePageDrawsAreSavedAsPicturesWhereTheyStood() async throws {
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose(["One", "Two"]))
                <figure><div class="grid">\(Self.cells)</div><figcaption>The lawn, from above.</figcaption></figure>
                \(Self.prose(["Three", "Four"]))
                <div class="chart"><canvas id="canvas" width="400" height="200"></canvas></div>
                \(Self.prose(["Five", "Six"]))
                <div class="chart"><svg width="400" height="200" viewBox="0 0 400 200"><rect class="bar" x="100" width="200" height="200"></rect></svg></div>
                \(Self.prose(["Seven", "Eight"]))
                """,
            style: """
                .grid { display: grid; grid-template-columns: repeat(5, 1fr); gap: 5px; width: 320px }
                .cell { height: 60px; background: green }
                .bar { fill: red }
                """,
            script: """
                const context = document.getElementById('canvas').getContext('2d');
                context.fillStyle = 'white'; context.fillRect(0, 0, 400, 200);
                context.fillStyle = 'blue'; context.fillRect(100, 0, 200, 200);
                """
        ))
        #expect(try saved.outline() == ["One", "Two", "picture", "Three", "Four", "picture", "Five", "Six", "picture", "Seven", "Eight"])
        #expect(try saved.colors() == ["green", "blue", "red"])
        #expect(try saved.reader.select("figcaption").array().map { try $0.text() } == ["The lawn, from above."])
        #expect(saved.ingestion.processingState == .ready, "\(saved.ingestion.processingError ?? "")")
        // A picture is no wider than the page showed it, and sharp.
        let image = try #require(try saved.reader.select("img").first())
        #expect(try image.attr("width") == "320")
        #expect(try image.attr("height") == "320")
    }

    /// Nothing is animated in a page that is not on a screen: no frame is
    /// ever asked for, and no transition ends.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aChartIsSavedOnceItHasFinishedDrawing() async throws {
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose((1...5).map { "Above\($0)" }))
                <figure id="chart"><div id="plot"></div></figure>
                \(Self.prose((1...5).map { "Below\($0)" }))
                """,
            style: """
                #plot { width: 400px; height: 200px; position: relative }
                #plot div { position: absolute; bottom: 0; width: 40px; height: 100%; background: white; transition: background-color 2s }
                #plot.ready div { background: red } #plot.done div { background: blue; transition: none }
                """,
            script: """
                const plot = document.getElementById('plot');
                new IntersectionObserver(([entry], observer) => {
                  if (!entry.isIntersecting || plot.children.length) return;
                  let frames = 0;
                  const draw = () => {
                    if (++frames < 5) return requestAnimationFrame(draw);
                    for (let i = 0; i < 10; i++) {
                      const bar = document.createElement('div');
                      bar.style.left = i * 44 + 'px';
                      plot.append(bar);
                    }
                    plot.firstChild.getBoundingClientRect();
                    plot.addEventListener('transitionend', () => plot.classList.add('done'));
                    requestAnimationFrame(() => plot.classList.add('ready'));
                  };
                  requestAnimationFrame(draw);
                }).observe(plot);
                """
        ))
        #expect(try saved.outline().filter { $0 == "picture" }.count == 1)
        #expect(try saved.colors() == ["blue"])
    }

    /// Twelve small lawns in rows are one figure, not twelve pages of it.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func smallFiguresSideBySideAreOnePicture() async throws {
        let lawn = "<div class=\"lawn\"><small>27 people</small><figure><div class=\"grid\">\(Self.cells)</div></figure></div>"
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose(["One", "Two", "Three"]))
                <div class="lawns">\(String(repeating: lawn, count: 6))</div>
                \(Self.prose(["Four", "Five", "Six"]))
                """,
            style: """
                .lawns { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px }
                .grid { display: grid; grid-template-columns: repeat(5, 1fr); gap: 4px } .cell { height: 25px; background: green }
                figure { margin: 0 }
                """
        ))
        #expect(try saved.outline() == ["One", "Two", "Three", "picture", "Four", "Five", "Six"])
        #expect(!saved.ingestion.plainText.contains("27 people"))
    }

    /// Titles and scales are often set outside the chart's own box.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func labelsAroundAChartAreInItsPicture() async throws {
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose(["One", "Two", "Three", "Four"]))
                <figure><div class="title">Height above the sea</div><svg width="300" height="200" viewBox="0 0 300 200">
                <rect class="bar" x="50" width="200" height="200"></rect><text x="100" y="225">1801</text></svg></figure>
                \(Self.prose(["Five", "Six", "Seven", "Eight"]))
                """,
            style: "figure { margin: 60px 0; position: relative; height: 200px; width: 300px } svg { overflow: visible } .bar { fill: red } .title { position: absolute; top: -30px }"
        ))
        let image = try #require(try saved.reader.select("img").first())
        #expect(try Int(image.attr("height")) ?? 0 > 240)
        #expect(!saved.ingestion.plainText.contains("1801"))
    }

    /// Many charts are drawn for the width the page had when it loaded.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aChartThatCannotBeNarrowedIsNotCutOff() async throws {
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose(["One", "Two", "Three", "Four"]))
                <div class="chart"><svg width="800" height="300"><rect class="left" width="300" height="300"></rect><rect class="right" x="350" width="450" height="300"></rect></svg></div>
                \(Self.prose(["Five", "Six", "Seven", "Eight"]))
                """,
            style: ".chart { overflow: hidden } .left { fill: green } .right { fill: red }"
        ))
        let image = try #require(try saved.reader.select("img").first())
        #expect(try Int(image.attr("width")) ?? 0 >= 800)
        #expect(try saved.colors() == ["red"])
    }

    /// A game cannot be played in a saved article, so its instructions go.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func theButtonsOfAGameNobodyPlayedLeaveNothingBehind() async throws {
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose(["One", "Two"]))
                <p>Try it yourself.</p>
                <div class="game"><span>move: 1</span><figure></figure><button>Start</button><p>use the arrow keys to move</p></div>
                \(Self.prose(["Three", "Four"]))
                <div class="grid">\(Self.cells)</div>
                \(Self.prose(["Five", "Six"]))
                """,
            style: ".game { width: 300px } figure { height: 300px; margin: 0; background: green } .grid { display: grid; grid-template-columns: repeat(5, 1fr); gap: 5px } .cell { height: 40px; background: red }"
        ))
        #expect(try saved.outline() == ["One", "Two", "Try", "Three", "Four", "picture", "Five", "Six"])
        #expect(!saved.ingestion.plainText.contains("move"))
    }

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func anExportedBookHasThePictures() async throws {
        let itemID = UUID()
        defer { AssetArchiver.deleteArchive(for: itemID) }
        let page = Self.page(
            body: Self.prose(["One", "Two"]) + "<figure><div class=\"grid\">\(Self.cells)</div></figure>" + Self.prose(["Three", "Four"]),
            style: ".grid { display: grid; grid-template-columns: repeat(5, 1fr); gap: 5px } .cell { height: 40px; background: red }"
        )
        let saved = try await capture(page, as: itemID)
        let address = try #require(saved.ingestion.document.blocks.compactMap { block -> URL? in
            guard case .figure(let media) = block else { return nil }
            #expect(media.caption == nil)
            return URL(string: media.sourceURL)
        }.first)
        #expect(try await DrawnFigures.savedPicture(at: address, for: itemID) == saved.pictures[address.absoluteString])
        #expect(try await DrawnFigures.savedPicture(at: #require(URL(string: "https://example.com/0.png")), for: itemID) == nil)
    }

    // MARK: - Scenes that change as the text scrolls by

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func eachStepOfAScrolledSceneKeepsItsPicture() async throws {
        let colors = ["red", "red", "blue", "green"]
        let steps = colors.enumerated().map { index, color in
            "<div class=\"step\" data-color=\"\(color)\"><p>Step\(index + 1) the surveyor moved the level a little further down the bank.</p></div>"
        }
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose((1...5).map { "Above\($0)" }))
                <div class="scene"><div class="stage"><div class="grid">\(Self.cells)</div></div>
                <div class="steps">\(steps.joined())</div></div>
                \(Self.prose((1...5).map { "Below\($0)" }))
                """,
            style: """
                .scene { position: relative }
                .stage { position: sticky; top: 100px; height: 400px }
                .grid { display: grid; grid-template-columns: repeat(5, 1fr); gap: 5px; width: 400px }
                .cell { height: 75px; background: var(--color, white); transition: background-color 1s }
                .step { min-height: 900px; position: relative; padding-top: 300px }
                .step p { background: black; color: white; width: 300px }
                """,
            script: """
                const observer = new IntersectionObserver((entries) => {
                  for (const entry of entries) {
                    if (entry.isIntersecting) document.querySelector('.grid').style.setProperty('--color', entry.target.dataset.color);
                  }
                }, { rootMargin: '-50% 0px -50% 0px' });
                document.querySelectorAll('.step').forEach((step) => observer.observe(step));
                """
        ))
        #expect(try saved.outline() == (1...5).map { "Above\($0)" }
            + ["Step1", "picture", "Step2", "Step3", "picture", "Step4", "picture"]
            + (1...5).map { "Below\($0)" })
        #expect(try saved.colors() == ["red", "blue", "green"])
    }

    // MARK: - Left alone

    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func drawingsThatNeedNothingFromThePageStayDrawings() async throws {
        let saved = try await capture(Self.page(
            body: """
                \(Self.prose(["One", "Two", "Three"]))
                <figure><svg width="400" height="200" viewBox="0 0 400 200"><rect fill="red" width="400" height="200"></rect><text x="20" y="40">Height</text></svg></figure>
                \(Self.prose(["Four", "Five", "Six"]))
                <button><svg width="300" height="100" viewBox="0 0 30 10"><path d="M0 0h30v10z" style="fill: red"></path></svg></button>
                <div class="ad"><canvas width="300" height="250"></canvas></div>
                <canvas id="empty" width="300" height="250"></canvas>
                \(Self.prose((1...8).map { "More\($0)" }))
                """,
            style: ".ad { width: 300px; height: 250px }",
            script: "const context = document.querySelector('.ad canvas').getContext('2d'); context.fillStyle = 'red'; context.fillRect(50, 50, 100, 100);"
        ))
        #expect(try saved.outline() == ["One", "Two", "Three", "drawing", "Four", "Five", "Six"] + (1...8).map { "More\($0)" })
    }

    /// A short page around a simulation still opens as the page itself.
    @Test(.timeLimit(.minutes(2)))
    @MainActor
    func aPageThatIsMostlyItsDrawingStillOpensAsThePage() async throws {
        let saved = try await capture(Self.page(
            body: Self.prose(["One", "Two", "Three"]) + "<canvas width=\"400\" height=\"300\"></canvas>",
            script: "const context = document.querySelector('canvas').getContext('2d'); context.fillStyle = 'red'; context.fillRect(50, 50, 300, 200);"
        ))
        #expect(saved.ingestion.renderFormat == .webView)
        #expect(try saved.outline() == ["One", "Two", "Three", "picture"])
    }

    // MARK: - What the article is read from

    @Test
    func theSectionAboveTheOneReadabilityPickedIsKept() throws {
        let story = Self.prose((1...8).map { "Story\($0)" })
        let html = """
            <html><body><main><h1>How the valley was measured</h1>
            <section id="intro">\(Self.prose(["Opening"]))</section>
            <section id="post">\(story)</section>
            <section id="more">\(Self.prose(["Elsewhere"]))</section></main></body></html>
            """
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: html,
            sourceURL: try #require(URL(string: "https://example.com/story")),
            readability: MozillaReadabilityResult(title: "How the valley was measured", content: "<div>\(story)</div>", textContent: "")
        )
        #expect(extraction.plainText.hasPrefix("Opening"))
        #expect(extraction.plainText.contains("Story8"))
        #expect(!extraction.plainText.contains("Elsewhere"))
    }

    @Test(arguments: [
        ("The Pudding", "<div class=\"byline\"><p>By <a>Russell Samora</a>, <a>Florina Sutanto</a>, and <a>Sushant Karki</a></p></div>", "Russell Samora, Florina Sutanto, and Sushant Karki"),
        ("The Pudding", "", "The Pudding"),
        ("Arjun Kakkar", "<div class=\"byline\">By the newsroom</div>", "Arjun Kakkar"),
    ])
    func theNamesOnThePageWinOverTheNameOfTheSite(declared: String, byline: String, expected: String) throws {
        let extraction = try RenderedArticleExtractor.extract(
            renderedHTML: """
                <html><head><meta property="og:site_name" content="The Pudding"><meta name="author" content="\(declared)"></head>
                <body><main><h1>How the valley was measured</h1>\(byline)\(Self.prose((1...8).map { "Story\($0)" }))</main></body></html>
                """,
            sourceURL: try #require(URL(string: "https://pudding.cool/story"))
        )
        #expect(extraction.author == expected)
    }
}

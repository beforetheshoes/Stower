#if os(macOS)
import Foundation
import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// Where WebKit puts the pictures of a captured article. Only one in a
/// `figure` used to be centered, and many sites, WordPress among them, put
/// theirs in a plain `div` or paragraph.
@Suite
@MainActor
struct ReaderPicturePlacementTests {
    private static func picture(_ id: String, width: Int = 200) -> String {
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='\(width)' height='40'></svg>"
        return "<img id=\"\(id)\" src=\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())\">"
    }

    private static let article = """
        <p id="words">The text.</p>
        <div class="wp-caption">\(picture("captioned"))<p class="stower-caption">A caption</p></div>
        <p><a href="https://example.com/full.png"><span>\(picture("linked"))</span></a>&nbsp;</p>
        <p>\(picture("first"))<br>\(picture("second"))</p>
        <figure>\(picture("figure"))<figcaption>A caption</figcaption></figure>
        <div>\(picture("wide", width: 2000))</div>
        <p>An icon \(picture("icon", width: 20)) in a sentence.</p>
        <p>\(picture("leading", width: 20)) A sentence after an icon.</p>
        <p>\(picture("left", width: 100)) \(picture("right", width: 100))</p>
        <table><tr><td>\(picture("cell", width: 20))</td><td>A row</td></tr></table>
        """

    @Test(arguments: ReaderJustification.allCases)
    func aPictureByItselfIsCentered(justification: ReaderJustification) async throws {
        var settings = ReaderAppearanceSettings()
        settings.justification = justification
        let places = try await places(settings)

        let words = try #require(places["words"])
        for id in ["captioned", "linked", "first", "second", "figure"] {
            let place = try #require(places[id])
            #expect(place.width == 200, "\(id)")
            #expect(abs(place.midX - words.midX) < 1, "\(id): \(place), text: \(words)")
        }
        #expect(places["wide"]?.minX == words.minX)
        #expect(places["wide"]?.width == words.width)
        let first = try #require(places["first"])
        let second = try #require(places["second"])
        #expect(second.minY >= first.maxY)
    }

    /// An icon in a sentence is part of it, and pictures side by side stay so.
    @Test
    func aPictureWithSomethingBesideItStaysWhereItIs() async throws {
        let places = try await places(ReaderAppearanceSettings())
        let words = try #require(places["words"])
        #expect(try #require(places["icon"]).minX > words.minX + 20)
        #expect(places["leading"]?.minX == words.minX)
        #expect(places["left"]?.minX == words.minX)
        #expect(places["right"]?.minY == places["left"]?.minY)
        #expect(try #require(places["cell"]).midX < words.midX - 100)
    }

    /// Lays the article out as the reader does, and measures its pictures.
    private func places(_ settings: ReaderAppearanceSettings) async throws -> [String: CGRect] {
        let html = """
            <!doctype html><html><head><title>Stains</title></head><body><main id="stower-reader-document">\
            <article id="stower-reader-article">\(Self.article)</article></main></body></html>
            """
        let main: [String: Any] = ["WebResourceData": Data(html.utf8)]
        let archive = try PropertyListSerialization.data(fromPropertyList: ["WebMainResource": main], format: .binary, options: 0)
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(archive))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 800))
        view.loadHTMLString(unpacked.page(styledWith: settings.readerCSS(pageWidth: 900)), baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(20)
        while try await view.evaluateJavaScript("document.readyState + document.images.length") as? String != "complete11",
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let measured = try await view.evaluateJavaScript("""
            Object.fromEntries([...document.querySelectorAll('#words, img')].map((element) => {
              const box = element.getBoundingClientRect();
              return [element.id, [box.x, box.y, box.width, box.height]];
            }))
            """)
        return try #require(measured as? [String: [Double]]).mapValues { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
    }
}
#endif

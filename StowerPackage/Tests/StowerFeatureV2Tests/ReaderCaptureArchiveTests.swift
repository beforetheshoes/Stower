import Foundation
@testable import StowerFeature
import Testing
import WebKit

/// A captured article is opened by unpacking its web archive into plain HTML
/// and serving its saved resources from memory. Anything this gets wrong
/// shows as a missing image or, worse, a request to the network for
/// something the archive already holds.
@Suite
struct ReaderCaptureArchiveTests {
    private func archive(
        html: String,
        resources: [(url: String, mimeType: String)] = [],
        subframes: Int = 0
    ) throws -> Data {
        var main = [String: Any]()
        main["WebResourceData"] = Data(html.utf8)
        main["WebResourceURL"] = "https://example.com/post"
        main["WebResourceMIMEType"] = "text/html"
        main["WebResourceTextEncodingName"] = "UTF-8"
        var plist = [String: Any]()
        plist["WebMainResource"] = main
        plist["WebSubresources"] = resources.enumerated().map { index, resource in
            var saved = [String: Any]()
            saved["WebResourceData"] = Data([UInt8(index)])
            saved["WebResourceURL"] = resource.url
            saved["WebResourceMIMEType"] = resource.mimeType
            return saved
        }
        if subframes > 0 {
            plist["WebSubframeArchives"] = Array(repeating: ["WebMainResource": [:]], count: subframes)
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    @Test
    func savedImagesAreServedFromTheArchiveAndNotTheNetwork() throws {
        let data = try archive(
            html: #"<p>Text</p><img src="https://cdn.example.com/a.png"><img src="https://cdn.example.com/b.jpg">"#,
            resources: [
                ("https://cdn.example.com/a.png", "image/png"),
                ("https://cdn.example.com/b.jpg", "image/jpeg"),
            ]
        )
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))

        #expect(unpacked.html == #"<p>Text</p><img src="stower-capture://resource/0"><img src="stower-capture://resource/1">"#)
        #expect(unpacked.resources["/0"]?.mimeType == "image/png")
        #expect(unpacked.resources["/0"]?.data == Data([0]))
        #expect(unpacked.resources["/1"]?.mimeType == "image/jpeg")
    }

    @Test
    func addressesWrittenWithEscapedAmpersandsAndInStylesAreFound() throws {
        let url = "https://cdn.example.com/a.png?w=10&h=20"
        let data = try archive(
            html: """
                <img src="https://cdn.example.com/a.png?w=10&amp;h=20">
                <div style="background: url(https://cdn.example.com/a.png?w=10&h=20)"></div>
                <div style="background: url(&quot;https://cdn.example.com/a.png?w=10&amp;h=20&quot;)"></div>
                <img srcset="https://cdn.example.com/a.png?w=10&amp;h=20 2x">
                """,
            resources: [(url, "image/png")]
        )
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))

        #expect(!unpacked.html.contains("cdn.example.com"))
        #expect(unpacked.html.components(separatedBy: "stower-capture://resource/0").count == 5)
    }

    @Test
    func linksAndLongerAddressesAreLeftAlone() throws {
        let data = try archive(
            html: """
                <a href="https://cdn.example.com/a.png">Open image</a>
                <img src="https://cdn.example.com/a.png.webp">
                <p>See https://cdn.example.com/a.png/details for more.</p>
                """,
            resources: [("https://cdn.example.com/a.png", "image/png")]
        )
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))

        #expect(!unpacked.html.contains("stower-capture:"))
        // Nothing refers to it, so it is not kept in memory either.
        #expect(unpacked.resources.isEmpty)
    }

    @Test
    func addressesWrittenAboutInTheTextAreLeftAlone() throws {
        let url = "https://cdn.example.com/a.png"
        let prose = """
            <p>The picture is at \(url) and "\(url)", or url(\(url)) in a style. 1 < 2.</p>
            <pre><code>&lt;img src="\(url)"&gt;</code></pre>
            <!-- <img src="\(url)"> -->
            <script>var picture = "\(url)";</script>
            <img alt="\(url)" title='\(url)'>
            """
        let data = try archive(html: prose + #"<IMG SRC='\#(url)'>"#, resources: [(url, "image/png")])
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))

        #expect(unpacked.html == prose + "<IMG SRC='stower-capture://resource/0'>")
    }

    @Test
    func everyWayAPageLoadsAPictureIsServed() throws {
        let url = "https://cdn.example.com/a,b.png"
        func rewritten(_ html: String) throws -> String {
            let data = try archive(html: html, resources: [(url, "image/png")])
            return try #require(ReaderCaptureArchive.unpackNow(data)).html
        }
        let served = "stower-capture://resource/0"
        for (html, expected) in [
            ("<svg><image href=\"\(url)\"></image></svg>", "<svg><image href=\"\(served)\"></image></svg>"),
            ("<svg><image xlink:href=\"\(url)#part\"/></svg>", "<svg><image xlink:href=\"\(served)#part\"/></svg>"),
            ("<svg><a href=\"\(url)\"></a></svg>", "<svg><a href=\"\(url)\"></a></svg>"),
            ("<video poster=\"\(url)\" controls></video>", "<video poster=\"\(served)\" controls></video>"),
            ("<img src=\(url)>", "<img src=\(served)>"),
            // An icon saved without a size would fill the page.
            (
                "<svg viewBox=\"0 0 40 40\"><svg viewBox=\"0 0 9 9\"></svg></svg>",
                "<svg viewBox=\"0 0 40 40\" width=\"1.25em\"><svg viewBox=\"0 0 9 9\"></svg></svg>"
            ),
            ("<svg width=\"300\" viewBox=\"0 0 40 40\"></svg>", "<svg width=\"300\" viewBox=\"0 0 40 40\"></svg>"),
            ("<svg viewBox=\"0 0 40 40\"><text>1</text></svg>", "<svg viewBox=\"0 0 40 40\"><text>1</text></svg>"),
            ("<svg viewBox=\"0 0 640 400\"></svg>", "<svg viewBox=\"0 0 640 400\"></svg>"),
            (
                "<source srcset=\"\(url) 1x, \(url) 2x, https://other.example/c.png 3x\">",
                "<source srcset=\"\(served) 1x, \(served) 2x, https://other.example/c.png 3x\">"
            ),
            ("<source srcset=\"\(url), \(url) 2x\">", "<source srcset=\"\(served), \(served) 2x\">"),
            (
                "<style>a > b { background: URL( '\(url)' ) }</style><p>\(url)</p>",
                "<style>a > b { background: URL( '\(served)' ) }</style><p>\(url)</p>"
            ),
        ] {
            #expect(try rewritten(html) == expected)
        }
    }

    /// A page is shown once it has loaded, and must not wait for a server.
    @Test
    func aPictureThatWasNotSavedIsNotWaitedFor() throws {
        let html = """
            <img src="https://cdn.example.com/a.png" loading="lazy"><img src="https://slow.example/b.png" alt="B">\
            <img src="https://slow.example/c.png" loading="eager"/><img src="data:image/gif;base64,R0lG">
            """
        let data = try archive(html: html, resources: [("https://cdn.example.com/a.png", "image/png")])
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))

        #expect(
            unpacked.html == """
                <img src="stower-capture://resource/0" ><img src="https://slow.example/b.png" alt="B" loading="lazy">\
                <img src="https://slow.example/c.png" / loading="lazy"><img src="data:image/gif;base64,R0lG">
                """
        )
    }

    @Test
    func markupThatStopsShortIsCopiedAsItIs() throws {
        for html in ["<", "<img", "<img src", "<img src=", "<img src=\"x", "<!-- x", "<style>a", "<p>é</p><a b='", ""] {
            let unpacked = try #require(ReaderCaptureArchive.unpackNow(try archive(html: html)))
            #expect(unpacked.html == html)
        }
    }

    /// The page is not on the origin its saved pictures are served from.
    @MainActor
    @Test
    func picturesThatAskForACrossOriginCheckAreShown() async throws {
        let pixel = try #require(
            Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
        )
        let attributes = ["", "crossorigin", "crossorigin=\"anonymous\"", "crossorigin='use-credentials'"]
        let url = "https://cdn.example.com/a.png"
        let html = attributes.map { "<img \($0) src=\"\(url)\">" }.joined()
        var unpacked = try #require(ReaderCaptureArchive.unpackNow(try archive(html: html, resources: [(url, "image/png")])))
        unpacked.resources["/0"]?.data = pixel

        let handler = ReaderCaptureSchemeHandler()
        handler.serve(unpacked.resources)
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[try #require(URLScheme(ReaderCaptureArchive.scheme))] = handler
        let page = WebPage(configuration: configuration)
        for try await event in page.load(
            Data(unpacked.html.utf8),
            mimeType: "text/html",
            characterEncoding: .utf8,
            baseURL: try #require(URL(string: "https://example.com/post"))
        ) where event == .finished {
            break
        }
        let widths = try await page.callJavaScript("return Array.from(document.images).map(i => i.naturalWidth).join();")
        #expect(widths as? String == "1,1,1,1")
    }

    /// An iPad shrinks a page that is wider than the screen when it loads,
    /// and leaves it that way: one long address made a whole book tiny.
    @MainActor
    @Test
    func aLongAddressDoesNotMakeThePageWiderThanTheScreen() async throws {
        let address = "https://example.com/" + String(repeating: "a1b2c3", count: 60)
        let data = try archive(
            html: """
                <!doctype html><html><head><meta charset="utf-8">
                <meta name="viewport" content="width=device-width, initial-scale=1">
                <style id="stower-reader-css">body { margin: 0; }</style></head>
                <body><main id="stower-reader-document"><article id="stower-reader-article">\
                <p>See <a href="\(address)">\(address)</a>.</p></article></main></body></html>
                """
        )
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))
        let css = ReaderAppearanceSettings().readerCSS(pageWidth: 0)

        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 500, height: 800))
        view.loadHTMLString(unpacked.page(styledWith: css), baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(20)
        while try await view.evaluateJavaScript("document.readyState + document.links.length") as? String != "complete1",
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let widest = try await view.evaluateJavaScript(
            "Math.max(document.body.scrollWidth, document.links[0].getBoundingClientRect().right)"
        )
        #expect(try #require(widest as? Double) <= 500)
    }

    @Test
    func theReadersStyleTakesThePlaceOfTheOneSavedWithThePage() throws {
        func styled(_ html: String) throws -> String {
            try #require(ReaderCaptureArchive.unpackNow(try archive(html: html))).page(styledWith: "p { color: red }")
        }
        let style = #"<style id="stower-reader-css">p { color: red }</style>"#

        #expect(
            try styled(#"<head><style id="stower-reader-css">a > b {}</style><title>T</title></head><p>Text</p>"#)
                == "<head>\(style)<title>T</title></head><p>Text</p>"
        )
        // Nothing to replace, so it goes where the page's own rules end.
        #expect(try styled("<head><title>T</title></head><p>Text</p>") == "<head><title>T</title>\(style)</head><p>Text</p>")
        #expect(try styled("<p>Text</p>") == "<p>Text</p>")
        // Text about the style is not the style.
        #expect(
            try styled(#"<head></head><p>&lt;style id="stower-reader-css"&gt;</p>"#)
                == #"<head>\#(style)</head><p>&lt;style id="stower-reader-css"&gt;</p>"#
        )
    }

    @Test
    func thePagesContentPolicyAllowsTheSavedResources() throws {
        let policy = "default-src 'none'; img-src https: data:; media-src https:; font-src https: data:"
        let data = try archive(
            html: #"<meta http-equiv="Content-Security-Policy" content="\#(policy)"><p>Text</p>"#
        )
        let unpacked = try #require(ReaderCaptureArchive.unpackNow(data))

        #expect(unpacked.html.contains("img-src stower-capture: https: data:"))
        #expect(unpacked.html.contains("media-src stower-capture: https:"))
        #expect(unpacked.html.contains("font-src stower-capture: https: data:"))
    }

    @Test
    func anArchiveThisCannotServeIsLeftToWebKit() throws {
        // Frames are archives of their own that only WebKit can reassemble.
        #expect(ReaderCaptureArchive.unpackNow(try archive(html: "<p>Text</p>", subframes: 1)) == nil)
        #expect(ReaderCaptureArchive.unpackNow(Data("not an archive".utf8)) == nil)
        let noPage = try PropertyListSerialization.data(
            fromPropertyList: ["WebSubresources": [Any]()],
            format: .binary,
            options: 0
        )
        #expect(ReaderCaptureArchive.unpackNow(noPage) == nil)
    }

    @Test
    func aSavedResourceIsAnsweredWithItsBytesAndTypeAndAnUnknownOneFails() async throws {
        let handler = ReaderCaptureSchemeHandler()
        handler.serve(["/0": .init(data: Data([1, 2, 3]), mimeType: "image/png")])

        var response: URLResponse?
        var body = Data()
        let known = URLRequest(url: try #require(URL(string: "stower-capture://resource/0")))
        for try await part in handler.reply(for: known) {
            switch part {
            case .response(let value):
                response = value
            case .data(let value):
                body.append(value)
            @unknown default:
                break
            }
        }
        #expect(response?.mimeType == "image/png")
        #expect(body == Data([1, 2, 3]))

        let unknown = URLRequest(url: try #require(URL(string: "stower-capture://resource/9")))
        await #expect(throws: URLError.self) {
            for try await _ in handler.reply(for: unknown) {}
        }
    }
}

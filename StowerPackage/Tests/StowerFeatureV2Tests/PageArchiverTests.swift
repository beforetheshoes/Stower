import Foundation
@testable import StowerFeature
import Testing
import WebKit

/// WebKit copies everything on a page several times over to archive it. With
/// 200 MB of animations that alone took 600 MB, more than some phones allow.
@Suite(.serialized)
@MainActor
struct PageArchiverTests {
    private func open(_ html: String, files: [String: Data]) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(FileHandler(html: html, files: files), forURLScheme: "fixture")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: configuration)
        webView.load(URLRequest(url: try #require(URL(string: "fixture://site/post"))))
        while webView.isLoading || webView.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        return webView
    }

    private func sources(in webView: WKWebView) async throws -> String? {
        try await webView.evaluateJavaScript(
            "[...document.images].map((i) => `${i.getAttribute('src')} ${i.className} ${i.complete && i.naturalWidth}`).join()"
        ) as? String
    }

    @Test(.timeLimit(.minutes(2)))
    func largeAnimationsAreArchivedOneAtATime() async throws {
        let clips = [try await GIFFixture.gif(), try await GIFFixture.gif(), try await GIFFixture.gif()]
        let small = try await GIFFixture.gif(width: 240, height: 200, frames: 2)
        let webView = try await open(
            """
            <!doctype html><body><p>Text</p><img src="a.gif" class="wide"><img src="b.gif"><img src="c.gif">\
            <img src="small.gif"><img src="a.gif" class="again"></body>
            """,
            files: ["a.gif": clips[0], "b.gif": clips[1], "c.gif": clips[2], "small.gif": small]
        )
        let before = try await sources(in: webView)

        let archiver = PageArchiver(webView: webView)
        let archive = try await archiver.archive()

        #expect(archiver.largestArchiveByteCount < clips[0].count * 3 / 2)
        let resources = try WebArchiveFixture.resources(in: archive).sorted { $0.url < $1.url }
        #expect(resources.map(\.url) == ["a", "b", "c", "small"].map { "fixture://site/\($0).gif" })
        #expect(resources.map(\.mimeType) == ["video/mp4", "video/mp4", "video/mp4", "image/gif"])
        #expect(resources.last?.data == small)
        let html = try #require(try WebArchiveFixture.html(in: archive))
        #expect(html.contains(#"src="a.gif" class="wide""#))
        #expect(html.components(separatedBy: #" src=""#).count == 6)
        #expect(!html.contains("stower"))
        // The page is as it was, for the extraction that follows.
        #expect(try await sources(in: webView) == before)

        // The second archive of a capture has nothing left to work out.
        let count = archiver.archiveCount
        let again = try await archiver.archive()
        #expect(archiver.archiveCount == count + 1)
        #expect(try WebArchiveFixture.resources(in: again).filter { $0.mimeType == "video/mp4" }.count == 3)
    }

    @Test(.timeLimit(.minutes(2)))
    func aLargeAnimationThatCannotBeVideoIsKeptWhole() async throws {
        let transparent = try await GIFFixture.gif(isTransparent: true)
        let webView = try await open(
            #"<!doctype html><body><p>Text</p><img src="clear.gif"></body>"#,
            files: ["clear.gif": transparent]
        )
        let archive = try await PageArchiver(webView: webView).archive()
        let resources = try WebArchiveFixture.resources(in: archive)
        #expect(resources.map(\.mimeType) == ["image/gif"])
        #expect(resources.first?.data == transparent)
    }
}

private final class FileHandler: NSObject, WKURLSchemeHandler {
    private let html: String
    private let files: [String: Data]

    init(html: String, files: [String: Data]) {
        self.html = html
        self.files = files
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let file = files[url.lastPathComponent]
        let body = file ?? Data(html.utf8)
        task.didReceive(URLResponse(
            url: url,
            mimeType: file == nil ? "text/html" : "image/gif",
            expectedContentLength: body.count,
            textEncodingName: file == nil ? "utf-8" : nil
        ))
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        // Every answer is given at once.
    }
}

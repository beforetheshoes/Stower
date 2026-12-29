import Foundation
import Synchronization
import WebKit

/// A captured reader page taken apart so WebKit can be handed plain HTML.
///
/// A capture is stored as a web archive, and WebKit can load one directly,
/// but doing so adds over a second before the first word appears, however
/// small the article. Loading the same HTML as HTML takes milliseconds. So
/// the archive is unpacked here instead: its page is loaded as HTML, and the
/// images it holds are answered from memory under a private URL scheme.
/// Nothing is fetched from the network that the archive already has.
struct ReaderCaptureArchive: Sendable {
    struct Resource: Equatable, Sendable {
        var data: Data
        var mimeType: String
    }

    /// The scheme the page's saved resources are served under.
    static let scheme = "stower-capture"

    /// The page, with every reference to a saved resource pointing at
    /// `scheme`.
    var html: String
    /// Saved resources by the path they are served at.
    var resources: [String: Resource]

    /// Unpacks a web archive. Returns nil when `data` is not an archive this
    /// can serve, and the caller should let WebKit load it instead.
    @concurrent
    static func unpack(_ data: Data) async -> ReaderCaptureArchive? {
        unpackNow(data)
    }

    static func unpackNow(_ data: Data) -> ReaderCaptureArchive? {
        guard let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let main = archive["WebMainResource"] as? [String: Any],
              let body = main["WebResourceData"] as? Data,
              // A page with frames keeps each frame as an archive of its own,
              // which only WebKit's loader can put back together.
              (archive["WebSubframeArchives"] as? [Any] ?? []).isEmpty,
              let html = String(data: body, encoding: .utf8)
        else { return nil }

        var served = [String: String]()
        var resources = [String: Resource]()
        let saved = archive["WebSubresources"] as? [[String: Any]] ?? []
        for (index, resource) in saved.enumerated() {
            guard let url = resource["WebResourceURL"] as? String,
                  let address = url.split(separator: "#", maxSplits: 1).first.map(String.init),
                  served[address] == nil,
                  let data = resource["WebResourceData"] as? Data
            else { continue }
            let place = "\(scheme)://resource/\(index)"
            served[address] = place
            resources[place] = Resource(
                data: data,
                mimeType: resource["WebResourceMIMEType"] as? String ?? "application/octet-stream"
            )
        }

        var markup = ReaderCaptureMarkup(served: served)
        let page = ReaderVideoCard.replacingLinks(in: markup.rewrite(html, allowing: scheme))
        // What nothing on the page refers to is not kept in memory.
        var referenced = [String: Resource]()
        for place in markup.used {
            referenced[place.replacingOccurrences(of: "\(scheme)://resource", with: "")] = resources[place]
        }
        return ReaderCaptureArchive(html: page, resources: referenced)
    }

    /// The page with the reader's stylesheet in place of the one it was
    /// saved with.
    ///
    /// It has to be there when the page loads. The saved stylesheet lets a
    /// long address run past the edge, and an iPad shrinks a page that is
    /// wider than the screen to fit, then keeps it small whatever the
    /// stylesheet says afterwards.
    func page(styledWith css: String) -> String {
        let opening = #"<style id="stower-reader-css">"#
        let style = "\(opening)\(css)</style>"
        if let start = html.range(of: opening),
           let end = html.range(of: "</style>", range: start.upperBound..<html.endIndex) {
            return html.replacingCharacters(in: start.lowerBound..<end.upperBound, with: style)
        }
        guard let head = html.range(of: "</head>") else { return html }
        return html.replacingCharacters(in: head.lowerBound..<head.lowerBound, with: style)
    }
}

/// Answers a reader page's requests for the resources its capture saved.
///
/// A page is made before the article it will show is known (see
/// `ReaderPagePool`), so the resources are supplied later, when it loads.
final class ReaderCaptureSchemeHandler: URLSchemeHandler, Sendable {
    private let resources = Mutex<[String: ReaderCaptureArchive.Resource]>([:])
    private let poster: @Sendable (String) async -> Data?

    /// - Parameter poster: The picture for a video, which no capture holds.
    init(poster: @escaping @Sendable (String) async -> Data? = { await ReaderVideoPoster.live.image(for: $0) }) {
        self.poster = poster
    }

    func serve(_ resources: [String: ReaderCaptureArchive.Resource]) {
        self.resources.withLock { $0 = resources }
    }

    func resource(at address: URL) -> ReaderCaptureArchive.Resource? {
        resources.withLock { $0[address.path] }
    }

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        if let url = request.url, let id = ReaderVideoPoster.videoID(from: url) {
            return AsyncThrowingStream { continuation in
                let loading = Task { [poster] in
                    let image = await poster(id)
                    Self.answer(continuation, url: url, with: image.map { .init(data: $0, mimeType: "image/jpeg") })
                }
                continuation.onTermination = { _ in loading.cancel() }
            }
        }
        let resource = request.url.flatMap(resource(at:))
        return AsyncThrowingStream { continuation in
            Self.answer(continuation, url: request.url, with: resource)
        }
    }

    private static func answer(
        _ continuation: AsyncThrowingStream<URLSchemeTaskResult, any Error>.Continuation,
        url: URL?,
        with resource: ReaderCaptureArchive.Resource?
    ) {
        guard let resource, let url else {
            continuation.finish(throwing: URLError(.fileDoesNotExist))
            return
        }
        continuation.yield(
            .response(
                URLResponse(
                    url: url,
                    mimeType: resource.mimeType,
                    expectedContentLength: resource.data.count,
                    textEncodingName: nil
                )
            )
        )
        continuation.yield(.data(resource.data))
        continuation.finish()
    }
}

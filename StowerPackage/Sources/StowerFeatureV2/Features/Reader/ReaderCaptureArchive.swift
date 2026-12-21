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
    struct Resource: Sendable {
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
        let page = markup.rewrite(html, allowing: scheme)
        // What nothing on the page refers to is not kept in memory.
        var referenced = [String: Resource]()
        for place in markup.used {
            referenced[place.replacingOccurrences(of: "\(scheme)://resource", with: "")] = resources[place]
        }
        return ReaderCaptureArchive(html: page, resources: referenced)
    }
}

/// Answers a reader page's requests for the resources its capture saved.
///
/// A page is made before the article it will show is known (see
/// `ReaderPagePool`), so the resources are supplied later, when it loads.
final class ReaderCaptureSchemeHandler: URLSchemeHandler, Sendable {
    private let resources = Mutex<[String: ReaderCaptureArchive.Resource]>([:])

    func serve(_ resources: [String: ReaderCaptureArchive.Resource]) {
        self.resources.withLock { $0 = resources }
    }

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        let resource = request.url.flatMap { url in resources.withLock { $0[url.path] } }
        return AsyncThrowingStream { continuation in
            guard let resource, let url = request.url else {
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
}

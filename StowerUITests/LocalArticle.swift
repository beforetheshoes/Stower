import Foundation
import Network

/// An article on this machine, with a photo between two halves of its text.
final class LocalArticle: Sendable {
    let title = "The Surveyor’s Marks \(UUID().uuidString.prefix(4))"
    /// Without one, the photo is asked for once the page has loaded and is
    /// never sent, so the article is saved as incomplete.
    private let photo: Data?
    /// How many paragraphs follow the photo.
    private let length: Int
    /// Whether each paragraph says something else. The app keeps only one of
    /// several in a row that are the same.
    private let isVaried: Bool
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalArticle")

    init(photo: Data?, length: Int = 40, isVaried: Bool = false) throws {
        self.photo = photo
        self.length = length
        self.isVaried = isVaried
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> String {
        let paragraph = "<p>The surveyor cut a mark into the wall, and measured every height from it.</p>"
        let opening = String(repeating: paragraph, count: photo == nil ? length : 3)
        // A photo in the page itself would hold up its loading for a minute.
        let source = photo == nil ? "data-late" : "src"
        // So would one asked for while the page is still being told it has loaded.
        let ask = "const photo = document.images[0]; photo.src = photo.dataset.late;"
        let script = "addEventListener('load', () => setTimeout(() => { \(ask) }));"
        let closing = isVaried
            ? (1...length).map { "<p>Mark \($0) is cut into the wall of lock \($0), and every height is measured from it.</p>" }.joined()
            : String(repeating: paragraph, count: length)
        let page = """
            <!doctype html><html><head><meta name="referrer" content="origin"><title>\(title)</title></head><body><article><h1>\(title)</h1>\
            \(opening)<figure><img \(source)="/photo.png" alt="Heights by lock" width="640" height="480"></figure>\
            \(closing)</article>\(photo == nil ? "<script>\(script)</script>" : "")</body></html>
            """
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                let isPhoto = request.hasPrefix("GET /photo")
                // The page is left waiting. The saved copy asks again, and is
                // told at once that there is no photo. The page can ask more
                // than once, since a change of network has the system send a
                // waiting request again. Only the page says no more than which
                // site it is on.
                let isFromPage = request.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("Referer:") && $0.hasSuffix("/") }
                if isPhoto, photo == nil, isFromPage { return }
                let isMissing = isPhoto && photo == nil
                let body = isPhoto ? photo ?? Data() : Data(page.utf8)
                let head = "HTTP/1.1 \(isMissing ? "404 Not Found" : "200 OK")\r\nContent-Type: \(isPhoto ? "image/png" : "text/html; charset=utf-8")\r\n"
                    + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { continuation.resume(returning: listener.port?.rawValue ?? 0) }
            }
            listener.start(queue: queue)
        }
        return "http://localhost:\(port)/\(title.suffix(4))"
    }

    func stop() {
        listener.cancel()
    }
}

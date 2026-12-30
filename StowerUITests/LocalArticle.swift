import Foundation
import Network
import Synchronization

/// An article on this machine, with a photo between two halves of its text.
final class LocalArticle: Sendable {
    let title = "The Surveyor’s Marks \(UUID().uuidString.prefix(4))"
    /// Without one, the photo is asked for once the page has loaded and is
    /// never sent, so the article is saved as incomplete.
    private let photo: Data?
    /// How many paragraphs follow the photo.
    private let length: Int
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalArticle")
    private let photoRequests = Mutex(0)

    init(photo: Data?, length: Int = 40) throws {
        self.photo = photo
        self.length = length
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
        let page = """
            <!doctype html><html><head><title>\(title)</title></head><body><article><h1>\(title)</h1>\
            \(opening)<figure><img \(source)="/photo.png" alt="Heights by lock" width="640" height="480"></figure>\
            \(String(repeating: paragraph, count: length))</article>\(photo == nil ? "<script>\(script)</script>" : "")</body></html>
            """
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                let isPhoto = request.hasPrefix("GET /photo")
                // The first request is left waiting. The saved copy asks again,
                // and is told at once that there is no photo.
                if isPhoto, photo == nil, photoRequests.withLock({ $0 += 1; return $0 == 1 }) { return }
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

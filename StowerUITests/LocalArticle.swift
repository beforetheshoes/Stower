import Foundation
import Network

/// An article on this machine, with a photo between two halves of its text.
final class LocalArticle: Sendable {
    let title = "The Surveyor’s Marks \(UUID().uuidString.prefix(4))"
    /// Nobody answers for the photo when there is none.
    private let photo: Data?
    /// How many paragraphs follow the photo.
    private let length: Int
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalArticle")

    init(photo: Data?, length: Int = 40) throws {
        self.photo = photo
        self.length = length
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> String {
        let paragraph = "<p>The surveyor cut a mark into the wall, and measured every height from it.</p>"
        let opening = String(repeating: paragraph, count: photo == nil ? length : 3)
        let page = """
            <!doctype html><html><head><title>\(title)</title></head><body><article><h1>\(title)</h1>\
            \(opening)<figure><img src="/photo.png" alt="Heights by lock" width="640" height="480"></figure>\
            \(String(repeating: paragraph, count: length))</article></body></html>
            """
        listener.newConnectionHandler = { [queue, photo] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                let isPhoto = request.hasPrefix("GET /photo")
                guard let body = isPhoto ? photo : Data(page.utf8) else { return }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: \(isPhoto ? "image/png" : "text/html; charset=utf-8")\r\n"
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

import ConcurrencyExtras
import Foundation
import Network
import Testing

/// A site on this machine, which notes everything asked of it. A path it has
/// no page for is not found.
final class LocalSite: Sendable {
    struct Page: Sendable {
        var status = "200 OK"
        var contentType = "text/html; charset=utf-8"
        var headers = [String]()
        var body = ""
        /// Sends what there is and never says that it was all.
        var isHeldOpen: Bool = false
        /// Not found the first time it is asked for.
        var failsOnce: Bool = false
    }

    let requests = LockIsolated<[String]>([])
    let pages: LockIsolated<[String: Page]>
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalSite")

    init(_ pages: [String: Page] = [:]) throws {
        self.pages = LockIsolated(pages)
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [queue, requests, pages] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                requests.withValue { $0.append(request.components(separatedBy: "\r\n").first ?? "") }
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                var page = pages.value[path]
                if page?.failsOnce == true {
                    pages.withValue { $0[path]?.failsOnce = false }
                    page = nil
                }
                Self.send(page ?? Page(status: "404 Not Found"), on: connection)
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return try #require(URL(string: "http://localhost:\(port)/"))
    }

    func stop() {
        listener.cancel()
    }

    private static func send(_ page: Page, on connection: NWConnection) {
        let body = Data(page.body.utf8)
        let head = [
            "HTTP/1.1 \(page.status)",
            "Content-Type: \(page.contentType)",
            "Content-Length: \(body.count + (page.isHeldOpen ? 1000 : 0))",
            "Connection: close",
        ] + page.headers + ["", ""]
        connection.send(
            content: Data(head.joined(separator: "\r\n").utf8) + body,
            completion: .contentProcessed { _ in if !page.isHeldOpen { connection.cancel() } }
        )
    }
}

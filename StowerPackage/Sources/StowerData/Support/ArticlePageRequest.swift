import Foundation
import Synchronization

/// The plain request for an article's page, made by the share extension when
/// a link is shared and by the app when it is saved.
public enum ArticlePageRequest {
    /// Sent with every request, from the extension or the app, so both are
    /// served the same page.
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    static let accept = "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5"

    /// Fetches the page at `url`. Returns nil when what is there is not a
    /// page: an error, something other than HTML, or more than
    /// `maximumBytes` of it.
    ///
    /// A link can lead to a video or a large PDF. The response is judged by
    /// its headers before any of its body is read, and the download stops at
    /// the limit, so none of that is ever held in memory.
    public static func page(
        at url: URL,
        session: URLSession,
        timeout: TimeInterval,
        maximumBytes: Int
    ) async throws -> StagedPageStore.Page? {
        try await page(at: url, session: session, timeout: timeout, maximumBytes: maximumBytes) { _ in }
    }

    /// `onPiece` is told the size of each piece of the page as it is taken.
    static func page(
        at url: URL,
        session: URLSession,
        timeout: TimeInterval,
        maximumBytes: Int,
        onPiece: @escaping @Sendable (Int) -> Void
    ) async throws -> StagedPageStore.Page? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")

        let download = LimitedDownload(maximumBytes: maximumBytes, onPiece: onPiece)
        guard let (body, response) = try await download.run(request, in: session) else { return nil }
        return StagedPageStore.Page(
            html: body,
            finalURL: response.url ?? url,
            textEncodingName: response.textEncodingName
        )
    }
}

/// Downloads one page, giving up as soon as it turns out not to be one.
///
/// `URLSession.bytes` can do the same, but hands the page over a byte at a
/// time, which takes seconds for a long article. This takes the data in the
/// pieces it arrives in.
private final class LimitedDownload: NSObject, URLSessionDataDelegate, Sendable {
    typealias Result = (body: Data, response: HTTPURLResponse)

    private struct State {
        var body = Data()
        var response: HTTPURLResponse?
        var isRefused = false
        var continuation: CheckedContinuation<Result?, any Error>?
    }

    private let maximumBytes: Int
    private let onPiece: @Sendable (Int) -> Void
    private let state = Mutex(State())

    init(maximumBytes: Int, onPiece: @escaping @Sendable (Int) -> Void) {
        self.maximumBytes = maximumBytes
        self.onPiece = onPiece
    }

    /// The page and its response, or nil if it was refused.
    func run(_ request: URLRequest, in session: URLSession) async throws -> Result? {
        let task = session.dataTask(with: request)
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              (http.mimeType ?? "").lowercased().contains("html"),
              http.expectedContentLength <= Int64(maximumBytes)
        else {
            state.withLock { $0.isRefused = true }
            completionHandler(.cancel)
            return
        }
        state.withLock { $0.response = http }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        onPiece(data.count)
        let isTooLarge = state.withLock { state in
            guard !state.isRefused, state.body.count + data.count <= maximumBytes else {
                state.isRefused = true
                state.body = Data()
                return true
            }
            state.body.append(data)
            return false
        }
        if isTooLarge { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (finished, continuation) = state.withLock { state in
            defer { state.continuation = nil }
            return (state, state.continuation)
        }
        if finished.isRefused {
            continuation?.resume(returning: nil)
        } else if let error {
            continuation?.resume(throwing: error)
        } else if let response = finished.response {
            continuation?.resume(returning: (finished.body, response))
        } else {
            continuation?.resume(throwing: URLError(.badServerResponse))
        }
    }
}

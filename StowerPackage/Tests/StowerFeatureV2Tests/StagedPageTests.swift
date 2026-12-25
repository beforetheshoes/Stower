import ConcurrencyExtras
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// A link shared from another app has its page fetched by the share
/// extension, for the app to read the moment it opens.
@Suite(.serialized)
struct StagedPageTests {
    private let now = Date(timeIntervalSince1970: 50_000)
    private let url = URL(string: "https://example.com/shared?ref=share")!

    private func makeContainer() throws -> URL {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("staged-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        return container
    }

    private func articleHTML(charset: String = "utf-8") -> String {
        let body = (1...8)
            .map { "<p>Paragraph \($0) of the shared article, with enough words in it to count as real prose and not a label.</p>" }
            .joined()
        return """
            <!doctype html><html><head><meta charset="\(charset)"><title>A Shared Article Worth Reading | Example</title></head>
            <body><article><h1>A Shared Article Worth Reading</h1>\(body)</article></body></html>
            """
    }

    // MARK: - The store

    @Test
    func aStagedPageIsTakenOnce() throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        let page = StagedPageStore.Page(
            html: Data("<p>Hello</p>".utf8),
            finalURL: URL(string: "https://example.com/final")!,
            textEncodingName: "utf-8"
        )
        try StagedPageStore.store(page, for: url, in: container, now: now)

        #expect(StagedPageStore.take(for: URL(string: "https://example.com/other")!, in: container, now: now) == nil)
        #expect(StagedPageStore.take(for: url, in: container, now: now) == page)
        #expect(StagedPageStore.take(for: url, in: container, now: now) == nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: StagedPageStore.directory(in: container).path)
        #expect(left.isEmpty)
    }

    @Test
    func aPageStagedTooLongAgoIsNotUsedAndIsRemoved() throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        let page = StagedPageStore.Page(html: Data("<p>Old</p>".utf8), finalURL: url, textEncodingName: nil)
        try StagedPageStore.store(page, for: url, in: container, now: now)

        let later = now.addingTimeInterval(StagedPageStore.maximumAge + 1)
        #expect(StagedPageStore.take(for: url, in: container, now: later) == nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: StagedPageStore.directory(in: container).path)
        #expect(left.isEmpty)
    }

    @Test
    func pagesNobodyCameForAreCleanedUp() throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        let page = StagedPageStore.Page(html: Data("<p>Hello</p>".utf8), finalURL: url, textEncodingName: nil)
        try StagedPageStore.store(page, for: url, in: container, now: now)
        let directory = StagedPageStore.directory(in: container)

        // Files are judged by when they were written, which is the real now.
        StagedPageStore.removeExpired(in: container, now: Date())
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)

        StagedPageStore.removeExpired(in: container, now: Date().addingTimeInterval(StagedPageStore.maximumAge + 60))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        // Nothing there at all is not an error.
        StagedPageStore.removeExpired(in: try makeContainer(), now: now)
    }

    // MARK: - Fetching at share time

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StagedPageStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test(.dependencies { $0.date.now = Date(timeIntervalSince1970: 50_000) })
    func theSharedPageIsFetchedAndReadWithoutTheNetwork() async throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        StagedPageStubProtocol.respond(to: url, status: 200, contentType: "text/html; charset=utf-8", body: Data(articleHTML().utf8))

        #expect(await ShareIngestionClient.stagePage(for: url, session: session(), container: container))

        let staged = try #require(StagedPageStore.take(for: url, in: container, now: now))
        #expect(staged.textEncodingName == "utf-8")
        let result = try #require(try await ReadableTextClient.readableText(staged: staged, sourceURL: url))
        #expect(result.title == "A Shared Article Worth Reading")
        #expect(result.sourceURL == url.absoluteString)
        #expect(result.plainText.contains("Paragraph 8 of the shared article"))
        #expect(result.renderFormat == .structuredV1)
    }

    @Test(
        .dependencies { $0.date.now = Date(timeIntervalSince1970: 50_000) },
        arguments: [
            (404, "text/html", 100),
            (200, "application/pdf", 100),
            (200, "text/html", ShareIngestionClient.maximumStagedPageBytes + 1),
        ]
    )
    func whatIsNotAPageWorthKeepingIsNotStaged(status: Int, contentType: String, bytes: Int) async throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        StagedPageStubProtocol.respond(to: url, status: status, contentType: contentType, body: Data(count: bytes))

        #expect(await ShareIngestionClient.stagePage(for: url, session: session(), container: container) == false)
        #expect(StagedPageStore.take(for: url, in: container, now: now) == nil)
    }

    @Test
    func aPageThatSaysItIsTooLargeIsTurnedAwayWithoutReadingIt() async throws {
        StagedPageStubProtocol.respond(
            to: url,
            status: 200,
            contentType: "text/html",
            body: Data("<p>The start of it</p>".utf8),
            contentLength: 1001
        )
        #expect(
            try await ArticlePageRequest.page(at: url, session: session(), timeout: 10, maximumBytes: 1000) == nil
        )
    }

    @Test
    func aPageOfExactlyTheLargestSizeIsKept() async throws {
        StagedPageStubProtocol.respond(to: url, status: 200, contentType: "text/html", body: Data(count: 1000))
        let page = try await ArticlePageRequest.page(at: url, session: session(), timeout: 10, maximumBytes: 1000)
        #expect(page?.html.count == 1000)
        #expect(
            try await ArticlePageRequest.page(at: url, session: session(), timeout: 10, maximumBytes: 999) == nil
        )
    }

    /// The text is what the reader is waiting for. Taking the page a byte at
    /// a time turned this into many seconds, so it is taken in the pieces it
    /// arrives in. Counting them says so on a busy machine too, where a
    /// clock measures the other programs.
    @Test
    func aLongPageIsNotHeldUpByCountingItsBytes() async throws {
        let body = Data(repeating: UInt8(ascii: "a"), count: 3_000_000)
        StagedPageStubProtocol.respond(to: url, status: 200, contentType: "text/html", body: body)
        let pieces = LockIsolated<[Int]>([])
        let page = try await ArticlePageRequest.page(
            at: url,
            session: session(),
            timeout: 60,
            maximumBytes: 4_000_000
        ) { count in pieces.withValue { $0.append(count) } }
        #expect(page?.html == body)
        #expect(pieces.value.reduce(0, +) == body.count)
        #expect(pieces.value.count < 3000)
    }

    @Test
    func aFetchThatIsCancelledEnds() async throws {
        StagedPageStubProtocol.respond(to: url, status: 200, contentType: "text/html", body: Data(count: 10))
        let task = Task { [session = session(), url] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ArticlePageRequest.page(at: url, session: session, timeout: 10, maximumBytes: 1000)
        }
        await #expect(throws: URLError.self) { try await task.value }
    }

    @Test(.dependencies { $0.date.now = Date(timeIntervalSince1970: 50_000) })
    func aFailedRequestOrAnAddressThatIsNotAWebPageStagesNothing() async throws {
        let container = try makeContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        StagedPageStubProtocol.fail(url)

        #expect(await ShareIngestionClient.stagePage(for: url, session: session(), container: container) == false)
        let file = URL(fileURLWithPath: "/tmp/page.html")
        #expect(await ShareIngestionClient.stagePage(for: file, session: session(), container: container) == false)
        #expect(await ShareIngestionClient.stagePage(for: url, session: session(), container: nil) == false)
    }

    @Test
    func aStagedPageInAnotherCharsetIsDecodedAsDeclared() async throws {
        let html = articleHTML(charset: "windows-1252").replacingOccurrences(of: "Paragraph 1 ", with: "Caf\u{E9} paragraph 1 ")
        let staged = StagedPageStore.Page(
            html: try #require(html.data(using: .windowsCP1252)),
            finalURL: url,
            textEncodingName: nil
        )
        let result = try #require(try await ReadableTextClient.readableText(staged: staged, sourceURL: url))
        #expect(result.plainText.contains("Caf\u{E9} paragraph 1"))
    }
}

/// Answers the share-time page request without a network.
final class StagedPageStubProtocol: URLProtocol {
    private struct Stub {
        var status: Int
        var contentType: String
        var body: Data
        var contentLength: Int?
        var failure: URLError.Code?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs = [URL: Stub]()

    static func respond(to url: URL, status: Int, contentType: String, body: Data, contentLength: Int? = nil) {
        lock.withLock {
            stubs[url] = Stub(status: status, contentType: contentType, body: body, contentLength: contentLength)
        }
    }

    static func fail(_ url: URL) {
        lock.withLock { stubs[url] = Stub(status: 0, contentType: "", body: Data(), failure: .cannotConnectToHost) }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let stub = request.url.flatMap { url in Self.lock.withLock { Self.stubs[url] } }
        var headers = ["Content-Type": stub?.contentType ?? ""]
        headers["Content-Length"] = stub?.contentLength.map(String.init)
        guard let stub, stub.failure == nil, let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: stub.status,
                  httpVersion: "HTTP/1.1",
                  headerFields: headers
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

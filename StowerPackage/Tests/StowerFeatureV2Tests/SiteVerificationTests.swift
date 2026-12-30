import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Network
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing
import WebKit

/// A save that meets a site's "are you human" check keeps its link, and is
/// finished from the page in which the user passed it.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct SiteVerificationQueueTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let source = "https://example.com/post"

    private func result(url: String, state: ProcessingState = .ready) -> IngestionResult {
        IngestionResult(
            title: "A Post",
            sourceURL: url,
            canonicalURL: url,
            excerpt: nil,
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: state,
            processingError: nil,
            document: ReaderDocument(title: "A Post", blocks: [.paragraph([.text("The text of the post.")])]),
            plainText: "The text of the post.",
            media: [],
            embeds: []
        )
    }

    private func pending(in database: any DatabaseWriter) async throws -> [PendingSave] {
        try await database.read { db in try PendingSavesRequest().fetch(db) }
    }

    /// Saves `source` against a site that answers with its check.
    private func holdSave(in repository: StowerRepository) async throws -> Int {
        let attempts = LockIsolated(0)
        try await repository.enqueueIngestionJob(.url, source)
        try await withDependencies {
            $0.stowerRepository = repository
            $0.urlIngestionClient = URLIngestionClient { _ in
                attempts.withValue { $0 += 1 }
                throw SiteVerificationRequiredError()
            }
            $0.continuousClock = ImmediateClock()
            $0.articleSaveClient = .live
        } operation: {
            try await processIngestionJobs(
                repository: repository,
                ingestionClient: .failing,
                pdfIngestionClient: .live,
                textIngestionClient: .live,
                ingestionCoordinator: IngestionCoordinator { try await $0() }
            ) { now }
        }
        return attempts.value
    }

    @Test
    func aCheckedSaveIsTriedOnceAndKeepsItsLink() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)

        #expect(try await holdSave(in: repository) == 1)

        let saves = try await pending(in: database)
        #expect(saves.map(\.payload) == [source])
        #expect(saves.first?.needsVerification == true)
        #expect(try await repository.fetchFailedIngestionJobs().isEmpty)
        #expect(try await repository.fetchLibrary(.all).isEmpty)
        // Neither the next drain nor a retry of failed imports asks again.
        try await repository.retryFailedIngestionJobs()
        #expect(try await repository.claimNextIngestionJob(now) == nil)
    }

    @Test
    func savingTheLinkAgainReplacesTheHeldSave() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        _ = try await holdSave(in: repository)

        try await repository.enqueueIngestionJob(.url, source)

        let saves = try await pending(in: database)
        #expect(saves.map(\.needsVerification) == [false])
    }

    @Test
    func theHeldSaveGoesOnceThePageIsSavedOrItIsRemoved() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        // An article with something missing, which saving it again fetches.
        let incomplete = result(url: source, state: .partial)
        let item = try await repository.createItemFromIngestion(incomplete)

        #expect(try await holdSave(in: repository) == 1)
        _ = try await repository.updateItemFromIngestion(item.id, incomplete)
        #expect(try await pending(in: database).isEmpty)

        #expect(try await holdSave(in: repository) == 1)
        _ = try await repository.createItemFromIngestion(incomplete)
        #expect(try await pending(in: database).isEmpty)

        #expect(try await holdSave(in: repository) == 1)
        let held = try #require(try await pending(in: database).first)
        try await repository.dismissIngestionJob(held.id, now)
        #expect(try await pending(in: database).isEmpty)
    }

    @Test
    func aRefreshThatMeetsTheCheckLeavesTheArticleAlone() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let item = try await repository.createItemFromIngestion(result(url: source))

        await withDependencies {
            $0.stowerRepository = repository
            $0.urlIngestionClient = URLIngestionClient { _ in throw SiteVerificationRequiredError() }
        } operation: {
            await #expect(throws: SiteVerificationRequiredError.self) {
                _ = try await ArticleSaveClient.live.refresh(item.id, URL(string: source)!)
            }
        }

        #expect(try await repository.loadItem(item.id)?.title == "A Post")
        #expect(try await repository.loadReaderDocument(item.id) != nil)
    }

    // MARK: - Verify and Save

    @MainActor
    @Test
    func passingTheCheckFinishesTheHeldSave() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        _ = try await holdSave(in: repository)
        let held = try #require(try await pending(in: database).first)
        let url = try #require(URL(string: source))
        let saved = result(url: source)
        let savingJobID = LockIsolated<UUID?>(nil)

        let store = TestStore(
            initialState: SiteVerificationFeature.State(url: url, target: .queuedSave(held.id))
        ) {
            SiteVerificationFeature()
        } withDependencies: {
            $0.stowerRepository = repository
            $0.articleSaveClient.save = { _ in
                savingJobID.setValue(QueuedSave.jobID)
                return ArticleSaveResult(item: try await repository.createItemFromIngestion(saved), state: .ready)
            }
        }
        store.exhaustivity = .off
        let page = SiteVerificationPage(url: url, dataStore: .nonPersistent()) { _ in }

        await store.send(.pagePassed(page)) { $0.phase = .saving }
        await store.receive(\.delegate)

        #expect(savingJobID.value == held.id)
        #expect(try await pending(in: database).isEmpty)
        #expect(try await repository.fetchLibrary(.all).map(\.title) == ["A Post"])
    }

    @MainActor
    @Test
    func aFailedSaveCanBeTriedAgainOnANewPage() async throws {
        let url = try #require(URL(string: source))
        let store = TestStore(
            initialState: SiteVerificationFeature.State(url: url, target: .article(UUID(7)))
        ) {
            SiteVerificationFeature()
        } withDependencies: {
            $0.articleSaveClient.refresh = { _, _ in throw URLIngestionError.noExtractableContent }
        }
        let page = SiteVerificationPage(url: url, dataStore: .nonPersistent()) { _ in }
        let message = URLIngestionError.noExtractableContent.localizedDescription

        await store.send(.pagePassed(page)) { $0.phase = .saving }
        await store.receive(.saveFailed(message)) { $0.phase = .failed(message) }
        await store.send(.tryAgainTapped) {
            $0.phase = .checking
            $0.attempt = 1
        }
    }

    @MainActor
    @Test
    func aRefusedPageSaysSoUntilItIsTriedAgain() async throws {
        let url = try #require(URL(string: source))
        let store = TestStore(
            initialState: SiteVerificationFeature.State(url: url, target: .article(UUID(7)))
        ) {
            SiteVerificationFeature()
        }
        await store.send(.pageRefused) { $0.isRefused = true }
        await store.send(.pageFailed("Offline")) { $0.phase = .failed("Offline") }
        await store.send(.tryAgainTapped) {
            $0.phase = .checking
            $0.isRefused = false
            $0.attempt = 1
        }
    }

    @MainActor
    @Test
    func theCheckOpensFromAHeldSaveAndFromARefresh() async throws {
        let url = try #require(URL(string: source))
        let item = SavedItem(title: "Just a moment…", content: "Body", renderFormat: .structuredV1)
        var state = AppFeature.State()
        state.reader = ReaderFeature.State(item: item, appearance: state.cachedAppearance)
        let store = TestStore(initialState: state) {
            AppFeature()
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        let held = PendingSave(
            id: UUID(3),
            kind: .url,
            payload: source,
            isProcessing: false,
            createdAt: now,
            needsVerification: true
        )

        await store.send(.library(.verifySaveTapped(held))) {
            $0.siteVerification = SiteVerificationFeature.State(url: url, target: .queuedSave(UUID(3)))
        }
        await store.send(.siteVerification(.dismiss)) { $0.siteVerification = nil }

        await store.send(.reader(.presented(.delegate(.verificationRequired(itemID: item.id, url: url))))) {
            $0.siteVerification = SiteVerificationFeature.State(url: url, target: .article(item.id))
        }
        // The open article shows what the page gave it.
        await store.send(.siteVerification(.presented(.delegate(.saved(item))))) { $0.siteVerification = nil }
        await store.receive(\.reader.presented.retryFinished)
    }

    @MainActor
    @Test
    func theTextOfAHeldSaveIsNotAskedForAgain() async {
        let held = PendingSave(
            id: UUID(1),
            kind: .url,
            payload: source,
            isProcessing: false,
            createdAt: now,
            needsVerification: true
        )
        let store = TestStore(initialState: IngestionFeature.State()) {
            IngestionFeature()
        }
        await store.send(.pendingSavesLoaded([held]))
    }
}

@Suite(.serialized)
struct SiteVerificationPageTests {
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func theCheckIsNeverCapturedAsTheArticle() async throws {
        let server = try CheckedSiteServer()
        defer { server.stop() }
        let url = try await server.start()

        await #expect(throws: SiteVerificationRequiredError.self) {
            _ = try await WebArticleCaptureClient.live.capture(url)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func theArticleIsCapturedFromThePageTheUserPassedTheCheckIn() async throws {
        let server = try CheckedSiteServer()
        defer { server.stop() }
        let url = try await server.start()
        var remembered = [URL]()
        let page = SiteVerificationPage(url: url, dataStore: .nonPersistent()) { remembered.append($0) }
        // As narrow as the phone it would be shown on. A page this wide picks
        // the small image, on a Retina display and on an ordinary one.
        page.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        let (events, continuation) = AsyncStream<SiteVerificationPage.Event>.makeStream()
        page.onEvent = { continuation.yield($0) }

        page.load()
        while try await page.webView.evaluateJavaScript("!!document.getElementById('pass')") as? Bool != true {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(remembered.isEmpty)
        // The user's part, on a check that belongs to this test.
        try await page.webView.evaluateJavaScript("document.getElementById('pass').click(); true")
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .passed)
        #expect(remembered == [url])

        let captured = try await page.capture()
        defer {
            try? FileManager.default.removeItem(
                at: captured.artifact.stagedPackageURL.deletingLastPathComponent()
            )
        }
        #expect(captured.ingestion.title == "Behind the check")
        #expect(captured.ingestion.plainText.contains("The surveyor cut a mark"))
        #expect(captured.ingestion.sourceURL == url.absoluteString)
        // Chosen for the capture's width, not the phone's.
        #expect(captured.ingestion.sourceHTML.contains("large.png"))
        #expect(!captured.ingestion.sourceHTML.contains("small.png"))
        // The article was read from the open page, not asked for again.
        #expect(server.articleRequests.value == 1)
    }

    @Test
    @MainActor
    func onlyTheSitesTheUserWasCheckedByKeepTheirCookies() throws {
        let suite = "SiteVerificationPageTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let checked = try #require(URL(string: "https://www.example.com/a"))
        let other = try #require(URL(string: "https://example.org/a"))

        VerifiedSites.insert(checked, in: defaults)

        #expect(VerifiedSites.contains(try #require(URL(string: "https://WWW.example.com/b")), in: defaults))
        #expect(!VerifiedSites.contains(other, in: defaults))
    }

    @Test
    func aPageThatOnlyMentionsACheckIsNotOne() throws {
        let url = try #require(URL(string: "https://example.com"))
        func response(_ headers: [String: String], status: Int) throws -> HTTPURLResponse {
            try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        }
        #expect(SiteCheck.isCheck(try response(["cf-mitigated": "challenge"], status: 403)))
        #expect(!SiteCheck.isCheck(try response(["server": "cloudflare"], status: 403)))
        #expect(!SiteCheck.isCheck(try response([:], status: 200)))
    }
}

/// A site that answers with a check until its button has been pressed.
private final class CheckedSiteServer: Sendable {
    let articleRequests = LockIsolated(0)
    private let listener: NWListener
    private let queue = DispatchQueue(label: "CheckedSiteServer")

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [queue, articleRequests] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = String(bytes: data ?? Data(), encoding: .utf8) ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                if path.hasSuffix(".png") {
                    Self.respond(on: connection, status: "404 Not Found", body: "")
                } else if path == "/post", request.contains("cleared=1") {
                    articleRequests.withValue { $0 += 1 }
                    Self.respond(on: connection, status: "200 OK", body: Self.article)
                } else {
                    Self.respond(
                        on: connection,
                        status: "403 Forbidden",
                        body: Self.check,
                        header: "cf-mitigated: challenge\r\n"
                    )
                }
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
        return try #require(URL(string: "http://localhost:\(port)/post"))
    }

    func stop() {
        listener.cancel()
    }

    private static func respond(on connection: NWConnection, status: String, body: String, header: String = "") {
        let body = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n\(header)"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static let check = """
        <!doctype html><html><head><title>Just a moment...</title></head><body>
        <h1>Performing security verification</h1>
        <p>This website uses a security service to protect against malicious bots.</p>
        <button id="pass" onclick="document.cookie = 'cleared=1; path=/'; location.reload()">I am human</button>
        </body></html>
        """

    private static let paragraph = """
        <p>The surveyor cut a mark into the wall, and from that mark every height in the country was measured, one careful line after another, across fields, rivers, and hills. It was slow work, done by hand, and it was done well enough to last.</p>
        """

    private static let article = """
        <!doctype html><html><head><title>Behind the check</title>
        <meta name="viewport" content="width=device-width"></head><body>
        <article><h1>Behind the check</h1>\(paragraph)
        <figure><img srcset="small.png 800w, large.png 4000w" sizes="100vw" alt="A mark"></figure>
        \(paragraph)\(paragraph)</article></body></html>
        """
}

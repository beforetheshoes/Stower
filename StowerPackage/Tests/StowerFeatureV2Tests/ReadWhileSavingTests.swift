import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// An article's text is saved, and readable, ahead of its full capture.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct ReadWhileSavingTests {
    private let now = Date(timeIntervalSince1970: 20_000)
    private let source = "https://example.com/post?utm_source=share"

    private func result(
        title: String = "A Post",
        canonical: String? = "https://example.com/post",
        body: String = "The text of the post.",
        state: ProcessingState = .ready
    ) -> IngestionResult {
        IngestionResult(
            title: title,
            sourceURL: source,
            canonicalURL: canonical,
            excerpt: body,
            author: nil,
            publishedAt: nil,
            siteName: "Example",
            heroImageURL: nil,
            readingTimeMinutes: 1,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: state,
            processingError: nil,
            document: ReaderDocument(title: title, blocks: [.paragraph([.text(body)])]),
            plainText: body,
            media: [],
            embeds: []
        )
    }

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    private func atFixedTime<R: Sendable>(_ operation: () async throws -> R) async rethrows -> R {
        try await withDependencies {
            $0.date.now = now
            $0.uuid = .incrementing
        } operation: {
            try await operation()
        }
    }

    // MARK: - Persistence

    @Test
    func textSavedAheadOfTheCaptureIsReadableAndMarkedAsStillSaving() async throws {
        let (_, repository) = try makeRepository()

        let item = try #require(try await atFixedTime { try await repository.createProvisionalItem(result()) })

        #expect(item.id == StowerRepository.stableItemID(from: "https://example.com/post"))
        #expect(item.processingState == .extracting)
        let document = try #require(try await repository.loadReaderDocument(item.id))
        expectNoDifference(document.blocks, [.paragraph([.text("The text of the post.")])])
        // The library row carries the same state, so it shows as in progress.
        let listed = try await repository.fetchLibrary(.all)
        #expect(listed.map(\.processingState) == [.extracting])
    }

    @Test
    func textIsNotSavedOverAnArticleTheLibraryAlreadyHas() async throws {
        let (_, repository) = try makeRepository()
        let captured = try await repository.createItemFromIngestion(result(body: "Captured text."))

        #expect(try await atFixedTime { try await repository.createProvisionalItem(result(body: "Fetched text.")) } == nil)

        let document = try #require(try await repository.loadReaderDocument(captured.id))
        expectNoDifference(document.blocks, [.paragraph([.text("Captured text.")])])
        #expect(try await repository.loadItem(captured.id)?.processingState == .ready)
    }

    @Test
    func theCaptureFinishesTheArticleInPlaceAndKeepsWhatTheReaderDid() async throws {
        let (_, repository) = try makeRepository()
        let provisional = try #require(try await atFixedTime { try await repository.createProvisionalItem(result()) })
        try await repository.setStarred(provisional.id, true)
        try await repository.saveReadingProgress(provisional.id, 3)

        // The rendered page names a different canonical URL than the plain
        // HTML did. On its own that would produce a different item ID.
        let finished = try await repository.createItemFromIngestion(
            result(
                title: "A Post, Rendered",
                canonical: "https://example.com/posts/a-post",
                body: "The rendered text."
            )
        )

        #expect(finished.id == provisional.id)
        #expect(finished.processingState == .ready)
        #expect(finished.title == "A Post, Rendered")
        #expect(finished.isStarred)
        #expect(finished.lastReadBlockIndex == 3)
        #expect(finished.createdAt == provisional.createdAt)
        let items = try await repository.fetchLibrary(.all)
        #expect(items.map(\.id) == [provisional.id])
        let document = try #require(try await repository.loadReaderDocument(provisional.id))
        expectNoDifference(document.blocks, [.paragraph([.text("The rendered text.")])])
    }

    @Test
    func savingAnArticleAgainStillStartsItAfresh() async throws {
        // Only a provisional row is finished in place. Saving a URL the
        // library already has captured keeps its existing behaviour.
        let (_, repository) = try makeRepository()
        let first = try await repository.createItemFromIngestion(result())
        try await repository.setStarred(first.id, true)

        let second = try await repository.createItemFromIngestion(result(body: "Saved again."))

        #expect(second.id == first.id)
        #expect(second.isStarred == false)
    }

    @Test
    func aFailedCaptureLeavesTheTextReadableAndSaysWhy() async throws {
        let (_, repository) = try makeRepository()
        let item = try #require(try await atFixedTime { try await repository.createProvisionalItem(result()) })

        try await atFixedTime { try await repository.markProvisionalCapture(source, "The page took too long to load.") }
        var loaded = try #require(try await repository.loadItem(item.id))
        #expect(loaded.processingState == .partial)
        #expect(loaded.processingError == "The page took too long to load.")
        #expect(try await repository.loadReaderDocument(item.id) != nil)

        // A retry shows it as saving again, and can still finish it in place.
        try await atFixedTime { try await repository.markProvisionalCapture(source, nil) }
        loaded = try #require(try await repository.loadItem(item.id))
        #expect(loaded.processingState == .extracting)
        #expect(loaded.processingError == nil)
        #expect(try await repository.createItemFromIngestion(result()).id == item.id)
    }

    @Test
    func markingACaptureDoesNotTouchAnArticleThatIsAlreadyCaptured() async throws {
        let (_, repository) = try makeRepository()
        let item = try await repository.createItemFromIngestion(result())

        try await repository.markProvisionalCapture(source, "Failed.")

        let loaded = try #require(try await repository.loadItem(item.id))
        #expect(loaded.processingState == .ready)
        #expect(loaded.processingError == nil)
    }

    @Test
    func aNewSaveIsClaimedAheadOfOlderUpkeep() async throws {
        let (database, repository) = try makeRepository()
        let old = now.addingTimeInterval(-600)
        try await database.write { db in
            try IngestionJobLocalTable.insert {
                IngestionJobLocalTable(id: UUID(1), kind: "uploadAsset", payload: "upload-1", createdAt: old)
                IngestionJobLocalTable(id: UUID(2), kind: "hydrate", payload: "hydrate-1", createdAt: old)
                IngestionJobLocalTable(id: UUID(3), kind: "url", payload: "https://example.com/new", createdAt: now)
                IngestionJobLocalTable(id: UUID(4), kind: "url", payload: "https://example.com/newer", createdAt: now + 1)
            }
            .execute(db)
        }

        var claimed = [String]()
        while let job = try await repository.claimNextIngestionJob(now) {
            claimed.append(job.payload)
        }

        // Saves first, oldest first among themselves; then the rest in order.
        expectNoDifference(
            claimed,
            ["https://example.com/new", "https://example.com/newer", "upload-1", "hydrate-1"]
        )
    }

    @Test
    func aSaveStopsBeingListedAsPendingOnceItsTextIsInTheLibrary() async throws {
        let (database, repository) = try makeRepository()
        try await withDependencies {
            $0.date.now = now
            $0.uuid = .incrementing
        } operation: {
            try await repository.enqueueIngestionJob(.url, source)
            let pending = try await repository.fetchPendingSaves()
            #expect(pending.map(\.payload) == [source])
            #expect(PendingSave.notYetArrived(pending, among: []).count == 1)

            let item = try #require(try await repository.createProvisionalItem(result()))

            // The job is still queued, but the article has taken its place.
            #expect(try await repository.fetchPendingSaves().count == 1)
            #expect(PendingSave.notYetArrived(pending, among: [item]).isEmpty)
        }
        _ = database
    }

    // MARK: - Fetching the text

    private func page(paragraphs: Int, head: String = "") -> String {
        let body = (1...max(paragraphs, 1))
            .map { "<p>Paragraph \($0) of the article, with enough words in it to count as real prose rather than a label.</p>" }
            .joined(separator: "\n")
        return """
            <!doctype html>
            <html><head><title>Plain Page</title>\(head)</head>
            <body><nav><a href="/">Home</a></nav>
            <article><h1>Plain Page</h1>\(body)</article>
            </body></html>
            """
    }

    @Test
    func anArticleIsReadFromPlainHTMLWithoutRenderingThePage() async throws {
        let sourceURL = try #require(URL(string: source))
        let finalURL = try #require(URL(string: "https://example.com/post"))

        let result = try #require(
            try await ReadableTextClient.readableText(
                html: page(paragraphs: 12, head: #"<link rel="canonical" href="https://example.com/canonical-post">"#),
                sourceURL: sourceURL,
                finalURL: finalURL
            )
        )

        #expect(result.title == "Plain Page")
        #expect(result.sourceURL == source)
        #expect(result.canonicalURL == "https://example.com/canonical-post")
        #expect(result.renderFormat == .structuredV1)
        #expect(result.sourceHTML.isEmpty)
        #expect(result.plainText.contains("Paragraph 12 of the article"))
        #expect(!result.plainText.contains("Home"))
        #expect(result.document.blocks.count >= 12)
    }

    @Test
    func withoutACanonicalLinkTheAddressTheRequestEndedAtIsUsed() async throws {
        // The capture falls back the same way, so both name the same item.
        let sourceURL = try #require(URL(string: source))
        let finalURL = try #require(URL(string: "https://example.com/post"))

        let result = try #require(
            try await ReadableTextClient.readableText(html: page(paragraphs: 12), sourceURL: sourceURL, finalURL: finalURL)
        )

        #expect(result.canonicalURL == "https://example.com/post")
    }

    @Test
    func theTitleIsTheOneTheCaptureWillGiveIt() async throws {
        // An encyclopedia entry's structured "headline" is a description of
        // the subject; the rendered capture titles it by its heading.
        let url = try #require(URL(string: "https://example.org/wiki/Instapaper"))
        let paragraphs = (1...12)
            .map { "<p>Paragraph \($0) of the entry, with enough words in it to count as real text.</p>" }
            .joined()
        let html = """
            <html><head><title>Instapaper - Example Encyclopedia</title>
            <script type="application/ld+json">
            {"@context":"https://schema.org","@type":"Article","name":"Instapaper","headline":"read later web service and app"}
            </script></head>
            <body><main><h1>Instapaper</h1>\(paragraphs)</main></body></html>
            """

        let result = try #require(try await ReadableTextClient.readableText(html: html, sourceURL: url, finalURL: url))

        #expect(result.title == "Instapaper")
    }

    @Test
    func aGraphicThatIsNotAPictureIsNotMadeTheLeadImage() async throws {
        func hero(_ images: String) async throws -> String? {
            let html = page(paragraphs: 8).replacingOccurrences(of: "<h1>Plain Page</h1>", with: "<h1>Plain Page</h1>\(images)")
            let url = try #require(URL(string: "https://example.com/post"))
            return try await ReadableTextClient.readableText(html: html, sourceURL: url, finalURL: url)?.heroImageURL
        }
        // A title set as a graphic, a navigation image map and a spacer come
        // before the first real picture.
        #expect(
            try await hero("""
                <img src="/title.gif" width="410" height="45">
                <img src="/nav.gif" width="600" height="400" usemap="#nav">
                <img src="/spacer.gif" width="1" height="1">
                <img src="/photo.jpg" width="800" height="600">
                """) == "https://example.com/photo.jpg"
        )
        // An image that does not say how big it is may still be the picture.
        #expect(try await hero(#"<img src="/unsized.jpg">"#) == "https://example.com/unsized.jpg")
        #expect(try await hero(#"<img src="/title.gif" width="410" height="45">"#) == nil)
        // The page's own choice is not second-guessed.
        let named = page(paragraphs: 8, head: #"<meta property="og:image" content="https://example.com/chosen.png">"#)
        let url = try #require(URL(string: "https://example.com/post"))
        #expect(
            try await ReadableTextClient.readableText(html: named, sourceURL: url, finalURL: url)?.heroImageURL
                == "https://example.com/chosen.png"
        )
    }

    @Test
    func theArticlesOwnHeadlineIsNotShownUnderTheReadersTitle() throws {
        let url = try #require(URL(string: "https://example.com/post"))
        func readerHTML(_ article: String) throws -> String {
            try RenderedArticleExtractor.extract(
                renderedHTML: "<html><head><title>Plain Page</title></head><body><article>\(article)</article></body></html>",
                sourceURL: url,
                readability: MozillaReadabilityResult(title: "Plain Page")
            ).readerHTML
        }
        let body = "<p>The first paragraph of the article, long enough to be taken for prose by the extractor.</p>"

        let repeated = try readerHTML("<h1>Plain  page</h1>\(body)<h2>Plain Page</h2>")
        // Once, in the reader's own header; the later section heading stays.
        #expect(repeated.components(separatedBy: "<h1").count - 1 == 1)
        #expect(repeated.contains("<h2"))
        // The first block of the page is the first block of the document.
        #expect(repeated.contains(#"<p data-block-index="0">The first paragraph"#))

        // A heading that says something else is the article's, and is kept.
        #expect(try readerHTML("<h1>Another Heading</h1>\(body)").components(separatedBy: "<h1").count - 1 == 2)
        // So is one that only turns up well into the text.
        let late = String(repeating: body, count: 3) + "<h1>Plain Page</h1>" + body
        #expect(try readerHTML(late).components(separatedBy: "<h1").count - 1 == 2)
    }

    @Test
    func theOpeningParagraphIsNotShownASecondTimeAsAStandfirst() throws {
        let opening = "If you collected lists of techniques for doing great work in a lot of different fields, what would the intersection look like?"
        let article = "\(opening) I decided to find out by making it. Partly my goal was to create a guide."
        #expect(RenderedArticleExtractor.repeatsOpening(opening, of: article))
        // Cut short with an ellipsis, it is still the opening.
        #expect(RenderedArticleExtractor.repeatsOpening("  If you collected  lists of techniques for doing great work…", of: article))
        #expect(RenderedArticleExtractor.repeatsOpening("A summary written by an editor, saying what the piece is about.", of: article) == false)
        // Too short to tell apart from a coincidence.
        #expect(RenderedArticleExtractor.repeatsOpening("If you", of: article) == false)

        let url = try #require(URL(string: "https://example.com/post"))
        func deckCount(description: String) throws -> Int {
            let html = """
                <html><head><title>Great Work</title><meta name="description" content="\(description)"></head>
                <body><article><h1>Great Work</h1><p>\(article)</p><p>\(article)</p></article></body></html>
                """
            let extraction = try RenderedArticleExtractor.extract(
                renderedHTML: html,
                sourceURL: url,
                readability: MozillaReadabilityResult(title: "Great Work", excerpt: description)
            )
            return extraction.readerHTML.components(separatedBy: #"class="stower-deck""#).count - 1
        }
        #expect(try deckCount(description: opening) == 0)
        #expect(try deckCount(description: "A summary written by an editor, saying what the piece is about.") == 1)
    }

    @Test
    func aPageWithoutItsArticleInTheHTMLIsLeftToTheCapture() async throws {
        let url = try #require(URL(string: "https://example.com/app"))
        let shell = """
            <html><head><title>App</title></head>
            <body><div id="root"></div><noscript>You need to enable JavaScript to run this app.</noscript></body></html>
            """

        #expect(try await ReadableTextClient.readableText(html: shell, sourceURL: url, finalURL: url) == nil)
        #expect(try await ReadableTextClient.readableText(html: page(paragraphs: 2), sourceURL: url, finalURL: url) == nil)
    }

    @Test
    func imagesWaitingOnALazyLoaderGetTheirRealAddress() throws {
        let base = try #require(URL(string: "https://example.com/post"))
        let html = """
            <html><body>
            <img id="lazy" src="data:image/gif;base64,R0lGOD" data-src="https://example.com/real.jpg">
            <img id="eager" src="https://example.com/shown.jpg" data-src="https://example.com/other.jpg">
            </body></html>
            """

        let promoted = try ReadableTextClient.promotingDeferredImages(html, baseURL: base)

        #expect(promoted.contains(#"src="https://example.com/real.jpg""#))
        #expect(promoted.contains(#"src="https://example.com/shown.jpg""#))
    }

    @Test
    func htmlIsDecodedWithTheCharsetItDeclares() throws {
        let latin1 = try #require(#"<meta charset="iso-8859-1"><p>café</p>"#.data(using: .isoLatin1))
        #expect(ReadableTextClient.decodeHTML(latin1, declaredEncoding: nil)?.contains("café") == true)
        #expect(ReadableTextClient.decodeHTML(latin1, declaredEncoding: "iso-8859-1")?.contains("café") == true)
        #expect(ReadableTextClient.decodeHTML(Data("<p>naïve</p>".utf8), declaredEncoding: nil)?.contains("naïve") == true)
    }

    // MARK: - Save client

    @Test
    func theSaveClientStoresFetchedTextAndTheCaptureThenFinishesIt() async throws {
        let (_, repository) = try makeRepository()
        let url = try #require(URL(string: source))
        let fetched = result(body: "Fetched text.")
        let captured = result(title: "Captured", body: "Captured text.")

        try await withDependencies {
            $0.date.now = now
            $0.stowerRepository = repository
            $0.readableTextClient = ReadableTextClient { _ in fetched }
            $0.urlIngestionClient = URLIngestionClient { _ in captured }
        } operation: {
            let item = try #require(try await ArticleSaveClient.live.saveReadableText(url))
            #expect(item.processingState == .extracting)

            let saved = try await ArticleSaveClient.live.save(url)
            #expect(saved.item.id == item.id)
            #expect(saved.item.title == "Captured")
            #expect(saved.item.processingState == .ready)

            // Nothing left to do for an article that is already saved.
            #expect(try await ArticleSaveClient.live.saveReadableText(url) == nil)
        }
    }

    @Test
    func textTheCaptureReportsPartWayIsReadableBeforeItFinishes() async throws {
        let (_, repository) = try makeRepository()
        let url = try #require(URL(string: source))
        let early = result(body: "Text the page drew with its scripts.")
        let captured = result(title: "Captured", body: "Captured text.")
        let readableDuringCapture = LockIsolated<ProcessingState?>(nil)

        try await withDependencies {
            $0.date.now = now
            $0.uuid = .incrementing
            $0.stowerRepository = repository
            // Nothing to fetch ahead of time: the text only exists once the
            // page has run.
            $0.readableTextClient = ReadableTextClient { _ in nil }
            $0.urlIngestionClient = URLIngestionClient { _ in
                await WebCaptureProgress.onText?(early)
                let listed = try await repository.fetchLibrary(.all)
                readableDuringCapture.setValue(listed.first?.processingState)
                return captured
            }
        } operation: {
            #expect(try await ArticleSaveClient.live.saveReadableText(url) == nil)
            let saved = try await ArticleSaveClient.live.save(url)

            #expect(readableDuringCapture.value == .extracting)
            #expect(saved.item.title == "Captured")
            #expect(saved.item.processingState == .ready)
            #expect(try await repository.fetchLibrary(.all).count == 1)
        }
    }

    @Test
    func textReportedByACaptureThatThenFailsIsKept() async throws {
        let (_, repository) = try makeRepository()
        let url = try #require(URL(string: source))
        let early = result(body: "Text the page drew with its scripts.")

        try await withDependencies {
            $0.date.now = now
            $0.uuid = .incrementing
            $0.stowerRepository = repository
            $0.readableTextClient = ReadableTextClient { _ in nil }
            $0.urlIngestionClient = URLIngestionClient { _ in
                await WebCaptureProgress.onText?(early)
                throw URLError(.timedOut)
            }
        } operation: {
            await #expect(throws: URLError.self) {
                _ = try await ArticleSaveClient.live.save(url)
            }
            let item = try #require(try await repository.fetchLibrary(.all).first)
            #expect(item.processingState == .partial)
            #expect(try await repository.loadReaderDocument(item.id) != nil)
        }
    }

    @Test
    func aCaptureThatFailsLeavesTheFetchedTextInPlace() async throws {
        let (_, repository) = try makeRepository()
        let url = try #require(URL(string: source))
        let fetched = result(body: "Fetched text.")

        try await withDependencies {
            $0.date.now = now
            $0.stowerRepository = repository
            $0.readableTextClient = ReadableTextClient { _ in fetched }
            $0.urlIngestionClient = URLIngestionClient { _ in throw URLError(.timedOut) }
        } operation: {
            let item = try #require(try await ArticleSaveClient.live.saveReadableText(url))

            await #expect(throws: URLError.self) {
                _ = try await ArticleSaveClient.live.save(url)
            }

            let loaded = try #require(try await repository.loadItem(item.id))
            #expect(loaded.processingState == .partial)
            #expect(loaded.processingError?.hasPrefix("Only the text was saved") == true)
            #expect(try await repository.loadReaderDocument(item.id) != nil)
        }
    }
}

@MainActor
@Suite
struct ReadableTextRequestTests {
    private func pendingURL(_ id: Int, _ url: String) -> PendingSave {
        PendingSave(
            id: UUID(id),
            kind: .url,
            payload: url,
            isProcessing: false,
            createdAt: Date(timeIntervalSince1970: 1000)
        )
    }

    @Test
    func aQueuedArticleHasItsTextFetchedWhileTheQueueIsStillBusy() async throws {
        let pending = [
            pendingURL(1, "https://example.com/one"),
            PendingSave(id: UUID(2), kind: .pdf, payload: "/tmp/a.pdf", isProcessing: false, createdAt: .distantPast),
            pendingURL(3, "not a url"),
        ]
        let fetched = LockIsolated<[URL]>([])
        // The queue is held up, as it is behind a slow capture or upload.
        let (queueHeld, releaseQueue) = AsyncStream<Void>.makeStream()
        let (textFetched, noteTextFetched) = AsyncStream<Void>.makeStream()

        let store = TestStore(initialState: IngestionFeature.State()) {
            IngestionFeature()
        } withDependencies: {
            $0.stowerRepository.fetchPendingSaves = { pending }
            $0.stowerRepository.claimNextIngestionJob = { _ in
                for await _ in queueHeld { break }
                return nil
            }
            $0.stowerRepository.fetchFailedIngestionJobs = { [] }
            $0.articleSaveClient.saveReadableText = { url in
                fetched.withValue { $0.append(url) }
                noteTextFetched.yield()
                return nil
            }
            $0.date.now = Date(timeIntervalSince1970: 1000)
        }

        await store.send(.saveQueued) {
            $0.pendingSaveCount = 1
            $0.activeDrainCount = 1
        }
        await store.receive(.pendingSavesLoaded(pending)) {
            $0.readableTextRequests = [UUID(1)]
        }
        for await _ in textFetched { break }
        #expect(fetched.value.map(\.absoluteString) == ["https://example.com/one"])

        releaseQueue.yield()
        await store.receive(.failedImportsLoaded([]))
        await store.receive(.drainFinished) {
            $0.activeDrainCount = 0
            $0.pendingSaveCount = 0
        }
    }

    @Test
    func theSameArticleIsNotFetchedTwiceAndFinishedOnesAreForgotten() async throws {
        let first = [pendingURL(1, "https://example.com/one")]
        let second = [pendingURL(1, "https://example.com/one"), pendingURL(2, "https://example.com/two")]
        let fetched = LockIsolated<[String]>([])

        let store = TestStore(initialState: IngestionFeature.State()) {
            IngestionFeature()
        } withDependencies: {
            $0.articleSaveClient.saveReadableText = { url in
                fetched.withValue { $0.append(url.absoluteString) }
                return nil
            }
        }

        await store.send(.pendingSavesLoaded(first)) {
            $0.readableTextRequests = [UUID(1)]
        }
        await store.send(.pendingSavesLoaded(second)) {
            $0.readableTextRequests = [UUID(1), UUID(2)]
        }
        await store.send(.pendingSavesLoaded([pendingURL(2, "https://example.com/two")])) {
            $0.readableTextRequests = [UUID(2)]
        }
        await store.finish()
        #expect(fetched.value == ["https://example.com/one", "https://example.com/two"])
    }

    @Test
    func everyQueuedArticleIsFetchedAFewAtATime() async throws {
        let pending = (1...20).map { pendingURL($0, "https://example.com/\($0)") }
        let fetched = LockIsolated(0)
        let inFlight = LockIsolated(0)
        let mostAtOnce = LockIsolated(0)

        let store = TestStore(initialState: IngestionFeature.State()) {
            IngestionFeature()
        } withDependencies: {
            $0.articleSaveClient.saveReadableText = { _ in
                let now = inFlight.withValue { count in
                    count += 1
                    return count
                }
                mostAtOnce.withValue { $0 = max($0, now) }
                await Task.yield()
                inFlight.withValue { $0 -= 1 }
                fetched.withValue { $0 += 1 }
                return nil
            }
        }

        await store.send(.pendingSavesLoaded(pending)) {
            $0.readableTextRequests = Set((1...20).map { UUID($0) })
        }
        await store.finish()
        #expect(fetched.value == 20)
        #expect(mostAtOnce.value <= IngestionFeature.readableTextConcurrency)
    }

    @Test
    func textThatCouldNotBeFetchedIsAskedForAgain() async throws {
        let pending = [pendingURL(1, "https://example.com/one")]
        let attempts = LockIsolated(0)
        let store = TestStore(initialState: IngestionFeature.State()) {
            IngestionFeature()
        } withDependencies: {
            $0.articleSaveClient.saveReadableText = { _ in
                #expect(QueuedSave.jobID == UUID(1))
                let attempt = attempts.withValue { count in
                    count += 1
                    return count
                }
                if attempt == 1 { throw URLError(.notConnectedToInternet) }
                return nil
            }
        }

        await store.send(.pendingSavesLoaded(pending)) {
            $0.readableTextRequests = [UUID(1)]
        }
        await store.receive(.readableTextFailed(UUID(1))) {
            $0.readableTextRequests = []
        }
        await store.send(.pendingSavesLoaded(pending)) {
            $0.readableTextRequests = [UUID(1)]
        }
        await store.finish()
        #expect(attempts.value == 2)
    }

    @Test
    func retryingAFailedSaveAsksForItsTextAgain() async throws {
        var state = IngestionFeature.State()
        state.readableTextRequests = [UUID(1)]
        let store = TestStore(initialState: state) {
            IngestionFeature()
        } withDependencies: {
            $0.date.now = Date(timeIntervalSince1970: 1000)
            $0.stowerRepository.claimNextIngestionJob = { _ in nil }
            $0.stowerRepository.fetchFailedIngestionJobs = { [] }
            $0.stowerRepository.fetchPendingSaves = { [] }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.retryFailedImportsTapped) {
            $0.readableTextRequests = []
        }
        await store.finish()
    }

    @Test
    func goingToTheBackgroundForgetsWhatWasAskedForSoItIsAskedAgain() async throws {
        var state = IngestionFeature.State()
        state.readableTextRequests = [UUID(1)]
        let store = TestStore(initialState: state) {
            IngestionFeature()
        }

        await store.send(.sceneDidEnterBackground) {
            $0.readableTextRequests = []
        }
    }
}

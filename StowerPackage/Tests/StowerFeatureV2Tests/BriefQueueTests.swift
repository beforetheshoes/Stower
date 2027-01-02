import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

@Suite(.dependencies { $0.controlRepositoryWrites() })
struct BriefQueueTests {
    private static let text = Array(repeating: "The keeper climbed the tower before dawn.", count: 20).joined(separator: " ")

    private let brief = ArticleBrief(point: "A keeper climbs a tower.", takeaways: ["It is dark."], kind: .story)

    private func makeRepository() throws -> (any DatabaseWriter, StowerRepository) {
        let database = try StowerDatabase.makeDatabase()
        return (database, StowerRepository.live(database: database, cloudSyncClient: .noop))
    }

    private func save(
        _ title: String,
        in repository: StowerRepository,
        _ database: any DatabaseWriter,
        text: String = Self.text,
        day: Double = 0
    ) async throws -> UUID {
        var result = IngestionResult.sharedText(text)
        result.title = title
        let id = try await repository.createItemFromIngestion(result).id
        try await database.write { db in
            try SavedItemSyncTable.find(id)
                .update { $0.createdAt = Date(timeIntervalSince1970: day * 86_400) }
                .execute(db)
        }
        return id
    }

    private func worker(
        _ repository: StowerRepository,
        conditions: BriefConditions = BriefConditions(isModelAvailable: { true }, hasPowerToSpare: { true }),
        topics: @escaping @Sendable (TopicSource) async throws -> ArticleTopics = { _ in .none },
        make: @escaping @Sendable (ArticleBriefRequest) async throws -> ArticleBrief
    ) -> BriefQueueWorker {
        BriefQueueWorker(
            work: BriefWork(client: ArticleBriefClient { request, _ in try await make(request) }, repository: repository),
            topicsClient: ArticleTopicsClient(topics: topics),
            conditions: conditions
        ) { Date(timeIntervalSince1970: 1000) }
    }

    // MARK: What is next

    @Test
    func theNewestUnreadArticleComesFirst() async throws {
        let (database, repository) = try makeRepository()
        let old = try await save("Old", in: repository, database, day: 1)
        let new = try await save("New", in: repository, database, day: 3)
        let read = try await save("Read", in: repository, database, day: 4)
        try await repository.setReadStatus(read, true)
        let deleted = try await save("Deleted", in: repository, database, day: 5)
        try await repository.deleteItem(deleted)

        #expect(try await repository.nextBriefCandidate(1, []) == new)
        #expect(try await repository.nextBriefCandidate(1, [new]) == old)
        #expect(try await repository.nextBriefCandidate(1, [new, old]) == nil)
    }

    @Test
    func booksAndUnfinishedSavesAreLeftAlone() async throws {
        let (database, repository) = try makeRepository()
        let book = try await save("Book", in: repository, database)
        let pending = try await save("Pending", in: repository, database)
        try await database.write { db in
            try SavedItemSyncTable.find(book)
                .update { $0.canonicalURL = #bind(SavedItem.importedBookURLPrefix + "abc") }
                .execute(db)
            try SavedItemContentLocalTable.find(pending)
                .update { $0.localStatus = ProvisionalContentStatus.capturePending }
                .execute(db)
        }
        #expect(try await repository.nextBriefCandidate(1, []) == nil)
    }

    @Test
    func anArticleIsTriedThreeTimesAndAgainWhenItsTextChanges() async throws {
        let (database, repository) = try makeRepository()
        let id = try await save("Hard", in: repository, database)
        for _ in 1...3 {
            #expect(try await repository.nextBriefCandidate(1, []) == id)
            let source = try #require(try await repository.loadBriefSource(id))
            try await repository.saveBriefFailure(source, 1, false)
        }
        #expect(try await repository.nextBriefCandidate(1, []) == nil)
        #expect(try await repository.nextBriefCandidate(2, []) == id)

        try await database.write { db in
            try SavedItemContentLocalTable.find(id)
                .update {
                    $0.plainText = "New text."
                    $0.updatedAt = Date(timeIntervalSince1970: 9_000_000)
                }
                .execute(db)
        }
        #expect(try await repository.nextBriefCandidate(1, []) == id)
    }

    @Test
    func theSameTextWrittenAgainKeepsItsBrief() async throws {
        let (database, repository) = try makeRepository()
        let id = try await save("Same", in: repository, database)
        let source = try #require(try await repository.loadBriefSource(id))
        try await repository.saveBrief(source, 1, brief)
        #expect(try await repository.nextBriefCandidate(1, []) == nil)

        try await database.write { db in
            try SavedItemContentLocalTable.find(id)
                .update { $0.updatedAt = Date(timeIntervalSince1970: 9_000_000) }
                .execute(db)
        }
        #expect(try await repository.nextBriefCandidate(1, []) == id)
        #expect(try await repository.keepUnchangedBrief(id, 1))
        #expect(try await repository.nextBriefCandidate(1, []) == nil)
        #expect(try await repository.loadBrief(id, 1)?.brief == brief)
    }

    /// The content table holds whole articles. Reading through it to find the
    /// next one could still be running when iOS suspends the app.
    @Test
    func findingTheNextArticleDoesNotReadArticleText() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("One", in: repository, database)
        let plan = try await database.read { db in
            let statement = StowerRepository.briefCandidates(promptVersion: 1, excluding: [])
            return try #sql("EXPLAIN QUERY PLAN \(statement)", as: (Int, Int, Int, String).self)
                .fetchAll(db)
                .map(\.3)
        }
        for step in plan where step.contains("savedItemContentLocalTables") {
            #expect(step.contains("COVERING INDEX"), "\(step)")
        }
        #expect(plan.contains { $0.contains("savedItemContentLocalTables") })
    }

    // MARK: A run

    @Test
    func aRunMakesABriefForEachArticleNewestFirst() async throws {
        let (database, repository) = try makeRepository()
        let old = try await save("Old", in: repository, database, day: 1)
        let new = try await save("New", in: repository, database, day: 2)
        let titles = LockIsolated([String]())
        let stop = await worker(repository) { [brief] request in
            titles.withValue { $0.append(request.title) }
            return brief
        }
        .run()
        #expect(stop == .finished)
        #expect(titles.value == ["New", "Old"])
        #expect(try await repository.loadBrief(old, 1)?.brief == brief)
        #expect(try await repository.loadBrief(new, 1)?.brief == brief)
    }

    @Test
    func aRefusedArticleDoesNotHoldUpTheNext() async throws {
        let (database, repository) = try makeRepository()
        let fine = try await save("Fine", in: repository, database, day: 1)
        let refused = try await save("Refused", in: repository, database, day: 2)
        let stop = await worker(repository) { [brief] request in
            if request.title == "Refused" { throw BriefModelError.refused }
            return brief
        }
        .run()
        #expect(stop == .finished)
        #expect(try await repository.loadBrief(fine, 1) != nil)
        #expect(try await database.read { try ArticleBriefLocalTable.find(refused).fetchOne($0) }?.failedAttempts == 1)
    }

    @Test
    func aRateLimitPausesWithoutCountingAgainstTheArticle() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("One", in: repository, database)
        let limited = await worker(repository) { _ in
            throw BriefModelError.rateLimited(until: Date(timeIntervalSince1970: 1300))
        }
        .run()
        #expect(limited == .waiting(.seconds(300)))
        let unavailable = await worker(repository) { _ in throw BriefModelError.unavailable }.run()
        #expect(unavailable == .waiting(BriefQueueWorker.recheck))
        #expect(try await database.read { try ArticleBriefLocalTable.fetchCount($0) } == 0)
    }

    @Test
    func lowPowerStopsTheRunBeforeTheModelIsAsked() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("One", in: repository, database)
        let conditions = BriefConditions(isModelAvailable: { true }, hasPowerToSpare: { false })
        let stop = await worker(repository, conditions: conditions) { _ in
            Issue.record("The model was asked")
            throw BriefModelError.refused
        }
        .run()
        #expect(stop == .waiting(BriefQueueWorker.recheck))
    }

    @Test
    func veryShortAndVeryLongTextIsSkippedForGood() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("Short", in: repository, database, text: "Just a note.")
        _ = try await save("Long", in: repository, database, text: String(repeating: "word ", count: 40_000))
        let stop = await worker(repository) { _ in
            Issue.record("The model was asked")
            throw BriefModelError.refused
        }
        .run()
        #expect(stop == .finished)
        #expect(try await repository.nextBriefCandidate(1, []) == nil)
    }

    @Test
    func articlesAreFiledAfterTheBriefsReadOnesToo() async throws {
        let (database, repository) = try makeRepository()
        let read = try await save("Read", in: repository, database, day: 1)
        try await repository.setReadStatus(read, true)
        let new = try await save("New", in: repository, database, day: 2)
        let topics = ArticleTopics(subject: "space", topics: ["moon"], meaning: [1], topicMeaning: [1])
        let asked = LockIsolated([String]())
        let worker = worker(repository) { source in
            asked.withValue { $0.append(source.text) }
            return topics
        } make: { [brief] _ in brief }
        #expect(await worker.run() == .finished)
        #expect(asked.value.first == "A keeper climbs a tower.\nIt is dark.")
        #expect(asked.value.count == 2)
        #expect(try await repository.related.articles(new, 3).map(\.id) == [read])
    }

    @Test
    func aBusyModelKeepsWhatWasFiledBeforeIt() async throws {
        let (database, repository) = try makeRepository()
        for day in 1...2 { _ = try await save("Article \(day)", in: repository, database, day: Double(day)) }
        let worker = worker(repository) { source in
            guard source.title == "Article 2" else { throw BriefModelError.rateLimited(until: nil) }
            return .none
        } make: { [brief] _ in brief }
        #expect(await worker.run() == .waiting(BriefQueueWorker.recheck))
        #expect(try await repository.related.nextUnfiled(1, [])?.title == "Article 1")
    }

    @Test
    func cancellingWritesNothing() async throws {
        let (database, repository) = try makeRepository()
        _ = try await save("One", in: repository, database)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let worker = worker(repository) { _ in
            start.yield()
            return try await Task.never()
        }
        let run = Task { await worker.run() }
        for await _ in started { break }
        run.cancel()
        #expect(await run.value == .finished)
        #expect(try await database.read { try ArticleBriefLocalTable.fetchCount($0) } == 0)
    }
}

@MainActor
@Suite
struct BriefQueueFeatureTests {
    private func store(
        _ prepare: (inout DependencyValues) -> Void = { _ in }
    ) -> TestStoreOf<BriefQueueFeature> {
        TestStore(initialState: BriefQueueFeature.State()) {
            BriefQueueFeature()
        } withDependencies: {
            $0.briefConditions = BriefConditions(isModelAvailable: { true }, hasPowerToSpare: { true })
            $0.date.now = Date(timeIntervalSince1970: 1000)
            $0.stowerRepository.nextBriefCandidate = { _, _ in nil }
            prepare(&$0)
        }
    }

    @Test
    func aSaveStartsARun() async {
        let store = store()
        await store.send(.workMayBeWaiting) { $0.isWorking = true }
        await store.receive(.stopped(.finished)) { $0.isWorking = false }
    }

    @Test
    func nothingRunsWithoutTheSettingOrTheModel() async {
        let off = store()
        off.state.$isEnabled.withLock { $0 = false }
        await off.send(.workMayBeWaiting)
        off.state.$isEnabled.withLock { $0 = true }

        let noModel = store { $0.briefConditions.isModelAvailable = { false } }
        await noModel.send(.workMayBeWaiting)
    }

    @Test
    func aSaveDuringARunIsNotMissed() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let store = store {
            $0.stowerRepository.nextBriefCandidate = { _, _ in
                for await _ in gate { break }
                return nil
            }
        }
        await store.send(.workMayBeWaiting) { $0.isWorking = true }
        await store.send(.workMayBeWaiting) { $0.needsAnotherRun = true }
        open.yield()
        await store.receive(.stopped(.finished)) { $0.needsAnotherRun = false }
        open.yield()
        await store.receive(.stopped(.finished)) { $0.isWorking = false }
    }

    @Test
    func aPausedRunStartsAgainLater() async {
        let clock = TestClock()
        let hasPower = LockIsolated(false)
        let store = store {
            $0.continuousClock = clock
            $0.briefConditions.hasPowerToSpare = { hasPower.value }
        }
        await store.send(.workMayBeWaiting) { $0.isWorking = true }
        await store.receive(.stopped(.waiting(BriefQueueWorker.recheck))) { $0.isWorking = false }
        hasPower.setValue(true)
        await clock.advance(by: BriefQueueWorker.recheck)
        await store.receive(.workMayBeWaiting) { $0.isWorking = true }
        await store.receive(.stopped(.finished)) { $0.isWorking = false }
    }

    @Test
    func theBackgroundAndArticleToolsStopARun() async {
        let store = store {
            $0.stowerRepository.nextBriefCandidate = { _, _ in try await Task.never() }
        }
        await store.send(.workMayBeWaiting) { $0.isWorking = true }
        await store.send(.sceneDidEnterBackground) {
            $0.isWorking = false
            $0.isSceneInBackground = true
        }
        await store.send(.workMayBeWaiting)
        await store.send(.sceneDidBecomeActive) { $0.isSceneInBackground = false }

        await store.send(.workMayBeWaiting) { $0.isWorking = true }
        await store.send(.holdChanged(true)) {
            $0.isWorking = false
            $0.isOnHold = true
        }
        await store.send(.workMayBeWaiting)
        await store.send(.holdChanged(false)) {
            $0.isWorking = true
            $0.isOnHold = false
        }
        await store.send(.sceneDidEnterBackground) {
            $0.isWorking = false
            $0.isSceneInBackground = true
        }
    }

    @Test
    func turningTheSettingOffStopsTheRun() async {
        let store = store {
            $0.stowerRepository.nextBriefCandidate = { _, _ in try await Task.never() }
        }
        await store.send(.workMayBeWaiting) { $0.isWorking = true }
        store.state.$isEnabled.withLock { $0 = false }
        await store.send(.settingChanged) {
            $0.$isEnabled.withLock { $0 = false }
            $0.isWorking = false
        }
    }
}

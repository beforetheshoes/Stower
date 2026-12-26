import ComposableArchitecture
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// Starring, tagging and deleting an article from the reader.
@MainActor
@Suite(
    .dependencies {
        try $0.bootstrapStowerDatabase(enableSync: false)
        $0.controlRepositoryWrites()
    }
)
struct ReaderOrganizeFeatureTests {
    @Dependency(\.stowerRepository)
    var repository

    private func savedItem() async throws -> SavedItem {
        var ingestion = IngestionResult.sharedText("Body")
        ingestion.title = "Open"
        return try await repository.createItemFromIngestion(ingestion)
    }

    private func loadedStore(_ item: SavedItem) async throws -> TestStoreOf<ReaderOrganizeFeature> {
        let store = TestStore(initialState: ReaderOrganizeFeature.State(itemID: item.id)) {
            ReaderOrganizeFeature()
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        await store.send(.task)
        try await eventually { store.state.filing != nil }
        return store
    }

    @Test
    func theStarIsWrittenAndFollowsChangesMadeElsewhere() async throws {
        let item = try await savedItem()
        let store = try await loadedStore(item)
        #expect(store.state.filing == ItemFiling())

        await store.send(.starButtonTapped)
        try await eventually { store.state.filing?.isStarred == true }
        #expect(try await repository.fetchLibrary(.starred).map(\.id) == [item.id])

        try await repository.setStarred(item.id, false)
        try await eventually { store.state.filing?.isStarred == false }

        // The value on screen, not the one the reader opened with.
        await store.send(.starButtonTapped)
        try await eventually { store.state.filing?.isStarred == true }
    }

    @Test
    func tagsTheArticleAlreadyHasAreShownAndCanBeRemoved() async throws {
        let item = try await savedItem()
        let kept = try await repository.createTag("kept", nil)
        let added = try await repository.createTag("added", nil)
        try await repository.addTag(item.id, kept.id)
        let store = try await loadedStore(item)
        #expect(store.state.filing?.tagIDs == [kept.id])
        #expect(store.state.tags.map(\.name) == ["added", "kept"])

        await store.send(.tagTapped(added.id))
        try await eventually { store.state.filing?.tagIDs == [kept.id, added.id] }
        await store.send(.tagTapped(kept.id))
        try await eventually { store.state.filing?.tagIDs == [added.id] }
    }

    @Test
    func aNewTagIsCreatedAndGivenToTheArticle() async throws {
        let item = try await savedItem()
        let store = try await loadedStore(item)

        await store.send(.newTagButtonTapped)
        #expect(store.state.newTag?.colorHex.isEmpty == false)
        await store.send(.newTagNameChanged("   "))
        await store.send(.newTagCreateButtonTapped)
        #expect(store.state.newTag != nil)

        await store.send(.newTagNameChanged(" recipes "))
        await store.send(.newTagCreateButtonTapped)
        #expect(store.state.newTag == nil)
        try await eventually { store.state.filing?.tagIDs.count == 1 }
        #expect(store.state.tags.map(\.name) == ["recipes"])
    }

    @Test
    func aDeletedArticleOffersToBeRestored() async throws {
        let item = try await savedItem()
        let store = try await loadedStore(item)

        await store.send(.deleteButtonTapped)
        await store.receive(.delegate(.deleted))
        try await eventually { store.state.filing?.isInTrash == true }
        await store.send(.restoreButtonTapped)
        try await eventually { store.state.filing?.isInTrash == false }
    }

    @Test
    func aFailedDeleteIsReportedAndKeepsTheArticleOpen() async {
        struct Failure: LocalizedError { var errorDescription: String? { "Disk full" } }
        let store = TestStore(initialState: ReaderOrganizeFeature.State(itemID: UUID(1))) {
            ReaderOrganizeFeature()
        } withDependencies: {
            $0.stowerRepository.deleteItem = { _ in throw Failure() }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.deleteButtonTapped)
        await store.receive(.failed("Disk full"))
        #expect(store.state.alert != nil)
    }

    @Test
    func deletingStopsFollowingASaveBeforeItIsClosed() async {
        let (updates, continuation) = AsyncThrowingStream<ItemContentStatus, any Error>.makeStream()
        let isFollowed = LockIsolated(true)
        continuation.onTermination = { _ in isFollowed.setValue(false) }
        let wasFollowedWhenDeleted = LockIsolated<Bool?>(nil)
        let item = SavedItem(title: "Open", content: "Body", processingState: .extracting)
        let store = TestStore(initialState: ReaderFeature.State(item: item)) {
            ReaderFeature()
        } withDependencies: {
            $0.stowerRepository.contentStatusUpdates = { _ in updates }
            $0.stowerRepository.deleteItem = { _ in wasFollowedWhenDeleted.setValue(isFollowed.value) }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.loaded(item, nil, nil))
        continuation.yield(ItemContentStatus(processingState: .extracting, isProvisional: true))
        await store.receive(\.contentStatusChanged)
        await store.send(.organize(.deleteButtonTapped))
        await store.receive(.organize(.delegate(.deleted)))
        #expect(wasFollowedWhenDeleted.value == false)
        await store.skipInFlightEffects(strict: false)
    }

    // MARK: - In the app

    private func appStore(_ item: SavedItem, clock: TestClock<Duration>) -> TestStoreOf<AppFeature> {
        var state = AppFeature.State()
        state.reader = ReaderFeature.State(item: item, appearance: state.cachedAppearance)
        state.library.openItemID = item.id
        state.isReaderFocused = true
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.continuousClock = clock
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        return store
    }

    @Test
    func deletingFromTheReaderClosesItAndCanBeUndone() async throws {
        let item = try await savedItem()
        let store = appStore(item, clock: TestClock())

        await store.send(.reader(.presented(.organize(.deleteButtonTapped))))
        await store.receive(.reader(.presented(.organize(.delegate(.deleted))))) {
            $0.reader = nil
            $0.isReaderFocused = false
            $0.library.openItemID = nil
            $0.recentlyDeletedItem = DeletedItemNotice(itemID: item.id, title: "Open")
        }
        #expect(try await repository.fetchLibrary(.recentlyDeleted).map(\.id) == [item.id])

        await store.send(.undoDeletedItemTapped) { $0.recentlyDeletedItem = nil }
        await store.finish()
        #expect(try await repository.fetchLibrary(.all).map(\.id) == [item.id])
    }

    @Test
    func theOfferToUndoADeleteExpires() async throws {
        let item = try await savedItem()
        let clock = TestClock()
        let store = appStore(item, clock: clock)

        await store.send(.reader(.presented(.organize(.deleteButtonTapped))))
        await store.receive(.reader(.presented(.organize(.delegate(.deleted)))))
        await clock.advance(by: .seconds(6))
        await store.receive(.deletedItemNoticeExpired(item.id)) { $0.recentlyDeletedItem = nil }
        #expect(try await repository.fetchLibrary(.all).isEmpty)
    }

    @Test
    func theStarCommandActsOnTheOpenArticle() async throws {
        let item = try await savedItem()
        let store = appStore(item, clock: TestClock())
        await store.send(.reader(.presented(.organize(.task))))
        try await eventually { store.state.reader?.organize.filing != nil }

        await store.send(.toggleSelectedItemStarred)
        try await eventually { store.state.reader?.organize.filing?.isStarred == true }
        #expect(try await repository.fetchLibrary(.starred).map(\.id) == [item.id])
    }
}

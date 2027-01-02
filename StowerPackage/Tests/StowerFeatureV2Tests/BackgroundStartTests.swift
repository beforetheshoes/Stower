import ComposableArchitecture
import DependenciesTestSupport
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// Stubs the startup pipeline so the tests can count and gate its
/// database steps without a real CloudKit engine.
func prepareStartupStubs(_ dependencies: inout DependencyValues) {
    dependencies.cloudSyncClient = CloudSyncClient(
        start: {},
        sendChanges: {},
        scheduleSendChanges: {},
        statusStream: { AsyncStream { $0.finish() } }
    )
    dependencies.stowerRepository.claimNextIngestionJob = { _ in nil }
    dependencies.stowerRepository.fetchFailedIngestionJobs = { [] }
    dependencies.stowerRepository.purgeOldTrash = { [] }
    dependencies.stowerRepository.reconcileOrphanedTagAssignments = { 0 }
    dependencies.stowerRepository.backfillTextSyncTable = { 0 }
    dependencies.stowerRepository.enqueueHydrationJobsForMissingContent = { 0 }
    dependencies.stowerRepository.loadSettings = {
        ImageDownloadSettings(globalAutoDownload: true, askForNewSources: false)
    }
    dependencies.continuousClock = ImmediateClock()
    dependencies.date.now = Date(timeIntervalSince1970: 1000)
    dependencies.uuid = .incrementing
    dependencies.syncDiagnosticsClient = .noop
}

/// iOS ended Stower with `0xDEAD10CC` on an iPad, compacting the library, and
/// on an iPhone, saving an article. A start in the background, which nothing
/// reacted to, leads to that.
@MainActor
@Suite(.dependencies { try $0.bootstrapStowerDatabase(enableSync: false) })
struct BackgroundStartTests {
    @Test
    func aStartInTheBackgroundDoesNothingUntilStowerIsOpened() async {
        // iOS starts Stower in the background when something changes in
        // iCloud. There is no move to the background to react to then, so
        // startup ran in full, and iOS ended the app in the middle of it.
        let work = LockIsolated<[String]>([])
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            prepareStartupStubs(&$0)
            $0.cloudSyncClient.start = { work.withValue { $0.append("sync") } }
            $0.stowerRepository.purgeOldTrash = {
                work.withValue { $0.append("trash") }
                return []
            }
            $0.stowerRepository.claimNextIngestionJob = { _ in
                work.withValue { $0.append("saves") }
                return nil
            }
            $0.storageUsageClient.runMaintenance = { _ in
                work.withValue { $0.append("compacting") }
                return MaintenanceReport()
            }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.sceneDidEnterBackground)
        await store.send(.onAppear)
        await store.finish()
        #expect(work.value.isEmpty)

        await store.send(.sceneDidBecomeActive)
        await store.receive(.startupFinished) {
            $0.startupFinished = true
        }
        await store.finish()
        #expect(Set(work.value) == ["sync", "trash", "saves", "compacting"])
        #expect(work.value.count { $0 == "sync" } == 1)
        #expect(work.value.count { $0 == "compacting" } == 1)
    }

    @Test
    func aLinkFromSafariThatArrivesBeforeTheActivationIsSavedAfterIt() async throws {
        // The library cannot be written to until Stower is active, so the
        // save failed, and the link was lost.
        let saved = LockIsolated<[String]>([])
        let syncStarts = LockIsolated(0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            prepareStartupStubs(&$0)
            $0.cloudSyncClient.start = { syncStarts.withValue { $0 += 1 } }
            $0.stowerRepository.enqueueTaggedURL = { url, tag in
                saved.withValue { $0.append("\(url) \(tag)") }
                return UUID(1)
            }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)
        let link = try #require(URL(string: "https://example.com/post"))

        await store.send(.sceneDidEnterBackground)
        await store.send(.onAppear)
        await store.send(.browserExtensionURLReceived(link, tag: "Later"))
        await store.finish()
        #expect(saved.value.isEmpty)
        #expect(syncStarts.value == 0)

        await store.send(.sceneDidBecomeActive)
        await store.finish()
        #expect(saved.value == ["https://example.com/post Later"])
        #expect(syncStarts.value == 1)

        // Once only, and so is the startup that was put off.
        await store.send(.sceneDidBecomeActive)
        await store.finish()
        #expect(saved.value.count == 1)
        #expect(syncStarts.value == 1)
    }

    @Test
    func aFileOpenedBeforeTheActivationIsImportedAfterIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Paper.pdf")
        try Data("%PDF-1.4".utf8).write(to: file)
        struct Unreadable: Error {}
        let imports = LockIsolated(0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            prepareStartupStubs(&$0)
            $0.pdfIngestionClient.ingest = { _ in
                imports.withValue { $0 += 1 }
                throw Unreadable()
            }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.sceneDidEnterBackground)
        await store.send(.fileOpened(file))
        await store.finish()
        #expect(imports.value == 0)

        await store.send(.sceneDidBecomeActive)
        await store.send(.sceneDidBecomeActive)
        await store.finish()
        #expect(imports.value == 1)
    }

    @Test(arguments: [true, false])
    func onlyStorageWorkThatFinishedCountsAsDone(isFinished: Bool) async throws {
        // The next one is due three days later. One that was cut short has to
        // be tried again at the next launch instead.
        let defaults = try #require(UserDefaults(suiteName: "maintenance-\(UUID().uuidString)"))
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            prepareStartupStubs(&$0)
            $0.defaultAppStorage = defaults
            $0.storageUsageClient.runMaintenance = { _ in MaintenanceReport(isFinished: isFinished) }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.onAppear)
        await store.finish()
        #expect((defaults.object(forKey: "lastStorageMaintenanceDate") != nil) == isFinished)
    }
}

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
/// on an iPhone, saving an article. It had started both in the background.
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

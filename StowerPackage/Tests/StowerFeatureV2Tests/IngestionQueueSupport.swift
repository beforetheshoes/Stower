import Dependencies
import Foundation
import StowerData
@testable import StowerFeature

/// Runs the import queue with `capture` standing in for the web page.
func drainIngestionQueue(
    of repository: StowerRepository,
    pauses: LockIsolated<[Duration]> = LockIsolated([]),
    capture: @escaping @Sendable (URL) async throws -> IngestionResult
) async throws {
    try await withDependencies {
        $0.stowerRepository = repository
        $0.articleSaveClient = .live
        $0.urlIngestionClient = URLIngestionClient(ingest: capture)
        $0.continuousClock = AnyClock(PauseRecordingClock(pauses: pauses))
    } operation: {
        @Dependency(\.urlIngestionClient)
        var ingestionClient
        @Dependency(\.pdfIngestionClient)
        var pdfIngestionClient
        @Dependency(\.textIngestionClient)
        var textIngestionClient
        try await processIngestionJobs(
            repository: repository,
            ingestionClient: ingestionClient,
            pdfIngestionClient: pdfIngestionClient,
            textIngestionClient: textIngestionClient,
            ingestionCoordinator: IngestionCoordinator { try await $0() }
        ) { Date(timeIntervalSince1970: 1_700_001_000) }
    }
}

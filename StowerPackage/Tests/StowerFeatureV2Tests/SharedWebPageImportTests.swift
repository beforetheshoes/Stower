import Dependencies
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// An HTML file from the share sheet is imported the way a zipped website is.
@Suite
struct SharedWebPageImportTests {
    @Test
    func aSharedHTMLFileBecomesAWebPageInTheLibrary() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-page-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let page = staged.appendingPathComponent("Report.html")
        try Data("<title>Quarterly Report</title><p>Hello</p>".utf8).write(to: page)

        try await withDependencies {
            $0.stowerRepository = repository
            $0.date.now = Date(timeIntervalSince1970: 1_700_000_000)
            $0.uuid = UUIDGenerator { UUID() }
        } operation: {
            try await repository.enqueueIngestionJob(.website, page.path)
            try await processIngestionJobs(
                repository: repository,
                ingestionClient: URLIngestionClient { _ in throw CancellationError() },
                pdfIngestionClient: .failing,
                textIngestionClient: .live,
                ingestionCoordinator: IngestionCoordinator { try await $0() }
            ) { Date(timeIntervalSince1970: 1_700_001_000) }
        }

        let item = try #require(try await repository.fetchLibrary(.all).first)
        let archive = AssetArchiver.archiveDirectory(for: item.id)
        defer { try? FileManager.default.removeItem(at: archive) }
        #expect(item.title == "Quarterly Report")
        #expect(item.renderFormat == .webView)
        let index = try String(contentsOf: archive.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(index.contains("<p>Hello</p>"))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }
}

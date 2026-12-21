import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
@testable import StowerData
import Testing

/// Refreshing an article replaces what the library shows for it, not only
/// its content.
@Suite(.dependencies { $0.controlRepositoryWrites() })
struct RefreshMetadataTests {
    private let refreshedAt = Date(timeIntervalSince1970: 4_000_000_000)
    private let source = "https://example.com/post"

    private func result(
        title: String,
        body: String,
        author: String? = nil,
        publishedAt: Date? = nil,
        siteName: String? = "Example",
        readingTimeMinutes: Int = 1
    ) -> IngestionResult {
        IngestionResult(
            title: title,
            sourceURL: source,
            canonicalURL: source,
            excerpt: body,
            author: author,
            publishedAt: publishedAt,
            siteName: siteName,
            heroImageURL: nil,
            readingTimeMinutes: readingTimeMinutes,
            hasRichMedia: false,
            renderFormat: .structuredV1,
            processingState: .ready,
            processingError: nil,
            document: ReaderDocument(title: title, blocks: [.paragraph([.text(body)])]),
            plainText: body,
            media: [],
            embeds: []
        )
    }

    @Test
    func refreshingReplacesTheTitleAndOtherMetadata() async throws {
        let database = try StowerDatabase.makeDatabase()
        let repository = StowerRepository.live(database: database, cloudSyncClient: .noop)
        _ = try await repository.createItemFromIngestion(result(title: "First Title", body: "The first text."))
        let saved = try #require(try await repository.fetchLibrary(.all).first)
        let published = Date(timeIntervalSince1970: 10_000)

        let refreshed = try #require(
            try await withDependencies {
                $0.date.now = refreshedAt
            } operation: {
                try await repository.updateItemFromIngestion(
                    saved.id,
                    result(
                        title: "Corrected Title",
                        body: "The corrected text.",
                        author: "A. Writer",
                        publishedAt: published,
                        siteName: "Example Daily",
                        readingTimeMinutes: 4
                    )
                )
            }
        )

        #expect(refreshed.id == saved.id)
        #expect(refreshed.title == "Corrected Title")
        #expect(refreshed.excerpt == "The corrected text.")
        #expect(refreshed.author == "A. Writer")
        #expect(refreshed.publishedAt == published)
        #expect(refreshed.siteName == "Example Daily")
        #expect(refreshed.readingTimeMinutes == 4)
        #expect(refreshed.createdAt == saved.createdAt)
        #expect(refreshed.updatedAt == refreshedAt)

        let listed = try await repository.fetchLibrary(.all)
        expectNoDifference(listed.map(\.title), ["Corrected Title"])
        let document = try #require(try await repository.loadReaderDocument(saved.id))
        expectNoDifference(document.blocks, [.paragraph([.text("The corrected text.")])])
    }
}

import CloudKit
import Dependencies
import Foundation
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// iCloud turned down every saved-page record while its production schema
/// lacked their types. SQLiteData keeps the record it tried to send as the
/// last one the server had, so nothing sent those rows again.
@Suite(.dependencies {
    $0.date = .constant(Date(timeIntervalSince1970: 1_700_000_000))
    $0.uuid = .incrementing
})
struct CloudSyncResendTests {
    private struct Fixture {
        var database: any DatabaseWriter
        var repository: StowerRepository
        var syncEngine: SyncEngine
    }

    private func makeFixture() throws -> Fixture {
        let database = try StowerDatabase.makeDatabase()
        let sync = StowerDatabase.makeCloudSyncClient(database: database, syncEngineDelegate: nil)
        return Fixture(
            database: database,
            repository: .live(database: database, cloudSyncClient: .noop),
            syncEngine: try #require(sync.syncEngine)
        )
    }

    private func saveCapture(_ itemID: UUID, in fixture: Fixture, chunked: Bool = false) async throws {
        let data = Data("a saved page".utf8)
        let chunk = WebCaptureChunk(sequence: 0, data: data, sha256: ArticleCapturePackage.sha256(data))
        try await fixture.repository.saveArticleCapture(
            WebCaptureManifest(
                itemID: itemID,
                captureID: UUID(),
                sha256: ArticleCapturePackage.sha256(data),
                byteCount: data.count,
                chunkCount: chunked ? 1 : 0,
                capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
            ),
            chunked ? [chunk] : []
        )
    }

    /// Leaves every record the way a send does: with the record it sent, and
    /// with the tag iCloud gives one it saves, if it saved it.
    private func finishSending(savedByICloud: Bool, in database: any DatabaseWriter) async throws {
        try await database.write { db in
            for row in try SyncMetadata.all.fetchAll(db) {
                let zone = CKRecordZone.ID(zoneName: row.zoneName, ownerName: row.ownerName)
                let sent = CKRecord(
                    recordType: row.recordType,
                    recordID: CKRecord.ID(recordName: row.recordName, zoneID: zone)
                )
                if savedByICloud {
                    // Only CloudKit sets the tag, so there is no public way to.
                    sent.perform(NSSelectorFromString("setEtag:"), with: "tag")
                    try #require(sent.recordChangeTag == "tag")
                }
                try #sql(
                    """
                    UPDATE "sqlitedata_icloud_metadata"
                    SET "lastKnownServerRecord" = \(CKRecord.SystemFieldsRepresentation(queryOutput: sent)),
                        "_lastKnownServerRecordAllFields" = \(CKRecord._AllFieldsRepresentation(queryOutput: sent))
                    WHERE "recordName" = \(bind: row.recordName)
                    """
                )
                .execute(db)
            }
        }
    }

    @Test
    func aCaptureICloudTurnedDownIsSentAgain() async throws {
        let fixture = try makeFixture()
        try await saveCapture(UUID(1), in: fixture)
        try await finishSending(savedByICloud: false, in: fixture.database)

        let resent = try await StowerDatabase.resendRecordsMissingFromICloud(in: fixture.database)

        #expect(resent == ["savedArticleCaptureSyncTables": [UUID(1)]])
    }

    @Test
    func aCaptureICloudHasIsLeftAlone() async throws {
        let fixture = try makeFixture()
        try await saveCapture(UUID(1), in: fixture)
        try await finishSending(savedByICloud: true, in: fixture.database)

        #expect(try await StowerDatabase.resendRecordsMissingFromICloud(in: fixture.database).isEmpty)
    }

    /// Some libraries have captures the sync engine has no note of at all.
    @Test
    func aCaptureTheSyncEngineNeverNotedIsSent() async throws {
        let fixture = try makeFixture()
        try await saveCapture(UUID(1), in: fixture)
        try await fixture.database.write { db in
            try #sql(#"DELETE FROM "sqlitedata_icloud_metadata""#).execute(db)
        }

        let resent = try await StowerDatabase.resendRecordsMissingFromICloud(in: fixture.database)

        #expect(resent == ["savedArticleCaptureSyncTables": [UUID(1)]])
        #expect(try await fixture.database.read { try SyncMetadata.fetchCount($0) } == 1)
    }

    /// Its bytes are about to move to the asset store, which sends the
    /// capture itself. Sending the chunks first would upload them twice.
    @Test
    func aCaptureStillHeldInChunksWaitsForItsMove() async throws {
        let fixture = try makeFixture()
        try await saveCapture(UUID(1), in: fixture, chunked: true)
        try await finishSending(savedByICloud: false, in: fixture.database)

        #expect(try await StowerDatabase.resendRecordsMissingFromICloud(in: fixture.database).isEmpty)
    }

    /// The whole way round: the row reaches the (stand-in) server.
    @Test
    func aResentCaptureReachesICloud() async throws {
        let fixture = try makeFixture()
        // The first start sends every row there is, so it is over with first.
        try await fixture.syncEngine.start()
        fixture.syncEngine.stop()
        try await saveCapture(UUID(1), in: fixture)
        try await finishSending(savedByICloud: false, in: fixture.database)
        // One for the save, one for the note above.
        try await forgetQueuedChanges(2, in: fixture.database)

        try await fixture.syncEngine.start()
        try await fixture.syncEngine.sendChanges()
        #expect(try await sentHash(in: fixture.database) == nil)

        try await StowerDatabase.resendRecordsMissingFromICloud(in: fixture.database)
        try await fixture.syncEngine.sendChanges()
        #expect(try await sentHash(in: fixture.database) == ArticleCapturePackage.sha256(Data("a saved page".utf8)))
    }

    /// Empties the queue of what to send once `count` changes are in it, as
    /// they are when they have been tried. The engine adds them in the
    /// background while it is not running.
    private func forgetQueuedChanges(_ count: Int, in database: any DatabaseWriter) async throws {
        let table: QueryFragment = #""sqlitedata_icloud_pendingRecordZoneChanges""#
        let deadline = ContinuousClock.now + .seconds(20)
        var queued = 0
        while queued < count, ContinuousClock.now < deadline {
            queued = try await database.read { try #sql("SELECT count(*) FROM \(table)", as: Int.self).fetchOne($0) } ?? 0
            await Task.yield()
        }
        try #require(queued == count)
        try await database.write { try #sql("DELETE FROM \(table)").execute($0) }
    }

    /// The hash in the last record that was sent.
    private func sentHash(in database: any DatabaseWriter) async throws -> String? {
        try await database.read { db in
            let record = try SyncMetadata.all.fetchAll(db).first?._lastKnownServerRecordAllFields
            return record?.encryptedValues["sha256"] as? String
        }
    }
}

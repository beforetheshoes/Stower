import CloudKit
import ConcurrencyExtras
import Dependencies
import Foundation
import GRDB
import SQLiteData
@testable import StowerData
@testable import StowerFeature
import Testing

/// Six articles saved on the Mac reached iCloud and never the iPhone. They had
/// arrived while its database was locked, and the sync engine counts a change
/// as delivered whether or not it could be stored.
@Suite(.dependencies {
    $0.date = .constant(Date(timeIntervalSince1970: 1_700_000_000))
    $0.uuid = .incrementing
})
struct CloudCatchUpTests {
    /// Stands in for iCloud, as another device left it.
    private final class Cloud: Sendable {
        let records = LockIsolated<[CKRecord.ID: CKRecord]>([:])
        let fetches = LockIsolated<[[CKRecord.ID]]>([])
        /// Where each run asked to carry on from.
        let positions = LockIsolated<[CKServerChangeToken?]>([])
        /// Handed out as the place to carry on from.
        let position = LockIsolated<CKServerChangeToken?>(nil)
        let whileFetching = LockIsolated<(@Sendable () async -> Void)?>(nil)

        var source: CloudRecordSource {
            CloudRecordSource(
                changes: { since in
                    self.positions.withValue { $0.append(since) }
                    return .init(
                        tags: self.records.value.compactMapValues(\.recordChangeTag),
                        position: self.position.value
                    )
                },
                records: { ids in
                    self.fetches.withValue { $0.append(ids) }
                    await self.whileFetching.value?()
                    return self.records.withValue { records in ids.compactMap { records[$0] } }
                }
            )
        }

        func save(_ itemID: UUID, title: String, isStarred: Bool = false, tag: String = "1") throws {
            let record = CKRecord(
                recordType: SavedItemSyncTable.tableName,
                recordID: CKRecord.ID(
                    recordName: "\(itemID.uuidString.lowercased()):\(SavedItemSyncTable.tableName)",
                    zoneID: CKRecordZone.ID(zoneName: "co.pointfree.SQLiteData.defaultZone")
                )
            )
            let editTime: Int64 = 1_700_000_000_000_000_000
            let savedAt = Date(timeIntervalSince1970: 1_700_000_000) as CKRecordValue
            let fields: [(String, CKRecordValue)] = [
                ("id", itemID.uuidString.lowercased() as CKRecordValue),
                ("title", title as CKRecordValue),
                ("sourceURL", "https://example.com/\(title)" as CKRecordValue),
                ("isStarred", (isStarred ? 1 : 0) as CKRecordValue),
                ("createdAt", savedAt),
                ("updatedAt", savedAt),
            ]
            for (name, value) in fields {
                record.encryptedValues[name] = value
                record.encryptedValues["sqlitedata_icloud_userModificationTime_\(name)"] = editTime
            }
            record.encryptedValues["sqlitedata_icloud_userModificationTime"] = editTime
            try save(record, tag: tag)
        }

        func save(_ record: CKRecord, tag: String = "1") throws {
            // Only CloudKit sets the tag, so there is no public way to.
            record.perform(NSSelectorFromString("setEtag:"), with: tag)
            try #require(record.recordChangeTag == tag)
            records.withValue { $0[record.recordID] = record }
        }
    }

    private let cloud = Cloud()

    /// The engine is not started, but the database calls into it, so it has
    /// to be kept for as long as the test runs.
    private func makeCatchUp() throws -> (any DatabaseWriter, CloudCatchUp, SyncEngine) {
        let database = try StowerDatabase.makeDatabase()
        let sync = StowerDatabase.makeCloudSyncClient(database: database, syncEngineDelegate: nil)
        return (database, CloudCatchUp(database: database, source: cloud.source), try #require(sync.syncEngine))
    }

    private func items(in database: any DatabaseWriter) async throws -> [SavedItemSyncTable] {
        try await database.read { db in try SavedItemSyncTable.order(by: \.title).fetchAll(db) }
    }

    /// Makes every write fail, as it does on iPhone in the background.
    /// Suspending is a notification every open database hears, which would
    /// break the tests running beside this one. A read-only one refuses too.
    private func setLocked(_ isLocked: Bool, _ database: any DatabaseWriter) async throws {
        try await database.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA query_only = \(isLocked ? 1 : 0)")
        }
    }

    /// The only record SQLiteData has sent, with every field as it sent it.
    private func sentRecord(in database: any DatabaseWriter) async throws -> CKRecord? {
        try await database.read { db in
            try SyncMetadata.all.fetchAll(db).first?._lastKnownServerRecordAllFields
        }
    }

    /// The whole way round, with SQLiteData's own stand-in for iCloud.
    @Test(arguments: [false, true])
    func anArticleInICloudArrives(whileDatabaseIsLocked isLocked: Bool) async throws {
        let database = try StowerDatabase.makeDatabase()
        let sync = StowerDatabase.makeCloudSyncClient(
            database: database,
            syncEngineDelegate: nil,
            recordSource: cloud.source
        )
        let engine = try #require(sync.syncEngine)
        try await engine.start()
        try await database.write { db in
            try SavedItemSyncTable
                .insert { SavedItemSyncTable.Draft(id: UUID(1), title: "missed") }
                .execute(db)
        }
        try await engine.sendChanges()
        try cloud.save(try #require(try await sentRecord(in: database)))

        // From here this is a device that has never heard of the article.
        engine.stop()
        try await database.write { db in try SavedItemSyncTable.find(UUID(1)).delete().execute(db) }
        try await forgetQueuedChanges(1, in: database)
        try await database.write { db in try #sql(#"DELETE FROM "sqlitedata_icloud_metadata""#).execute(db) }
        try await engine.start()
        #expect(try await items(in: database).isEmpty)

        if isLocked {
            try await setLocked(true, database)
            await withKnownIssue {
                try await engine.fetchChanges()
            }
            try await setLocked(false, database)
        }
        try await sync.client.sendChanges()

        #expect(try await items(in: database).map(\.title) == ["missed"])
    }

    /// A change to an article this device already has, missed the same way.
    /// Files are sent again with every save, so the old one here must not
    /// take the place of the new one in iCloud.
    @Test
    func aMissedChangeIsMergedWithoutSendingTheOldFile() async throws {
        let database = try StowerDatabase.makeDatabase()
        let sync = StowerDatabase.makeCloudSyncClient(
            database: database,
            syncEngineDelegate: nil,
            recordSource: cloud.source
        )
        let engine = try #require(sync.syncEngine)
        try await engine.start()
        try await database.write { db in
            try SavedWebsiteArchiveSyncTable
                .insert { SavedWebsiteArchiveSyncTable.Draft(id: UUID(1), zipData: Data("old".utf8)) }
                .execute(db)
        }
        try await engine.sendChanges()
        let old = try #require(try await sentRecord(in: database))
        // CloudKit dates every record it saves. The stand-in does not.
        old.perform(NSSelectorFromString("setModificationDate:"), with: Date(timeIntervalSince1970: 1_700_000_000))
        try #require(old.modificationDate != nil)

        try await database.write { db in
            try SavedWebsiteArchiveSyncTable.find(UUID(1)).update { $0.zipData = Data("new".utf8) }.execute(db)
        }
        try await engine.sendChanges()
        let new = try #require(try await sentRecord(in: database))
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString)-CloudCatchUpTests")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("new".utf8).write(to: file)
        new["zipData"] = CKAsset(fileURL: file)
        try cloud.save(new, tag: "2")

        // From here this is a device that still has the first version.
        engine.stop()
        try await database.write { db in
            try SavedWebsiteArchiveSyncTable.find(UUID(1)).update { $0.zipData = Data("old".utf8) }.execute(db)
            try #sql(
                """
                UPDATE "sqlitedata_icloud_metadata"
                SET "lastKnownServerRecord" = \(CKRecord.SystemFieldsRepresentation(queryOutput: old)),
                    "_lastKnownServerRecordAllFields" = \(CKRecord._AllFieldsRepresentation(queryOutput: old))
                """
            )
            .execute(db)
        }
        try await forgetQueuedChanges(2, in: database)
        try await engine.start()
        try await setLocked(true, database)
        await withKnownIssue {
            try await engine.fetchChanges()
        }
        try await setLocked(false, database)

        // The first sync is turned down and merges, the second sends the result.
        try await sync.client.sendChanges()
        try await sync.client.sendChanges()

        let data = try await database.read { db in try SavedWebsiteArchiveSyncTable.select(\.zipData).fetchAll(db) }
        #expect(data == [Data("new".utf8)])
    }

    @Test
    func anArticleTheSyncEngineNeverDeliversIsAdded() async throws {
        let database = try StowerDatabase.makeDatabase()
        let sync = StowerDatabase.makeCloudSyncClient(
            database: database,
            syncEngineDelegate: nil,
            recordSource: cloud.source
        )
        let engine = try #require(sync.syncEngine)
        try await engine.start()
        try cloud.save(UUID(1), title: "missed", isStarred: true)

        // All Stower did before. The engine has nothing to hand over, which is
        // how it is once it has counted the article as delivered.
        try await engine.syncChanges()
        #expect(try await items(in: database).isEmpty)

        try await sync.client.sendChanges()

        let item = try #require(try await items(in: database).first)
        #expect(item.id == UUID(1))
        #expect(item.title == "missed")
        #expect(item.sourceURL == "https://example.com/missed")
        #expect(item.isStarred)
        #expect(item.createdAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test
    func anArticleThatIsUpToDateIsNotFetchedAgain() async throws {
        let (_, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        try cloud.save(UUID(1), title: "here")

        #expect(try await catchUp.run() == 1)
        #expect(try await catchUp.run() == 0)
        #expect(cloud.fetches.value.count == 1)
    }

    /// What the iPhone does: the write fails while Stower is in the
    /// background, and the same change has to be found again afterwards.
    @Test
    func anArticleThatCouldNotBeStoredIsAddedNextTime() async throws {
        let (database, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        try cloud.save(UUID(1), title: "missed")

        try await setLocked(true, database)
        await #expect(throws: DatabaseError.self) { try await catchUp.run() }
        try await setLocked(false, database)
        #expect(try await items(in: database).isEmpty)

        #expect(try await catchUp.run() == 1)
        #expect(try await items(in: database).map(\.title) == ["missed"])
    }

    /// The change is asked for through the sync engine, which knows how to
    /// merge it with an edit made here, and only once.
    @Test
    func aMissedChangeIsAskedForOnce() async throws {
        let (database, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        try cloud.save(UUID(1), title: "article")
        #expect(try await catchUp.run() == 1)

        try cloud.save(UUID(1), title: "article", isStarred: true, tag: "2")
        #expect(try await catchUp.run() == 1)
        #expect(try await catchUp.run() == 0)
        // The row itself waits for the merge.
        #expect(try await items(in: database).map(\.isStarred) == [false])
    }

    @Test
    func aNewVersionWithNothingNewIsLeftAlone() async throws {
        let (_, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        try cloud.save(UUID(1), title: "article")
        #expect(try await catchUp.run() == 1)

        try cloud.save(UUID(1), title: "article", tag: "2")
        #expect(try await catchUp.run() == 0)
    }

    @Test
    func anArticleDeletedHereDoesNotComeBack() async throws {
        let (database, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        try cloud.save(UUID(1), title: "article")
        #expect(try await catchUp.run() == 1)

        // iCloud still has it: the deletion has not been sent.
        try await database.write { db in try SavedItemSyncTable.find(UUID(1)).delete().execute(db) }
        try cloud.save(UUID(1), title: "article", tag: "2")

        #expect(try await catchUp.run() == 0)
        #expect(try await items(in: database).isEmpty)
    }

    // MARK: - Another iCloud account

    /// Only CloudKit hands these out, so there is no public way to make one.
    private func makePosition() throws -> CKServerChangeToken {
        let type: AnyObject = CKServerChangeToken.self
        let empty = try #require(type.perform(NSSelectorFromString("alloc")))
        let token = try #require(
            empty.takeUnretainedValue().perform(NSSelectorFromString("initWithData:"), with: Data("position".utf8))
        )
        return try #require(token.takeUnretainedValue() as? CKServerChangeToken)
    }

    @Test(arguments: [
        CKSyncEngine.Event.AccountChange.ChangeType.signOut(previousUser: CKRecord.ID(recordName: "old")),
        .switchAccounts(previousUser: CKRecord.ID(recordName: "old"), currentUser: CKRecord.ID(recordName: "new")),
    ])
    func anotherAccountIsComparedFromTheStart(
        _ change: CKSyncEngine.Event.AccountChange.ChangeType
    ) async throws {
        let position = try makePosition()
        cloud.position.setValue(position)
        let sync = StowerDatabase.makeCloudSyncClient(
            database: try StowerDatabase.makeDatabase(),
            syncEngineDelegate: nil,
            recordSource: cloud.source
        )
        let engine = try #require(sync.syncEngine)
        try await sync.client.sendChanges()
        try await sync.client.sendChanges()
        #expect(cloud.positions.value == [nil, position])

        // The engine tells its delegate, which it does not let anyone else see.
        let delegate = try #require(Mirror(reflecting: engine).descendant("delegate") as? any SyncEngineDelegate)
        await delegate.syncEngine(engine, accountChanged: change)
        try await sync.client.sendChanges()

        #expect(cloud.positions.value == [nil, position, nil])
    }

    @Test
    func aChangeIsAskedForAgainWithAnotherAccount() async throws {
        let (_, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        try cloud.save(UUID(1), title: "article")
        #expect(try await catchUp.run() == 1)
        try cloud.save(UUID(1), title: "article", isStarred: true, tag: "2")
        #expect(try await catchUp.run() == 1)
        #expect(try await catchUp.run() == 0)

        await catchUp.startOver()

        #expect(try await catchUp.run() == 1)
    }

    /// The run was about the old account, so nothing of it may be kept.
    @Test
    func aRunTheAccountChangesDuringIsDropped() async throws {
        let (database, catchUp, engine) = try makeCatchUp()
        defer { withExtendedLifetime(engine) {} }
        let position = try makePosition()
        cloud.position.setValue(position)
        try cloud.save(UUID(1), title: "article")
        cloud.whileFetching.setValue { await catchUp.startOver() }

        await #expect(throws: CancellationError.self) { try await catchUp.run() }
        #expect(try await items(in: database).isEmpty)

        cloud.whileFetching.setValue(nil)
        #expect(try await catchUp.run() == 1)
        #expect(cloud.positions.value == [nil, nil])
    }

    // MARK: - Status

    private func statuses(ofASyncFailingWith error: any Error) async -> [CloudSyncStatus] {
        let emitted = LockIsolated<[CloudSyncStatus]>([])
        let coordinator = CloudSyncCoordinator {
            throw error
        } emit: { status in
            emitted.withValue { $0.append(status) }
        }
        _ = try? await coordinator.syncNow()
        return emitted.value
    }

    @Test
    func goingToTheBackgroundMidSyncIsNotAnIssue() async {
        let emitted = await statuses(ofASyncFailingWith: DatabaseError(resultCode: .SQLITE_ABORT))
        #expect(emitted.map(\.state) == [.available])
        #expect(emitted.allSatisfy { $0.lastSyncSuccess == nil })
    }

    @Test
    func withoutAnICloudAccountSyncIsOff() async {
        let error = CKError(.notAuthenticated)
        let emitted = await statuses(ofASyncFailingWith: error)
        #expect(emitted.last?.state == .unavailable(error.localizedDescription))
        #expect(emitted.last?.lastSyncSuccess == nil)
    }
}

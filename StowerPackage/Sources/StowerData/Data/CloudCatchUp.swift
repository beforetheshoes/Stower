import CloudKit
import Foundation
import GRDB
import OSLog
import SQLiteData

private let kCatchUpLogger = Logger.stower("CloudCatchUp")

/// What iCloud holds, asked for directly instead of through `CKSyncEngine`.
struct CloudRecordSource: Sendable {
    struct Changes: Sendable {
        /// The change tag of every record that is new or changed.
        var tags: [CKRecord.ID: String]
        /// Where to carry on from next time.
        var position: CKServerChangeToken?
    }

    var changes: @Sendable (_ since: CKServerChangeToken?) async throws -> Changes
    /// Leaves out records that have been deleted since they were listed.
    var records: @Sendable (_ ids: [CKRecord.ID]) async throws -> [CKRecord]

    static func live(containerIdentifier: String) -> Self {
        // The zone SQLiteData keeps every synced table in.
        let zoneID = CKRecordZone.ID(
            zoneName: "co.pointfree.SQLiteData.defaultZone",
            ownerName: CKCurrentUserDefaultName
        )
        return Self(
            changes: { since in
                let database = CKContainer(identifier: containerIdentifier).privateCloudDatabase
                var changes = Changes(tags: [:], position: since)
                var isMoreComing = true
                while isMoreComing {
                    do {
                        // No fields: the tags alone say what is missing here.
                        let page = try await database.recordZoneChanges(
                            inZoneWith: zoneID,
                            since: changes.position,
                            desiredKeys: []
                        )
                        for (id, result) in page.modificationResultsByID {
                            changes.tags[id] = try result.get().record.recordChangeTag
                        }
                        for deletion in page.deletions {
                            changes.tags[deletion.recordID] = nil
                        }
                        changes.position = page.changeToken
                        isMoreComing = page.moreComing
                    } catch let error as CKError where error.code == .changeTokenExpired && changes.position != nil {
                        changes = Changes(tags: [:], position: nil)
                    } catch let error as CKError where error.code == .zoneNotFound {
                        // Nothing has ever been synced to this account.
                        return Changes(tags: [:], position: nil)
                    }
                }
                return changes
            },
            records: { ids in
                let database = CKContainer(identifier: containerIdentifier).privateCloudDatabase
                return try await database.records(for: ids).values.compactMap { result in
                    do {
                        return try result.get()
                    } catch let error as CKError where error.code == .unknownItem {
                        return nil
                    }
                }
            }
        )
    }
}

/// Finds what iCloud has and this device does not, and brings it in.
///
/// `CKSyncEngine` misses changes in two ways, and never offers them again:
///
/// - It counts a change as delivered once SQLiteData has been handed it. On
///   iPhone the database is locked while Stower is in the background, so the
///   write fails, and the next position it saves is past that change.
/// - `fetchChanges()` only asks iCloud about zones a notification has said
///   changed, and notifications are not guaranteed to arrive.
///
/// So this asks iCloud itself. The position is kept in memory only: the first
/// run after every launch compares the whole library, which also repairs one
/// that is already missing articles.
actor CloudCatchUp {
    /// The synced tables, with the tables others point at first.
    private static let tables = [
        SavedItemSyncTable.tableName,
        TagSyncTable.tableName,
        ItemTagSyncTable.tableName,
        SavedPDFContentSyncTable.tableName,
        SavedTextContentSyncTable.tableName,
        SavedWebsiteArchiveSyncTable.tableName,
        SavedArticleCaptureSyncTable.tableName,
        SavedArticleCaptureChunkSyncTable.tableName,
        SavedAssetManifestSyncTable.tableName,
    ]
    private static let batchSize = 50
    /// Where SQLiteData keeps the time of the last edit. Each field has its
    /// own too, under this name, an underscore and the field's name.
    private static let editTimeField = "sqlitedata_icloud_userModificationTime"

    private let database: any DatabaseWriter
    private let source: CloudRecordSource
    private var position: CKServerChangeToken?
    /// The edit time of each version already asked for. Asking saves the
    /// record again, so asking twice could keep two devices at it for good.
    private var asked = [CKRecord.ID: Int64]()
    private var accountChanges = 0

    init(database: any DatabaseWriter, source: CloudRecordSource) {
        self.database = database
        self.source = source
    }

    /// Call this when the iCloud account changes: the next run compares
    /// everything, and one that is under way is dropped.
    func startOver() {
        position = nil
        asked = [:]
        accountChanges += 1
    }

    /// Returns how many records were added or are being merged. Anything above
    /// zero leaves changes in the sync engine's queue that need sending.
    func run() async throws -> Int {
        let account = accountChanges
        let changes = try await source.changes(position)
        let behind = try await recordsBehind(changes.tags)
        try checkAccount(is: account)
        var count = 0
        for start in stride(from: 0, to: behind.count, by: Self.batchSize) {
            let batch = Array(behind[start..<min(start + Self.batchSize, behind.count)])
            let records = try await source.records(batch)
            try checkAccount(is: account)
            let outcomes = try await bringIn(records)
            try checkAccount(is: account)
            for (record, outcome) in outcomes where outcome != .upToDate {
                count += 1
                if outcome == .asked {
                    asked[record.recordID] = Self.editTime(of: record)
                }
            }
        }
        // Only now: a run that is cut short starts over from the same place.
        position = changes.position
        if count > 0 {
            kCatchUpLogger.info("CloudKit: caught up on \(count) records the sync engine missed")
        }
        return count
    }

    private func checkAccount(is account: Int) throws {
        guard account == accountChanges else { throw CancellationError() }
    }

    /// The records whose version here is not the one iCloud has.
    private func recordsBehind(_ tags: [CKRecord.ID: String]) async throws -> [CKRecord.ID] {
        guard !tags.isEmpty else { return [] }
        let known = try await database.read { db in try Self.knownTags(db) }
        return tags
            .filter { id, tag in
                switch known[id.recordName] {
                case .none:
                    true
                case .deleted:
                    false
                case .tag(let knownTag):
                    knownTag != tag
                }
            }
            .keys
            .filter { Self.order(of: $0) != nil }
            .sorted { (Self.order(of: $0) ?? 0, $0.recordName) < (Self.order(of: $1) ?? 0, $1.recordName) }
    }

    private enum Known {
        case tag(String?)
        /// Deleted here, and iCloud has yet to hear about it.
        case deleted
    }

    private static func knownTags(_ db: Database) throws -> [String: Known] {
        var known = [String: Known]()
        for (name, record, isDeleted) in try SyncMetadata
            .select({ ($0.recordName, $0.lastKnownServerRecord, $0._isDeleted) })
            .fetchAll(db) {
            known[name] = isDeleted ? .deleted : .tag(record?.recordChangeTag)
        }
        return known
    }

    private enum Outcome {
        case upToDate
        case added
        /// The sync engine was made to ask for the current version.
        case asked
    }

    private func bringIn(_ records: [CKRecord]) async throws -> [(CKRecord, Outcome)] {
        let asked = self.asked
        return try await database.write { db in
            try records.map { record in
                let wasAsked = asked[record.recordID].map { $0 == Self.editTime(of: record) } ?? false
                return (record, try Self.bringIn(record, wasAsked: wasAsked, db: db))
            }
        }
    }

    private static func bringIn(_ record: CKRecord, wasAsked: Bool, db: Database) throws -> Outcome {
        guard let (table, key) = tableAndKey(of: record.recordID) else { return .upToDate }
        let values = try columnValues(of: record, table: table, db: db)
        let isNoted = try #sql(
            """
            SELECT EXISTS (SELECT 1 FROM "sqlitedata_icloud_metadata" WHERE "recordName" = \(bind: record.recordID.recordName))
            """,
            as: Bool.self
        )
        .fetchOne(db) ?? false

        guard isNoted else {
            do {
                try insert(values, key: key, into: table, db: db)
            } catch let error as DatabaseError where error.resultCode == .SQLITE_CONSTRAINT {
                // One record this version cannot hold must not stop the rest.
                kCatchUpLogger.error("CloudKit: could not add a record to \(table, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return .upToDate
            }
            try note(record, db: db)
            return .added
        }

        guard !values.isEmpty, !wasAsked else { return .upToDate }
        let matches = values.map { "\(quote: $0.column) IS \($0.value)" as QueryFragment }
        let isBehind = try #sql(
            """
            SELECT EXISTS (
              SELECT 1 FROM \(quote: table)
              WHERE "id" = \(bind: key) AND NOT (\(matches.joined(separator: " AND ")))
            )
            """,
            as: Bool.self
        )
        .fetchOne(db) ?? false
        guard isBehind else { return .upToDate }

        // Changes nothing in the row, but queues it. iCloud turns down a save
        // that is based on an old version and answers with the current one,
        // which SQLiteData then merges field by field, newest first. Writing
        // the record over the row would lose an edit made here meanwhile.
        try #sql("UPDATE \(quote: table) SET \"id\" = \"id\" WHERE \"id\" = \(bind: key)").execute(db)
        return .asked
    }

    private static func insert(
        _ values: [(column: String, value: QueryFragment)],
        key: String,
        into table: String,
        db: Database
    ) throws {
        let others = values.filter { $0.column != "id" }
        let columns = [#""id""# as QueryFragment] + others.map { "\(quote: $0.column)" as QueryFragment }
        let bindings = ["\(bind: key)" as QueryFragment] + others.map(\.value)
        try #sql(
            """
            INSERT INTO \(quote: table) (\(columns.joined(separator: ", ")))
            VALUES (\(bindings.joined(separator: ", ")))
            ON CONFLICT ("id") DO NOTHING
            """
        )
        .execute(db)
    }

    /// Tells the sync engine which version this row is, so that its fields
    /// keep the times they were edited at instead of counting as new edits.
    private static func note(_ record: CKRecord, db: Database) throws {
        try #sql(
            """
            UPDATE "sqlitedata_icloud_metadata"
            SET "lastKnownServerRecord" = \(CKRecord.SystemFieldsRepresentation(queryOutput: record)),
                "_lastKnownServerRecordAllFields" = \(CKRecord._AllFieldsRepresentation(queryOutput: record))
            WHERE "recordName" = \(bind: record.recordID.recordName)
            """
        )
        .execute(db)
    }

    /// The record's fields that are columns here, stored the way SQLiteData
    /// stores them. A newer version of Stower may send fields this one lacks.
    private static func columnValues(
        of record: CKRecord,
        table: String,
        db: Database
    ) throws -> [(column: String, value: QueryFragment)] {
        let columns = try #sql("SELECT \"name\" FROM pragma_table_info(\(bind: table))", as: String.self).fetchAll(db)
        return try columns.compactMap { column in
            if let asset = record[column] as? CKAsset {
                guard let url = asset.fileURL else { throw CloudAssetError.corruptAsset }
                return (column, "\(bind: try Data(contentsOf: url))")
            }
            let value: (any CKRecordValue)? = record.encryptedValues[column]
            switch value {
            case let value as Int64:
                return (column, "\(bind: value)")
            case let value as Double:
                return (column, "\(bind: value)")
            case let value as String:
                return (column, "\(bind: value)")
            case let value as Date:
                return (column, "\(bind: value)")
            default:
                // A field with an edit time and no value was cleared.
                let wasEdited = record.encryptedValues["\(editTimeField)_\(column)"] != nil
                return wasEdited ? (column, "NULL") : nil
            }
        }
    }

    private static func editTime(of record: CKRecord) -> Int64? {
        record.encryptedValues[editTimeField] as? Int64
    }

    private static func order(of id: CKRecord.ID) -> Int? {
        tableAndKey(of: id).flatMap { tables.firstIndex(of: $0.table) }
    }

    /// SQLiteData names a record `key:table`.
    private static func tableAndKey(of id: CKRecord.ID) -> (table: String, key: String)? {
        guard let colon = id.recordName.lastIndex(of: ":") else { return nil }
        let table = String(id.recordName[id.recordName.index(after: colon)...])
        guard tables.contains(table) else { return nil }
        return (table, String(id.recordName[..<colon]))
    }
}

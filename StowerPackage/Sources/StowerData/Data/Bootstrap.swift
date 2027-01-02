import Dependencies
import Foundation
import OSLog
import SQLiteData

private let kBootstrapLogger = Logger.stower("Bootstrap")

// MARK: - Diagnostics Types

public struct SyncDiagnostics: Equatable, Sendable {
    public var syncedItemsCount: Int
    public var syncedTagsCount: Int
    public var syncedItemTagsCount: Int
    public var pendingChangesCount: Int
    public var metadataCount: Int
    public let sampleItems: [SyncItemSummary]

    public init(
        syncedItemsCount: Int,
        pendingChangesCount: Int,
        metadataCount: Int,
        syncedTagsCount: Int = 0,
        syncedItemTagsCount: Int = 0,
        sampleItems: [SyncItemSummary] = []
    ) {
        self.syncedItemsCount = syncedItemsCount
        self.syncedTagsCount = syncedTagsCount
        self.syncedItemTagsCount = syncedItemTagsCount
        self.pendingChangesCount = pendingChangesCount
        self.metadataCount = metadataCount
        self.sampleItems = sampleItems
    }
}

public struct SyncItemSummary: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var sourceURL: String?

    public init(id: UUID, title: String, sourceURL: String?) {
        self.id = id
        self.title = title
        self.sourceURL = sourceURL
    }
}

public struct SyncDiagnosticsClient: Sendable {
    public var load: @Sendable () async throws -> SyncDiagnostics

    public init(load: @escaping @Sendable () async throws -> SyncDiagnostics) {
        self.load = load
    }

    public static let noop = Self {
        .init(syncedItemsCount: 0, pendingChangesCount: 0, metadataCount: 0, sampleItems: [])
    }
}

// MARK: - CloudSync Client Type

public struct CloudSyncClient: Sendable {
    public var start: @Sendable () async throws -> Void
    public var sendChanges: @Sendable () async throws -> Void
    public var scheduleSendChanges: @Sendable () async -> Void
    public var statusStream: @Sendable () -> AsyncStream<CloudSyncStatus>

    public init(
        start: @escaping @Sendable () async throws -> Void,
        sendChanges: @escaping @Sendable () async throws -> Void,
        scheduleSendChanges: @escaping @Sendable () async -> Void,
        statusStream: @escaping @Sendable () -> AsyncStream<CloudSyncStatus>
    ) {
        self.start = start
        self.sendChanges = sendChanges
        self.scheduleSendChanges = scheduleSendChanges
        self.statusStream = statusStream
    }

    public static let noop = Self(
        start: {},
        sendChanges: {},
        scheduleSendChanges: {},
        statusStream: { AsyncStream { _ in } }
    )
}

// MARK: - Database Setup & Migrations

public enum StowerDatabase {
    // The App Group ID is derived at runtime from the host app's bundle
    // identifier. Debug builds use `com.ryanleewilliams.stower.dev`
    // (set via `Config/Debug.xcconfig`), which maps to the `.dev` App
    // Group so Debug and Release use physically separate `stower.sqlite`
    // files and can install side-by-side. A compile-time `#if` flag
    // can't be used here because Xcode doesn't propagate target-level
    // `SWIFT_ACTIVE_COMPILATION_CONDITIONS` to Swift package dependencies.
    //
    // The CloudKit container ID is the same in both configurations —
    // Apple's code-signing automatically routes debug binaries to the
    // Dev CloudKit environment and distribution binaries to Prod.
    public static var appGroupID: String {
        let isDevBuild = Bundle.main.bundleIdentifier?.contains(".dev") == true
        return isDevBuild ? "group.com.Stower.dev" : "group.com.Stower"
    }
    public static let cloudKitContainerID = "iCloud.Stower"

    public enum DatabaseError: Error, LocalizedError {
        case appGroupContainerUnavailable(groupID: String)

        public var errorDescription: String? {
            switch self {
            case .appGroupContainerUnavailable(let groupID):
                return "App Group container '\(groupID)' is not available. Confirm both the main app and the share extension declare it in their entitlements and that the App Group is provisioned in the developer portal."
            }
        }
    }

    public static func makeDatabase() throws -> any DatabaseWriter {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true

        // The database lives in an App Group container shared with the share
        // extension. iOS kills a process with `0xDEAD10CC` ("dead lock") if it
        // still holds a lock on a file in a shared container when it is
        // suspended — which is exactly what happened in production: a periodic
        // CloudKit sync kicked off a write transaction in the background and
        // the app was suspended while it was still open.
        //
        // With this flag, the connection observes `Database.suspendNotification`
        // and stops acquiring new locks, so a pending write fails with
        // SQLITE_INTERRUPT / SQLITE_ABORT instead of getting the process
        // killed. `DatabaseSuspensionObserver` posts the notifications, and
        // `DatabaseError.isSuspended` identifies the resulting errors.
        configuration.observesSuspensionNotifications = true
        // The share extension and App Intents open the same file from their
        // own processes. GRDB's default is to fail a write the instant another
        // process holds the lock, which turned a brief overlap — the app
        // draining a job while the extension queues the next — into a lost
        // save. Waiting briefly lets the overlap resolve itself. Kept short
        // so a waiter is never parked on the lock for long on the way to
        // suspension.
        configuration.busyMode = .timeout(2)
        configuration.prepareDatabase { db in
            do {
                try db.attachMetadatabase(containerIdentifier: cloudKitContainerID)
            } catch {
                kBootstrapLogger.warning("SQLiteData metadatabase unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }

        kBootstrapLogger.debug("appGroupID = \(Self.appGroupID, privacy: .public)")
        kBootstrapLogger.debug("cloudKitContainerID = \(Self.cloudKitContainerID, privacy: .public)")

        // In .live, the database lives in the App Group container so the share
        // extension and the main app can both read and write the same file.
        // In .preview / .test, SQLiteData ignores `path` and uses a tempfile.
        let resolvedPath: String?
        @Dependency(\.context)
        var context
        if context == .live {
            let url = try resolveAppGroupDatabaseURL()
            try migrateLegacySandboxDatabaseIfNeeded(to: url)
            resolvedPath = url.path
        } else {
            resolvedPath = nil
        }

        let db = try SQLiteData.defaultDatabase(path: resolvedPath, configuration: configuration)
        if context == .test { TestFiles.deleteAtExit(TestFiles.files(ofDatabaseAt: db.path)) }
        try migrate(database: db)
        return db
    }

    private static func resolveAppGroupDatabaseURL() throws -> URL {
        guard let containerURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
        else {
            throw DatabaseError.appGroupContainerUnavailable(groupID: appGroupID)
        }
        let directory = containerURL.appendingPathComponent("Database", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("stower.sqlite")
    }

    /// One-time migration: if a sandbox-located database from before the App
    /// Group move exists, copy it (and its WAL/SHM sidecars) into the App Group
    /// container so existing data isn't lost. The legacy file is left in place
    /// as a recovery copy and can be deleted by the user later.
    private static func migrateLegacySandboxDatabaseIfNeeded(to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            return
        }
        guard let legacyURL = try legacyDefaultDatabaseURL() else { return }
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return }

        try FileManager.default.copyItem(at: legacyURL, to: destination)

        let legacyWAL = legacyURL.appendingPathExtension("wal")
        if FileManager.default.fileExists(atPath: legacyWAL.path) {
            try? FileManager.default.copyItem(
                at: legacyWAL,
                to: destination.appendingPathExtension("wal")
            )
        }
        let legacySHM = legacyURL.appendingPathExtension("shm")
        if FileManager.default.fileExists(atPath: legacySHM.path) {
            try? FileManager.default.copyItem(
                at: legacySHM,
                to: destination.appendingPathExtension("shm")
            )
        }

        kBootstrapLogger.info("Migrated legacy Stower database from \(legacyURL.path, privacy: .public) to \(destination.path, privacy: .public)")
    }

    /// Mirrors `SQLiteData.defaultDatabase`'s `.live` default path so we can
    /// detect a pre-existing sandbox database during the App Group migration.
    private static func legacyDefaultDatabaseURL() throws -> URL? {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        return applicationSupport.appendingPathComponent("SQLiteData.db")
    }

    private static func migrate(database: any DatabaseWriter) throws {
        try makeMigrator().migrate(database)
    }

    /// Every migration, in order. Separate from `migrate` so a test can stop
    /// part-way, add rows, and then run the rest — the path an existing
    /// install takes.
    static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.eraseDatabaseOnSchemaChange = false
        migrator.registerMigration("create-stower-v2-reader") { db in
            try migration_v1(db)
        }
        migrator.registerMigration("cloudkit-split-sync-v1") { db in
            try migration_v2(db)
        }
        migrator.registerMigration("add-source-html-to-content") { db in
            try migration_v3(db)
        }
        migrator.registerMigration("add-last-read-block-index") { db in
            try migration_v4(db)
        }
        migrator.registerMigration("add-isread-isstarred-softdelete-and-tags") { db in
            try migration_v5(db)
        }
        migrator.registerMigration("drop-unique-indexes-from-sync-tables") { db in
            try migration_v6(db)
        }
        migrator.registerMigration("add-ai-summary-columns") { db in
            try migration_v7(db)
        }
        migrator.registerMigration("add-pdf-support") { db in
            try migration_v8(db)
        }
        migrator.registerMigration("flexoki-background-accents") { db in
            try migration_v9(db)
        }
        migrator.registerMigration("add-raw-text-authoring-source") { db in
            try migration_v10(db)
        }
        migrator.registerMigration("add-synced-text-content-table") { db in
            try migration_v11(db)
        }
        migrator.registerMigration("add-website-archive-sync-table") { db in
            try migration_v12(db)
        }
        migrator.registerMigration("purge-mistargeted-text-sync-rows") { db in
            try migration_v13(db)
        }
        migrator.registerMigration("add-ingestion-job-lifecycle") { db in
            try migration_v14(db)
        }
        migrator.registerMigration("add-versioned-article-summary-cache") { db in
            try migration_v15(db)
        }
        migrator.registerMigration("add-versioned-web-article-captures") { db in
            try migration_v16(db)
        }
        migrator.registerMigration("add-orphan-candidate-quarantine") { db in
            try migration_v17(db)
        }
        migrator.registerMigration("add-cloud-asset-store") { db in
            try migration_v18(db)
        }
        migrator.registerMigration("add-progress-unit-count") { db in
            try migration_v19(db)
        }
        migrator.registerMigration("add-library-sort-index") { db in
            try migration_v20(db)
        }
        migrator.registerMigration("add-content-status-index") { db in
            // The column sits behind each article's whole text, which a scan
            // without the index has to read past.
            try db.execute(sql: #"""
                CREATE INDEX IF NOT EXISTS "idx_savedItemContentLocalTables_localStatus"
                ON "savedItemContentLocalTables"("localStatus", "updatedAt", "itemID")
                """#)
        }
        migrator.registerMigration("add-ingestion-job-item") { db in
            // Which article a save became, so that it can be opened by
            // whoever queued it (see `QueuedSaveProgress`).
            try #sql(#"ALTER TABLE "ingestionJobLocalTables" ADD COLUMN "itemID" TEXT"#).execute(db)
        }
        migrator.registerMigration("add-dismissed-notices") { db in
            try db.execute(sql: #"""
                CREATE TABLE IF NOT EXISTS "dismissedNoticeLocalTables" (
                  "itemID" TEXT PRIMARY KEY NOT NULL, "message" TEXT NOT NULL, "dismissedAt" TEXT NOT NULL,
                  FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
                ) STRICT
                """#)
        }
        migrator.registerMigration("add-ingestion-job-tags") { db in
            // The tags a save asked for wait here with it, as a JSON array.
            try #sql(#"ALTER TABLE "ingestionJobLocalTables" ADD COLUMN "tags" TEXT NOT NULL DEFAULT '[]'"#).execute(db)
        }
        migrator.registerMigration("add-article-briefs") { db in
            try db.execute(sql: #"""
                CREATE TABLE IF NOT EXISTS "articleBriefLocalTables" (
                  "itemID" TEXT PRIMARY KEY NOT NULL, "promptVersion" INTEGER NOT NULL,
                  "contentHash" TEXT NOT NULL, "contentUpdatedAt" TEXT NOT NULL, "kind" TEXT,
                  "point" TEXT NOT NULL, "takeaways" TEXT NOT NULL DEFAULT '[]',
                  "failedAttempts" INTEGER NOT NULL DEFAULT 0, "updatedAt" TEXT NOT NULL,
                  FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
                ) STRICT
                """#)
        }
        migrator.registerMigration("add-related-articles") { db in
            for (name, columns) in [
                ("articleTopicsLocalTables", #"""
                    "itemID" TEXT PRIMARY KEY NOT NULL, "version" INTEGER NOT NULL, "subject" TEXT,
                    "topics" TEXT NOT NULL DEFAULT '[]', "meaning" BLOB NOT NULL,
                    "topicMeaning" BLOB NOT NULL, "updatedAt" TEXT NOT NULL
                    """#),
                ("relatedArticleLocalTables", #"""
                    "itemID" TEXT NOT NULL, "likeness" REAL NOT NULL,
                    "relatedID" TEXT NOT NULL REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE,
                    PRIMARY KEY("itemID", "relatedID")
                    """#),
                ("libraryShelfLocalTables", #"""
                    "itemID" TEXT PRIMARY KEY NOT NULL, "shownOn" TEXT NOT NULL,
                    "position" INTEGER NOT NULL DEFAULT 0, "isDismissed" INTEGER NOT NULL DEFAULT 0
                    """#),
            ] {
                try db.execute(sql: #"""
                    CREATE TABLE IF NOT EXISTS "\#(name)" (\#(columns),
                      FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
                    ) STRICT
                    """#)
            }
            try db.execute(sql: #"""
                CREATE INDEX IF NOT EXISTS "idx_relatedArticleLocalTables_relatedID"
                ON "relatedArticleLocalTables"("relatedID", "itemID")
                """#)
        }
        return migrator
    }

    private static func migration_v1(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedItemTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "title" TEXT NOT NULL, "sourceURL" TEXT,
              "canonicalURL" TEXT, "renderFormat" TEXT NOT NULL DEFAULT 'structuredV1',
              "documentVersion" INTEGER NOT NULL DEFAULT 1, "content" TEXT NOT NULL,
              "excerpt" TEXT, "heroImageURL" TEXT, "author" TEXT, "publishedAt" TEXT,
              "siteName" TEXT, "readingTimeMinutes" INTEGER,
              "hasRichMedia" INTEGER NOT NULL DEFAULT 0,
              "processingState" TEXT NOT NULL DEFAULT 'queued', "processingError" TEXT,
              "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              "isArchived" INTEGER NOT NULL DEFAULT 0
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedDocumentTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "json" TEXT NOT NULL,
              "plainText" TEXT NOT NULL, "sourceHTMLHash" TEXT NOT NULL,
              "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedMediaTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "kind" TEXT NOT NULL,
              "sourceURL" TEXT NOT NULL, "localURL" TEXT, "mimeType" TEXT, "width" INTEGER,
              "height" INTEGER, "durationSeconds" REAL, "posterURL" TEXT, "caption" TEXT,
              "status" TEXT NOT NULL DEFAULT 'ready', "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedEmbedTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "provider" TEXT NOT NULL,
              "embedURL" TEXT NOT NULL, "htmlSnippet" TEXT, "status" TEXT NOT NULL DEFAULT 'ready',
              "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedImageRefTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "sourceURL" TEXT,
              "width" INTEGER NOT NULL DEFAULT 0, "height" INTEGER NOT NULL DEFAULT 0,
              "sha256" TEXT NOT NULL DEFAULT '', "status" TEXT NOT NULL DEFAULT 'pending',
              "createdAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedImageAssetTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "imageData" BLOB NOT NULL,
              "width" INTEGER NOT NULL DEFAULT 0, "height" INTEGER NOT NULL DEFAULT 0,
              "format" TEXT NOT NULL DEFAULT 'jpg', "createdAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "imageDownloadSettingsTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "globalAutoDownload" INTEGER NOT NULL DEFAULT 0,
              "askForNewSources" INTEGER NOT NULL DEFAULT 1, "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "readerAppearanceSettingsTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "fontSize" REAL NOT NULL DEFAULT 19,
              "fontStyle" TEXT NOT NULL DEFAULT 'newYork', "lineSpacing" REAL NOT NULL DEFAULT 8,
              "justification" TEXT NOT NULL DEFAULT 'leading', "theme" TEXT NOT NULL DEFAULT 'white',
              "lineWidth" REAL NOT NULL DEFAULT 820, "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "ingestionJobTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "kind" TEXT NOT NULL, "payload" TEXT NOT NULL,
              "createdAt" TEXT NOT NULL, "processedAt" TEXT
            ) STRICT
            """)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemTables_updatedAt ON "savedItemTables"("updatedAt" DESC)"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemTables_processingState ON "savedItemTables"("processingState")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedDocumentTables_itemID ON "savedDocumentTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedMediaTables_itemID ON "savedMediaTables"("itemID")"#)
        try db.execute(sql: #"CREATE UNIQUE INDEX IF NOT EXISTS idx_savedMediaTables_item_source ON "savedMediaTables"("itemID", "sourceURL")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedEmbedTables_itemID ON "savedEmbedTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_ingestionJobTables_processedAt ON "ingestionJobTables"("processedAt")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedImageRefTables_itemID ON "savedImageRefTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedImageAssetTables_itemID ON "savedImageAssetTables"("itemID")"#)
    }

    private static func migration_v2(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedItemSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "title" TEXT NOT NULL, "sourceURL" TEXT,
              "canonicalURL" TEXT, "excerpt" TEXT, "heroImageURL" TEXT, "author" TEXT,
              "publishedAt" TEXT, "siteName" TEXT, "readingTimeMinutes" INTEGER,
              "hasRichMedia" INTEGER NOT NULL DEFAULT 0, "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL, "isArchived" INTEGER NOT NULL DEFAULT 0
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedItemContentLocalTables" (
              "itemID" TEXT PRIMARY KEY NOT NULL, "renderFormat" TEXT NOT NULL DEFAULT 'structuredV1',
              "documentVersion" INTEGER NOT NULL DEFAULT 1, "plainText" TEXT NOT NULL DEFAULT '',
              "documentJSON" TEXT NOT NULL DEFAULT '', "sourceHTMLHash" TEXT NOT NULL DEFAULT '',
              "rawSourceText" TEXT NOT NULL DEFAULT '', "rawSourceMode" TEXT,
              "localStatus" TEXT NOT NULL DEFAULT 'notDownloaded', "localError" TEXT,
              "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedMediaLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "kind" TEXT NOT NULL,
              "sourceURL" TEXT NOT NULL, "localURL" TEXT, "mimeType" TEXT, "width" INTEGER,
              "height" INTEGER, "durationSeconds" REAL, "posterURL" TEXT, "caption" TEXT,
              "status" TEXT NOT NULL DEFAULT 'ready', "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedEmbedLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "provider" TEXT NOT NULL,
              "embedURL" TEXT NOT NULL, "htmlSnippet" TEXT, "status" TEXT NOT NULL DEFAULT 'ready',
              "createdAt" TEXT NOT NULL, "updatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedImageRefLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "sourceURL" TEXT,
              "width" INTEGER NOT NULL DEFAULT 0, "height" INTEGER NOT NULL DEFAULT 0,
              "sha256" TEXT NOT NULL DEFAULT '', "status" TEXT NOT NULL DEFAULT 'pending',
              "createdAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedImageAssetLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL, "imageData" BLOB NOT NULL,
              "width" INTEGER NOT NULL DEFAULT 0, "height" INTEGER NOT NULL DEFAULT 0,
              "format" TEXT NOT NULL DEFAULT 'jpg', "createdAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "imageDownloadSettingsLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "globalAutoDownload" INTEGER NOT NULL DEFAULT 0,
              "askForNewSources" INTEGER NOT NULL DEFAULT 1, "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "readerAppearanceSettingsLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "fontSize" REAL NOT NULL DEFAULT 19,
              "fontStyle" TEXT NOT NULL DEFAULT 'newYork', "lineSpacing" REAL NOT NULL DEFAULT 8,
              "justification" TEXT NOT NULL DEFAULT 'leading', "theme" TEXT NOT NULL DEFAULT 'white',
              "lineWidth" REAL NOT NULL DEFAULT 820, "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "ingestionJobLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "kind" TEXT NOT NULL, "payload" TEXT NOT NULL,
              "createdAt" TEXT NOT NULL, "processedAt" TEXT
            ) STRICT
            """)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemSyncTables_updatedAt ON "savedItemSyncTables"("updatedAt" DESC)"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemSyncTables_isArchived ON "savedItemSyncTables"("isArchived")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemContentLocalTables_itemID ON "savedItemContentLocalTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedMediaLocalTables_itemID ON "savedMediaLocalTables"("itemID")"#)
        try db.execute(sql: #"CREATE UNIQUE INDEX IF NOT EXISTS idx_savedMediaLocalTables_item_source ON "savedMediaLocalTables"("itemID", "sourceURL")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedEmbedLocalTables_itemID ON "savedEmbedLocalTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_ingestionJobLocalTables_processedAt ON "ingestionJobLocalTables"("processedAt")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedImageRefLocalTables_itemID ON "savedImageRefLocalTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedImageAssetLocalTables_itemID ON "savedImageAssetLocalTables"("itemID")"#)
        do {
            try db.execute(sql: """
                INSERT OR IGNORE INTO "savedItemSyncTables" ("id","title","sourceURL","canonicalURL","excerpt","heroImageURL","author","publishedAt","siteName","readingTimeMinutes","hasRichMedia","createdAt","updatedAt","isArchived")
                SELECT "id","title","sourceURL","canonicalURL","excerpt","heroImageURL","author","publishedAt","siteName","readingTimeMinutes","hasRichMedia","createdAt","updatedAt","isArchived" FROM "savedItemTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "savedItemContentLocalTables" ("itemID","renderFormat","documentVersion","plainText","documentJSON","sourceHTMLHash","localStatus","localError","createdAt","updatedAt")
                SELECT i."id", i."renderFormat", i."documentVersion", coalesce(d."plainText",''), coalesce(d."json",''), coalesce(d."sourceHTMLHash",''),
                  CASE WHEN coalesce(d."json",'') = '' THEN 'notDownloaded' ELSE 'available' END,
                  i."processingError", i."createdAt", i."updatedAt"
                FROM "savedItemTables" i LEFT JOIN "savedDocumentTables" d ON d."itemID" = i."id"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "savedMediaLocalTables" ("id","itemID","kind","sourceURL","localURL","mimeType","width","height","durationSeconds","posterURL","caption","status","createdAt","updatedAt")
                SELECT "id","itemID","kind","sourceURL","localURL","mimeType","width","height","durationSeconds","posterURL","caption","status","createdAt","updatedAt" FROM "savedMediaTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "savedEmbedLocalTables" ("id","itemID","provider","embedURL","htmlSnippet","status","createdAt","updatedAt")
                SELECT "id","itemID","provider","embedURL","htmlSnippet","status","createdAt","updatedAt" FROM "savedEmbedTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "savedImageRefLocalTables" ("id","itemID","sourceURL","width","height","sha256","status","createdAt")
                SELECT "id","itemID","sourceURL","width","height","sha256","status","createdAt" FROM "savedImageRefTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "savedImageAssetLocalTables" ("id","itemID","imageData","width","height","format","createdAt")
                SELECT "id","itemID","imageData","width","height","format","createdAt" FROM "savedImageAssetTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "imageDownloadSettingsLocalTables" ("id","globalAutoDownload","askForNewSources","updatedAt")
                SELECT "id","globalAutoDownload","askForNewSources","updatedAt" FROM "imageDownloadSettingsTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "readerAppearanceSettingsLocalTables" ("id","fontSize","fontStyle","lineSpacing","justification","theme","lineWidth","updatedAt")
                SELECT "id","fontSize","fontStyle","lineSpacing","justification","theme","lineWidth","updatedAt" FROM "readerAppearanceSettingsTables"
                """)
            try db.execute(sql: """
                INSERT OR IGNORE INTO "ingestionJobLocalTables" ("id","kind","payload","createdAt","processedAt")
                SELECT "id","kind","payload","createdAt","processedAt" FROM "ingestionJobTables"
                """)
            try db.execute(sql: #"DROP TABLE IF EXISTS "savedDocumentTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "savedMediaTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "savedEmbedTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "savedImageRefTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "savedImageAssetTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "imageDownloadSettingsTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "readerAppearanceSettingsTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "ingestionJobTables""#)
            try db.execute(sql: #"DROP TABLE IF EXISTS "savedItemTables""#)
        } catch { /* old schema absent — ignore */ }
    }

    private static func migration_v3(_ db: Database) throws {
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "sourceHTML" TEXT NOT NULL DEFAULT ''"#)
    }

    private static func migration_v4(_ db: Database) throws {
        // Reading-position persistence column on the sync table.
        // Nullable so unread articles are distinguishable from "at top".
        try db.execute(sql: #"ALTER TABLE "savedItemSyncTables" ADD COLUMN "lastReadBlockIndex" INTEGER"#)
    }

    private static func migration_v5(_ db: Database) throws {
        // New columns on the sync table for read/starred state and soft delete.
        try db.execute(sql: #"ALTER TABLE "savedItemSyncTables" ADD COLUMN "isRead" INTEGER NOT NULL DEFAULT 0"#)
        try db.execute(sql: #"ALTER TABLE "savedItemSyncTables" ADD COLUMN "isStarred" INTEGER NOT NULL DEFAULT 0"#)
        try db.execute(sql: #"ALTER TABLE "savedItemSyncTables" ADD COLUMN "deletedAt" TEXT"#)

        // Backfill: anything with a persisted reading position was at least opened.
        try db.execute(sql: #"UPDATE "savedItemSyncTables" SET "isRead" = 1 WHERE "lastReadBlockIndex" IS NOT NULL"#)

        // CloudKit-synced tags. FK-less to match the existing sync table pattern.
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "tagSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "name" TEXT NOT NULL DEFAULT '',
              "colorHex" TEXT,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "itemTagSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "itemID" TEXT NOT NULL,
              "tagID" TEXT NOT NULL,
              "createdAt" TEXT NOT NULL
            ) STRICT
            """)

        // Indices for filter/count queries.
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemSyncTables_isRead ON "savedItemSyncTables"("isRead")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemSyncTables_isStarred ON "savedItemSyncTables"("isStarred")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_savedItemSyncTables_deletedAt ON "savedItemSyncTables"("deletedAt")"#)
        try db.execute(sql: #"CREATE UNIQUE INDEX IF NOT EXISTS idx_tagSyncTables_name ON "tagSyncTables"(LOWER("name"))"#)
        try db.execute(sql: #"CREATE UNIQUE INDEX IF NOT EXISTS idx_itemTagSyncTables_item_tag ON "itemTagSyncTables"("itemID","tagID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_itemTagSyncTables_itemID ON "itemTagSyncTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_itemTagSyncTables_tagID ON "itemTagSyncTables"("tagID")"#)
    }

    /// SQLiteData's `SyncEngine` rejects any CloudKit-synchronized table that
    /// carries a `UNIQUE` constraint outside of the primary key. It refuses
    /// to even start, throwing `SchemaError(.uniquenessConstraint)`, because
    /// two devices could concurrently insert rows that only collide on the
    /// unique column — there's no safe reconciliation on the CloudKit side.
    ///
    /// `migration_v5` created two such indexes on synced tables:
    ///   • `idx_tagSyncTables_name`        on `LOWER(name)`
    ///   • `idx_itemTagSyncTables_item_tag` on `(itemID, tagID)`
    ///
    /// Both were pure defense-in-depth — the repository layer already does
    /// case-insensitive tag-name deduplication in `_createTag` and junction
    /// deduplication in `_addTag` before inserting — so dropping them has no
    /// behavioral impact besides letting the SyncEngine finally start.
    ///
    /// We replace them with non-unique indexes so case-insensitive tag name
    /// lookups and junction reads stay fast.
    private static func migration_v6(_ db: Database) throws {
        try db.execute(sql: #"DROP INDEX IF EXISTS idx_tagSyncTables_name"#)
        try db.execute(sql: #"DROP INDEX IF EXISTS idx_itemTagSyncTables_item_tag"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_tagSyncTables_name_lower ON "tagSyncTables"(LOWER("name"))"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS idx_itemTagSyncTables_item_tag_pair ON "itemTagSyncTables"("itemID","tagID")"#)
    }

    /// Adds cache columns for on-device AI summaries. Both columns are local-
    /// only (the table is not CloudKit-synced) and nullable; summaries stay
    /// nil until the user first requests one in the reader's AI popover.
    private static func migration_v7(_ db: Database) throws {
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "summary" TEXT"#)
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "summaryGeneratedAt" TEXT"#)
    }

    /// Adds PDF ingestion support:
    ///   • `pdfSHA256` column on the local content table — used for dedup and
    ///     to find the staged PDF file in temp during post-create placement.
    ///   • A new `savedPDFContentSyncTables` table — CloudKit-synced, carries
    ///     the extracted `documentJSON`/`plainText` for PDF items so a second
    ///     device can hydrate the structured-text view without having the PDF
    ///     bytes (which never sync). Only populated for PDF items.
    private static func migration_v8(_ db: Database) throws {
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "pdfSHA256" TEXT"#)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedPDFContentSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "documentJSON" TEXT NOT NULL DEFAULT '',
              "plainText" TEXT NOT NULL DEFAULT '',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
    }

    /// v9 — Flexoki-based background + accent color scheme.
    ///
    /// * Adds `primaryAccent` and `secondaryAccent` columns so the user can
    ///   pick a pair of hues from the 8 Flexoki accents.
    /// * Rewrites the legacy `theme` column's string values to the new
    ///   `ReaderBackground` raw values (`white|sepia|dark` → `paper|sepia|black`).
    ///   Pre-v9 users stored on "white" are migrated onto the new warm
    ///   `paper` background so the first post-upgrade open shows the
    ///   intended Flexoki look; anyone who explicitly preferred pure white
    ///   can still flip back via the reader appearance popover.
    private static func migration_v9(_ db: Database) throws {
        try db.execute(sql: #"ALTER TABLE "readerAppearanceSettingsLocalTables" ADD COLUMN "primaryAccent" TEXT NOT NULL DEFAULT 'blue'"#)
        try db.execute(sql: #"ALTER TABLE "readerAppearanceSettingsLocalTables" ADD COLUMN "secondaryAccent" TEXT NOT NULL DEFAULT 'purple'"#)
        try db.execute(sql: #"UPDATE "readerAppearanceSettingsLocalTables" SET "theme" = 'black' WHERE "theme" = 'dark'"#)
        try db.execute(sql: #"UPDATE "readerAppearanceSettingsLocalTables" SET "theme" = 'paper' WHERE "theme" = 'white'"#)
    }

    /// Adds local-only authoring source storage for text/markdown items so the
    /// reader can reopen the exact original content for editing.
    /// v11 — Synced text content for cross-device availability.
    ///
    /// Text/markdown items have no source URL to re-fetch from, so their
    /// content was previously stuck on the originating device. This table
    /// mirrors `savedPDFContentSyncTables` — CloudKit syncs it, and the
    /// second device hydrates the local content table from it on launch.
    private static func migration_v11(_ db: Database) throws {
        // Create the text content sync table if it doesn't already exist.
        // IMPORTANT: never DROP this table — SQLiteData's SyncEngine tracks
        // CloudKit change tokens alongside it. Dropping destroys that state
        // and causes BAD_REQUEST errors when the engine tries to re-register
        // the record type in production.
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedTextContentSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "plainText" TEXT NOT NULL DEFAULT '',
              "rawSourceText" TEXT NOT NULL DEFAULT '',
              "rawSourceMode" TEXT,
              "renderFormat" TEXT NOT NULL DEFAULT 'plainText',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        // If the table was created by an earlier build that included a
        // documentJSON column, drop it to match the current schema.
        // SQLite 3.35+ (iOS 15+) supports DROP COLUMN.
        do {
            try db.execute(sql: #"ALTER TABLE "savedTextContentSyncTables" DROP COLUMN "documentJSON""#)
        } catch {
            // Column doesn't exist — table was created with the current schema.
        }
    }

    /// v12 — Synced user-imported website archives.
    ///
    /// Interactive static websites (e.g. ebook companion guides) are imported
    /// as a `.zip` file. The original zip bytes are persisted here so that
    /// SQLiteData's CloudKit bridge can promote the BLOB to a CKAsset and the
    /// archive appears on every signed-in device. The second device runs a
    /// `hydrateWebsite` job that unpacks the zip into `StowerArchive/{itemID}/`
    /// on first open.
    ///
    /// Never DROP this table — its CloudKit change tokens live alongside it.
    private static func migration_v12(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedWebsiteArchiveSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "zipData" BLOB NOT NULL DEFAULT x'',
              "sha256" TEXT NOT NULL DEFAULT '',
              "originalFilename" TEXT NOT NULL DEFAULT '',
              "byteCount" INTEGER NOT NULL DEFAULT 0,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
    }

    /// v13 — Purge `savedTextContentSyncTables` rows that were written for
    /// non-text render formats. A now-fixed helper in
    /// `persistLocalContentAndCaches` mirrored every item without a
    /// `sourceURL` into this table, which meant imported `.webView`
    /// websites (and any `.pdf` items that slipped through an older guard)
    /// got an empty row here. CloudKit then echoed those empty rows back
    /// on every update, pinning the sync engine in a churn loop. Deleting
    /// the rows here propagates as a CloudKit delete on first launch, so
    /// every paired device stops the churn too.
    private static func migration_v13(_ db: Database) throws {
        try db.execute(sql: """
            DELETE FROM "savedTextContentSyncTables"
            WHERE "renderFormat" NOT IN ('plainText', 'structuredV1', 'htmlFallback')
            """)
    }

    private static func migration_v14(_ db: Database) throws {
        try #sql("""
            ALTER TABLE "ingestionJobLocalTables"
            ADD COLUMN "status" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT 'queued'
            """)
            .execute(db)
        try #sql("""
            ALTER TABLE "ingestionJobLocalTables"
            ADD COLUMN "claimedAt" TEXT
            """)
            .execute(db)
        try #sql("""
            ALTER TABLE "ingestionJobLocalTables"
            ADD COLUMN "attemptCount" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            """)
            .execute(db)
        try #sql("""
            ALTER TABLE "ingestionJobLocalTables"
            ADD COLUMN "lastError" TEXT
            """)
            .execute(db)
        try #sql("""
            UPDATE "ingestionJobLocalTables"
            SET "status" = CASE
              WHEN "processedAt" IS NULL THEN 'queued'
              ELSE 'completed'
            END
            """)
            .execute(db)
        try #sql("""
            CREATE INDEX "idx_ingestionJobLocalTables_status_createdAt"
            ON "ingestionJobLocalTables"("status", "createdAt")
            """)
            .execute(db)
    }

    /// Stores Quick and PCC-backed Enhanced summaries independently. The
    /// content hash and prompt version make stale entries harmless after an
    /// article is re-ingested or the prompts are retuned for a new model.
    private static func migration_v15(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "articleSummaryLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "itemID" TEXT NOT NULL,
              "quality" TEXT NOT NULL,
              "promptVersion" INTEGER NOT NULL,
              "contentHash" TEXT NOT NULL,
              "text" TEXT NOT NULL,
              "generatedAt" TEXT NOT NULL,
              FOREIGN KEY("itemID") REFERENCES "savedItemSyncTables"("id") ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE UNIQUE INDEX IF NOT EXISTS "idx_articleSummaryLocalTables_item_quality"
            ON "articleSummaryLocalTables"("itemID", "quality")
            """)
    }

    /// Exact web captures are additive: existing URL items remain untouched
    /// until the user explicitly refreshes them.
    private static func migration_v16(_ db: Database) throws {
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "captureID" TEXT"#)
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "captureVersion" INTEGER NOT NULL DEFAULT 0"#)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedArticleCaptureSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL,
              "captureID" TEXT NOT NULL, "version" INTEGER NOT NULL DEFAULT 1,
              "sha256" TEXT NOT NULL DEFAULT '', "byteCount" INTEGER NOT NULL DEFAULT 0,
              "chunkCount" INTEGER NOT NULL DEFAULT 0, "capturedAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedArticleCaptureChunkSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL,
              "captureID" TEXT NOT NULL, "sequence" INTEGER NOT NULL DEFAULT 0,
              "data" BLOB NOT NULL DEFAULT x'', "byteCount" INTEGER NOT NULL DEFAULT 0,
              "sha256" TEXT NOT NULL DEFAULT '', "createdAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS "idx_savedArticleCaptureSyncTables_itemID" ON "savedArticleCaptureSyncTables"("itemID")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS "idx_savedArticleCaptureChunkSyncTables_capture_sequence" ON "savedArticleCaptureChunkSyncTables"("captureID", "sequence")"#)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS "idx_savedArticleCaptureChunkSyncTables_itemID" ON "savedArticleCaptureChunkSyncTables"("itemID")"#)
    }

    /// Schema-only: quarantine bookkeeping for the orphaned-sync-row sweep in
    /// `StorageMaintenanceClient`. All destructive cleanup runs at maintenance
    /// time, never inside a migration, so it can be gated on sync health and
    /// re-run safely.
    private static func migration_v17(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "orphanCandidateLocalTables" (
              "key" TEXT PRIMARY KEY NOT NULL,
              "tableName" TEXT NOT NULL,
              "orphanID" TEXT NOT NULL,
              "firstSeenAt" TEXT NOT NULL
            ) STRICT
            """)
    }

    /// Cloud asset store: synced manifests for heavy payloads that live as
    /// app-managed CKRecords in their own zone, plus local-only per-item
    /// storage state (pin/LRU/upload) and the single-row offload policy.
    /// UUID primary keys and no unique indexes on the synced table, per the
    /// SyncEngine safety rules.
    /// Stores the reader block count beside `documentJSON` and keeps it
    /// current with triggers, so list queries never decode a document.
    /// Every live library list is `deletedAt IS NULL ORDER BY createdAt`.
    /// Only `updatedAt` was indexed for sorting, so each fetch looked rows up
    /// by `deletedAt` and sorted them in a temp b-tree. With `createdAt` as
    /// the second column the same lookup returns rows already in order.
    /// (Checked against SQLite's planner: a plain or partial `createdAt`
    /// index loses to the existing `deletedAt` one and is never used.)
    private static func migration_v20(_ db: Database) throws {
        try db.execute(sql: """
            CREATE INDEX IF NOT EXISTS "idx_savedItemSyncTables_deletedAt_createdAt"
            ON "savedItemSyncTables"("deletedAt", "createdAt" DESC)
            """)
    }

    private static func migration_v19(_ db: Database) throws {
        try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "progressUnitCount" INTEGER"#)
        try db.execute(sql: """
            UPDATE "savedItemContentLocalTables"
            SET "progressUnitCount" = CASE
              WHEN "documentJSON" <> '' AND json_valid("documentJSON")
                THEN json_array_length("documentJSON", '$.blocks')
              ELSE NULL
            END
            """)
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS "trg_savedItemContentLocalTables_progressUnitCount_insert"
            AFTER INSERT ON "savedItemContentLocalTables"
            BEGIN
              UPDATE "savedItemContentLocalTables"
              SET "progressUnitCount" = CASE
                WHEN NEW."documentJSON" <> '' AND json_valid(NEW."documentJSON")
                  THEN json_array_length(NEW."documentJSON", '$.blocks')
                ELSE NULL
              END
              WHERE "itemID" = NEW."itemID";
            END
            """)
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS "trg_savedItemContentLocalTables_progressUnitCount_update"
            AFTER UPDATE OF "documentJSON" ON "savedItemContentLocalTables"
            BEGIN
              UPDATE "savedItemContentLocalTables"
              SET "progressUnitCount" = CASE
                WHEN NEW."documentJSON" <> '' AND json_valid(NEW."documentJSON")
                  THEN json_array_length(NEW."documentJSON", '$.blocks')
                ELSE NULL
              END
              WHERE "itemID" = NEW."itemID";
            END
            """)
    }

    private static func migration_v18(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "savedAssetManifestSyncTables" (
              "id" TEXT PRIMARY KEY NOT NULL, "itemID" TEXT NOT NULL,
              "kind" TEXT NOT NULL DEFAULT '', "recordName" TEXT NOT NULL DEFAULT '',
              "sha256" TEXT NOT NULL DEFAULT '', "byteCount" INTEGER NOT NULL DEFAULT 0,
              "originalFilename" TEXT NOT NULL DEFAULT '', "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: #"CREATE INDEX IF NOT EXISTS "idx_savedAssetManifestSyncTables_itemID" ON "savedAssetManifestSyncTables"("itemID")"#)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "itemStorageLocalTables" (
              "itemID" TEXT PRIMARY KEY NOT NULL,
              "isPinned" INTEGER NOT NULL DEFAULT 0,
              "lastOpenedAt" TEXT,
              "uploadState" TEXT NOT NULL DEFAULT 'pending',
              "offloadedAt" TEXT,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS "storagePolicyLocalTables" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "budgetBytes" INTEGER,
              "updatedAt" TEXT NOT NULL
            ) STRICT
            """)
    }

    private static func migration_v10(_ db: Database) throws {
        do {
            try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "rawSourceText" TEXT NOT NULL DEFAULT ''"#)
        } catch {
            if error.localizedDescription.contains("duplicate column name") {
                // Fresh databases already include the column in the base schema.
            } else {
                throw error
            }
        }
        do {
            try db.execute(sql: #"ALTER TABLE "savedItemContentLocalTables" ADD COLUMN "rawSourceMode" TEXT"#)
        } catch {
            if error.localizedDescription.contains("duplicate column name") {
                // Fresh databases already include the column in the base schema.
            } else {
                throw error
            }
        }
    }
}

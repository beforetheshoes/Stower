import Dependencies
import Foundation
import SQLiteData

extension StowerRepository {
    static func _saveArticleCapture(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (WebCaptureManifest, [WebCaptureChunk]) async throws -> Void {
        { manifest, chunks in
            // `chunkCount == 0` marks an asset-store capture: the manifest
            // still syncs (it carries the sha/byteCount the receiving device
            // verifies against), but the bytes live in the CloudKit asset
            // zone rather than chunk rows, so `byteCount` intentionally
            // exceeds the (empty) chunk total.
            let isAssetStoreCapture = manifest.chunkCount == 0 && chunks.isEmpty
            guard isAssetStoreCapture
                || (chunks.count == manifest.chunkCount
                    && chunks.reduce(0, { $0 + $1.data.count }) == manifest.byteCount)
            else {
                throw ArticleCaptureRepositoryError.incompleteChunkSet
            }

            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                // The manifest is only published after every replacement chunk
                // is present in the same transaction.
                try SavedArticleCaptureChunkSyncTable
                    .where { $0.itemID.eq(manifest.itemID) }
                    .delete()
                    .execute(db)
                try SavedArticleCaptureSyncTable
                    .where { $0.itemID.eq(manifest.itemID) }
                    .delete()
                    .execute(db)

                for chunk in chunks {
                    try SavedArticleCaptureChunkSyncTable.insert {
                        SavedArticleCaptureChunkSyncTable.Draft(
                            id: chunk.id,
                            itemID: manifest.itemID,
                            captureID: manifest.captureID,
                            sequence: chunk.sequence,
                            data: chunk.data,
                            byteCount: chunk.data.count,
                            sha256: chunk.sha256,
                            createdAt: now
                        )
                    }
                    .execute(db)
                }
                try SavedArticleCaptureSyncTable.insert {
                    SavedArticleCaptureSyncTable.Draft(
                        id: manifest.itemID,
                        itemID: manifest.itemID,
                        captureID: manifest.captureID,
                        version: manifest.version,
                        sha256: manifest.sha256,
                        byteCount: manifest.byteCount,
                        chunkCount: manifest.chunkCount,
                        capturedAt: manifest.capturedAt,
                        updatedAt: now
                    )
                }
                .execute(db)
            }
            scheduleSync()
        }
    }

    static func _loadArticleCapture(
        database: any DatabaseWriter
    ) -> @Sendable (UUID) async throws -> SyncedWebCapture? {
        { itemID in
            try await database.read { db -> SyncedWebCapture? in
                guard let row = try SavedArticleCaptureSyncTable
                    .where({ $0.itemID.eq(itemID) })
                    .fetchOne(db)
                else { return nil }

                let chunkRows = try SavedArticleCaptureChunkSyncTable
                    .where { $0.captureID.eq(row.captureID) }
                    .fetchAll(db)
                    .sorted { $0.sequence < $1.sequence }
                let manifest = WebCaptureManifest(
                    itemID: row.itemID,
                    captureID: row.captureID,
                    sha256: row.sha256,
                    byteCount: row.byteCount,
                    chunkCount: row.chunkCount,
                    version: row.version,
                    capturedAt: row.capturedAt
                )
                let chunks = chunkRows.map {
                    WebCaptureChunk(sequence: $0.sequence, data: $0.data, sha256: $0.sha256, id: $0.id)
                }
                return SyncedWebCapture(manifest: manifest, chunks: chunks)
            }
        }
    }

    static func _markArticleCaptureInstalled(
        database: any DatabaseWriter
    ) -> @Sendable (UUID, UUID, Int) async throws -> Void {
        { itemID, captureID, version in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            try await database.write { db in
                guard try SavedItemContentLocalTable.find(itemID).fetchOne(db) != nil else { return }
                try SavedItemContentLocalTable
                    .find(itemID)
                    .update {
                        $0.captureID = #bind(captureID)
                        $0.captureVersion = version
                        $0.updatedAt = now
                    }
                    .execute(db)
            }
        }
    }

    static func _saveCapturedText(
        database: any DatabaseWriter
    ) -> @Sendable (UUID, ReaderDocument, String) async throws -> Void {
        { itemID, document, plainText in
            @Dependency(\.date.now)
            var now
            let json = try String(bytes: JSONEncoder().encode(document), encoding: .utf8) ?? ""
            let hash = sha256Hex(plainText)
            try await database.write { [now] db in
                try SavedItemContentLocalTable
                    .find(itemID)
                    .where { $0.documentJSON.eq("") }
                    .update {
                        $0.documentJSON = json
                        $0.documentVersion = document.version
                        $0.plainText = plainText
                        $0.sourceHTMLHash = hash
                        $0.updatedAt = now
                    }
                    .execute(db)
            }
        }
    }

    static func _fetchItemsMissingCapturedText(
        database: any DatabaseWriter
    ) -> @Sendable () async throws -> [UUID] {
        {
            try await database.read { db in
                try SavedItemContentLocalTable
                    .where { $0.captureVersion > 0 && $0.documentJSON.eq("") }
                    .select(\.itemID)
                    .fetchAll(db)
            }
        }
    }

    static func _removeArticleCapture(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID) async throws -> Bool {
        { itemID in
            @Dependency(\.date.now)
            var currentDate
            let now = currentDate
            // Few saves replace a capture, and finding that out should not
            // cost a write lock on the shared database.
            let hasCapture = try await database.read { db in
                let captures = try SavedArticleCaptureSyncTable.where { $0.itemID.eq(itemID) }.fetchCount(db)
                let installed = try SavedItemContentLocalTable
                    .find(itemID)
                    .where { $0.captureVersion > 0 }
                    .fetchCount(db)
                return captures + installed > 0
            }
            guard hasCapture else { return false }
            try await database.write { db in
                try SavedArticleCaptureChunkSyncTable.where { $0.itemID.eq(itemID) }.delete().execute(db)
                try SavedArticleCaptureSyncTable.where { $0.itemID.eq(itemID) }.delete().execute(db)
                try SavedAssetManifestSyncTable
                    .where { $0.itemID.eq(itemID) && $0.kind.eq(CloudAssetKind.capture.rawValue) }
                    .delete()
                    .execute(db)
                try SavedItemContentLocalTable
                    .find(itemID)
                    .update {
                        $0.captureID = #bind(nil)
                        $0.captureVersion = 0
                        $0.updatedAt = now
                    }
                    .execute(db)
            }
            scheduleSync()
            return true
        }
    }
}

public enum ArticleCaptureRepositoryError: Error, Equatable {
    case incompleteChunkSet
}

import Dependencies
import Foundation
import SQLiteData

extension StowerRepository {
    /// Queues a page, with the tag its article gets if there is one.
    public func enqueueURL(_ url: URL, tag: String?) async throws {
        if let tag {
            _ = try await enqueueTaggedURL(url.absoluteString, tag)
        } else {
            try await enqueueIngestionJob(.url, url.absoluteString)
        }
    }

    /// Queues a job and returns its ID, or the ID of the same work already
    /// waiting in the queue.
    static func _enqueueSave(
        database: any DatabaseWriter
    ) -> @Sendable (IngestionJob.Kind, String, String?) async throws -> UUID {
        { (kind: IngestionJob.Kind, payload: String, tag: String?) async throws in
            @Dependency(\.date.now)
            var now
            @Dependency(\.uuid)
            var uuid
            return try await database.write { db in
                if kind.isDeduplicated {
                    // Only jobs that are still going to run count as
                    // duplicates. A job that already gave up (`failed`) must
                    // NOT suppress a re-enqueue — re-saving is exactly how the
                    // user retries a failed import, and swallowing it would
                    // make the second attempt do nothing at all.
                    let existing = try IngestionJobLocalTable
                        .where { $0.kind.eq(kind.rawValue) }
                        .where { $0.payload.eq(payload) }
                        .where { $0.processedAt.is(nil) }
                        .where {
                            $0.status.eq(IngestionJob.Status.queued.rawValue)
                                || $0.status.eq(IngestionJob.Status.processing.rawValue)
                        }
                        .select(\.id)
                        .fetchOne(db)
                    if let existing {
                        // It may be running already. A tag that comes too
                        // late for its writes is added when it completes.
                        try addTags(db, named: [tag].compactMap(\.self), toJob: existing)
                        return existing
                    }
                }
                var tags = [tag].compactMap(\.self)
                if kind == .url {
                    // Saving a link again tries it again.
                    let held = try closeHeldSaves(db, matching: [normalizedURLKey(savedURL(fromPayload: payload))], now: now)
                    tags = merging(tags, into: held)
                }
                let id = uuid()
                try IngestionJobLocalTable
                    .insert {
                        IngestionJobLocalTable.Draft(
                            id: id,
                            kind: kind.rawValue,
                            payload: payload,
                            createdAt: now,
                            processedAt: nil,
                            tags: tags
                        )
                    }
                    .execute(db)
                return id
            }
        }
    }

    static func _claimNextIngestionJob(
        database: any DatabaseWriter
    ) -> @Sendable (Date) async throws -> IngestionJob? {
        { now in
            // An empty queue is the usual case — every activation and every
            // completed sync asks — and it should not cost a write lock on
            // the shared database. Only a queue with something to claim, or
            // a stale claim to recover, goes on to the write.
            let hasWork = try await database.read { db in
                try IngestionJobLocalTable
                    .where {
                        $0.status.eq(IngestionJob.Status.queued.rawValue)
                            || $0.status.eq(IngestionJob.Status.processing.rawValue)
                    }
                    .fetchCount(db) > 0
            }
            guard hasWork else { return nil }

            return try await database.write { db in
                try recoverStaleClaims(db, now: now)

                // Something the user just asked to save goes ahead of the
                // queue's own upkeep. Uploads, downloads and hydration are
                // queued by the dozen after a sync, and in strict arrival
                // order a new article waited behind every one of them.
                let claimable = IngestionJobLocalTable
                    .where { $0.status.eq(IngestionJob.Status.queued.rawValue) }
                    .where { $0.attemptCount < 3 }
                let userSave = try claimable
                    .where { $0.kind.in(IngestionJob.Kind.userSaves.map(\.rawValue)) }
                    .order(by: \.createdAt)
                    .fetchOne(db)
                let oldest = try userSave ?? claimable.order(by: \.createdAt).fetchOne(db)
                guard let row = oldest else { return nil }

                try IngestionJobLocalTable
                    .find(row.id)
                    .update {
                        $0.status = IngestionJob.Status.processing.rawValue
                        $0.claimedAt = #bind(now as Date?)
                        $0.attemptCount += 1
                        $0.lastError = nil as String?
                    }
                    .execute(db)

                var claimed = row
                claimed.status = IngestionJob.Status.processing.rawValue
                claimed.claimedAt = now
                claimed.attemptCount += 1
                claimed.lastError = nil
                return ingestionJob(from: claimed)
            }
        }
    }

    static func _fetchPendingSaves(
        database: any DatabaseWriter
    ) -> @Sendable () async throws -> [PendingSave] {
        {
            try await database.read { db in
                try PendingSavesRequest().fetch(db)
            }
        }
    }

    static func _claimNextIngestionJobOfKind(
        database: any DatabaseWriter
    ) -> @Sendable (IngestionJob.Kind, Date) async throws -> IngestionJob? {
        { kind, now in
            let hasWork = try await database.read { db in
                try IngestionJobLocalTable
                    .where { $0.kind.eq(kind.rawValue) }
                    .where {
                        $0.status.eq(IngestionJob.Status.queued.rawValue)
                            || $0.status.eq(IngestionJob.Status.processing.rawValue)
                    }
                    .fetchCount(db) > 0
            }
            guard hasWork else { return nil }

            return try await database.write { db in
                try recoverStaleClaims(db, now: now, kind: kind)

                let nextJob = IngestionJobLocalTable
                    .where { $0.kind.eq(kind.rawValue) }
                    .where { $0.status.eq(IngestionJob.Status.queued.rawValue) }
                    .where { $0.attemptCount < 3 }
                    .order { $0.createdAt }
                guard let row = try nextJob.fetchOne(db) else { return nil }

                try IngestionJobLocalTable
                    .find(row.id)
                    .update {
                        $0.status = IngestionJob.Status.processing.rawValue
                        $0.claimedAt = #bind(now as Date?)
                        $0.attemptCount += 1
                        $0.lastError = nil as String?
                    }
                    .execute(db)

                var claimed = row
                claimed.status = IngestionJob.Status.processing.rawValue
                claimed.claimedAt = now
                claimed.attemptCount += 1
                claimed.lastError = nil
                return ingestionJob(from: claimed)
            }
        }
    }

    static func _completeIngestionJob(
        database: any DatabaseWriter,
        scheduleSync: @escaping @Sendable () -> Void
    ) -> @Sendable (UUID, Date) async throws -> Void {
        { id, now in
            @Dependency(\.uuid)
            var uuid
            let addedTags = try await database.write { db in
                // Asked for after the article was written.
                var tags = [String]()
                if let job = try IngestionJobLocalTable.find(id).fetchOne(db),
                   let itemID = job.itemID,
                   try SavedItemSyncTable.where({ $0.id.eq(itemID) && $0.deletedAt.is(nil) }).fetchCount(db) > 0 {
                    tags = job.tags
                    try addTags(db, named: tags, to: itemID, now: now, uuid: uuid)
                }
                try IngestionJobLocalTable
                    .find(id)
                    .update {
                        $0.status = IngestionJob.Status.completed.rawValue
                        $0.claimedAt = nil as Date?
                        $0.processedAt = #bind(now as Date?)
                        $0.lastError = nil as String?
                    }
                    .execute(db)
                return !tags.isEmpty
            }
            if addedTags { scheduleSync() }
        }
    }

    static func _failIngestionJob(
        database: any DatabaseWriter
    ) -> @Sendable (UUID, String, Date) async throws -> Void {
        { id, message, _ in
            try await database.write { db in
                // A save closed while it ran, because its article was deleted,
                // must not be queued again by the way it ended.
                guard let row = try IngestionJobLocalTable.find(id).fetchOne(db),
                      row.status != IngestionJob.Status.completed.rawValue
                else { return }
                try IngestionJobLocalTable
                    .find(id)
                    .update {
                        $0.status = row.attemptCount >= 3
                            ? IngestionJob.Status.failed.rawValue
                            : IngestionJob.Status.queued.rawValue
                        $0.claimedAt = nil as Date?
                        $0.lastError = #bind(message as String?)
                    }
                    .execute(db)
            }
        }
    }

    /// Puts claimed jobs back in the queue without charging them an attempt.
    ///
    /// For imports that were cut short by the app being backgrounded or the
    /// drain being cancelled: nothing is wrong with the job, so it should
    /// neither wait out the stale-claim timeout nor move towards `failed`.
    /// Only jobs still in `processing` are touched.
    static func _releaseIngestionJobs(
        database: any DatabaseWriter
    ) -> @Sendable (Set<UUID>) async throws -> Void {
        { ids in
            guard !ids.isEmpty else { return }
            let ids = Array(ids)
            try await database.write { db in
                try IngestionJobLocalTable
                    .where { $0.id.in(ids) }
                    .where { $0.status.eq(IngestionJob.Status.processing.rawValue) }
                    .where { $0.attemptCount > 0 }
                    .update { $0.attemptCount -= 1 }
                    .execute(db)
                try IngestionJobLocalTable
                    .where { $0.id.in(ids) }
                    .where { $0.status.eq(IngestionJob.Status.processing.rawValue) }
                    .update {
                        $0.status = IngestionJob.Status.queued.rawValue
                        $0.claimedAt = nil as Date?
                    }
                    .execute(db)
            }
        }
    }

    /// Deletes jobs that finished (completed or dismissed) before `cutoff`.
    /// Nothing reads a processed job again, and text hydration payloads
    /// carry the whole source text, so the table otherwise grows forever.
    static func _pruneProcessedIngestionJobs(
        database: any DatabaseWriter
    ) -> @Sendable (Date) async throws -> Int {
        { cutoff in
            let stale = try await database.read { db in
                try IngestionJobLocalTable
                    .where { $0.processedAt < #bind(cutoff as Date?) }
                    .select(\.id)
                    .fetchAll(db)
            }
            guard !stale.isEmpty else { return 0 }
            try await database.write { db in
                try IngestionJobLocalTable
                    .where { $0.id.in(stale) }
                    .where { $0.processedAt.isNot(nil) }
                    .delete()
                    .execute(db)
            }
            return stale.count
        }
    }

    static func _fetchFailedIngestionJobs(
        database: any DatabaseWriter
    ) -> @Sendable () async throws -> [IngestionJob] {
        {
            try await database.read { db in
                try IngestionJobLocalTable
                    .where { $0.status.eq(IngestionJob.Status.failed.rawValue) }
                    .order { $0.createdAt }
                    .fetchAll(db)
                    .compactMap(ingestionJob(from:))
            }
        }
    }

    static func _retryFailedIngestionJobs(
        database: any DatabaseWriter
    ) -> @Sendable () async throws -> Void {
        {
            try await database.write { db in
                try IngestionJobLocalTable
                    .where { $0.status.eq(IngestionJob.Status.failed.rawValue) }
                    .update {
                        $0.status = IngestionJob.Status.queued.rawValue
                        $0.claimedAt = nil as Date?
                        $0.attemptCount = 0
                        $0.lastError = nil as String?
                    }
                    .execute(db)
            }
        }
    }

    static func _dismissFailedIngestionJobs(
        database: any DatabaseWriter
    ) -> @Sendable (Date) async throws -> Void {
        { now in
            try await database.write { db in
                try IngestionJobLocalTable
                    .where { $0.status.eq(IngestionJob.Status.failed.rawValue) }
                    .update {
                        $0.status = IngestionJob.Status.dismissed.rawValue
                        $0.processedAt = #bind(now as Date?)
                    }
                    .execute(db)
            }
        }
    }

    /// Closes the failed saves of an article that has since been saved some
    /// other way (Refresh in the reader), so the app stops reporting an
    /// import that needs attention for a page it now has.
    static func settleFailedSaves(db: Database, itemID: UUID, now: Date) throws {
        let failed = try IngestionJobLocalTable
            .where { $0.status.eq(IngestionJob.Status.failed.rawValue) }
            .where { $0.kind.eq(IngestionJob.Kind.url.rawValue) }
            .fetchAll(db)
        guard !failed.isEmpty else { return }
        let sourceKey = normalizedURLKey(try SavedItemSyncTable.find(itemID).fetchOne(db)?.sourceURL)
        let settled = failed
            .filter { job in
                let payload = job.payload.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let key = normalizedURLKey(payload) else { return false }
                return key == sourceKey || stableItemID(from: payload) == itemID
            }
            .map(\.id)
        guard !settled.isEmpty else { return }
        try IngestionJobLocalTable
            .where { $0.id.in(settled) }
            .update {
                $0.status = IngestionJob.Status.completed.rawValue
                $0.claimedAt = nil as Date?
                $0.processedAt = #bind(now as Date?)
                $0.lastError = nil as String?
            }
            .execute(db)
    }

    private static func ingestionJob(from row: IngestionJobLocalTable) -> IngestionJob? {
        guard
            let kind = IngestionJob.Kind(rawValue: row.kind),
            let status = IngestionJob.Status(rawValue: row.status)
        else { return nil }
        return IngestionJob(
            kind: kind,
            payload: row.payload,
            id: row.id,
            createdAt: row.createdAt,
            status: status,
            claimedAt: row.claimedAt,
            attemptCount: row.attemptCount,
            lastError: row.lastError
        )
    }

    /// Hydrates the local content table for PDF items on devices that received
    /// them via CloudKit sync. Unlike URL items (which rehydrate by re-fetching
    /// the source URL through `enqueueHydrationJobsForMissingContent`), PDFs
    /// carry their extracted text in a dedicated CloudKit-synced table so the
    /// second device can render the structured-text view without the raw PDF
    /// bytes (which never sync). This walks rows in `SavedPDFContentSyncTable`
    /// whose matching `SavedItemContentLocalTable` row is missing or empty
    /// and copies the extracted `documentJSON`/`plainText` across.
    static func _hydratePDFItemsFromSyncedContent(database: any DatabaseWriter) -> @Sendable () async throws -> Int {
        { () async throws -> Int in
            @Dependency(\.date.now)
            var now
            // Scan in a read, selecting ids only, and take the write lock
            // just for the PDFs that have nothing to render yet — after the
            // first sync that is none. This runs after every CloudKit sync;
            // the old version held a write lock while loading every PDF's
            // document and its full local content row.
            let pending: [UUID] = try await database.read { db in
                let pdfIDs = try SavedPDFContentSyncTable.select(\.id).fetchAll(db)
                guard !pdfIDs.isEmpty else { return [] }
                let renderable = Set(
                    try SavedItemContentLocalTable
                        .where { $0.itemID.in(pdfIDs) }
                        .where { $0.documentJSON.neq("") }
                        .select(\.itemID)
                        .fetchAll(db)
                )
                return pdfIDs.filter { !renderable.contains($0) }
            }
            guard !pending.isEmpty else { return 0 }

            return try await database.write { db -> Int in
                var hydrated = 0
                for id in pending {
                    guard let pdfRow = try SavedPDFContentSyncTable.find(id).fetchOne(db) else {
                        continue
                    }
                    // Re-check inside the write: content may have arrived
                    // since the read. Only populate when there is nothing to
                    // render — a locally-ingested copy is never clobbered.
                    let existing = try SavedItemContentLocalTable
                        .where { $0.itemID.eq(id) }
                        .select { ($0.itemID, $0.documentJSON.neq("")) }
                        .fetchOne(db)
                    if let existing, existing.1 {
                        continue
                    }

                    if existing != nil {
                        try SavedItemContentLocalTable
                            .find(pdfRow.id)
                            .update {
                                $0.renderFormat = RenderFormat.pdf.rawValue
                                $0.documentVersion = 1
                                $0.plainText = pdfRow.plainText
                                $0.documentJSON = pdfRow.documentJSON
                                $0.localStatus = "available"
                                $0.localError = nil as String?
                                $0.updatedAt = now
                            }
                            .execute(db)
                    } else {
                        try SavedItemContentLocalTable
                            .insert {
                                SavedItemContentLocalTable.Draft(
                                    itemID: pdfRow.id,
                                    renderFormat: RenderFormat.pdf.rawValue,
                                    documentVersion: 1,
                                    plainText: pdfRow.plainText,
                                    documentJSON: pdfRow.documentJSON,
                                    sourceHTMLHash: "",
                                    sourceHTML: "",
                                    localStatus: "available",
                                    localError: nil,
                                    createdAt: now,
                                    updatedAt: now
                                )
                            }
                            .execute(db)
                    }
                    hydrated += 1
                }
                return hydrated
            }
        }
    }

    /// Backfills `SavedTextContentSyncTable` from local content for text items
    /// that are missing a sync row. Runs on every launch so that:
    ///   • Items created before the sync table existed get a row.
    ///   • Items whose sync row was lost (e.g. by a DROP TABLE migration) are
    ///     repopulated from the still-intact local content table.
    /// Only writes for text items (sourceURL is nil, renderFormat is not pdf).
    static func _backfillTextSyncTable(database: any DatabaseWriter) -> @Sendable () async throws -> Int {
        { () async throws -> Int in
            @Dependency(\.date.now)
            var now
            // An immediate transaction is refused outright while the database
            // is suspended (GRDB waves deferred transactions and their SELECTs
            // through as read-only), so this can never start scanning after
            // the app has gone to the background.
            return try await database.writeWithoutTransaction { db -> Int in
                var backfilled = 0
                try db.inTransaction(.immediate) {
                    // Text items with local content and no usable sync row.
                    // Every filter runs in SQL so the only rows that come off
                    // disk in full — documentJSON, sourceHTML and all — are
                    // the ones that actually need a sync row, which after the
                    // first launch is none. The old version loaded the whole
                    // library's content on every launch just to skip it, and
                    // held the lock for the duration.
                    // Imported books sync as their EPUB file instead.
                    let textItemIDs = SavedItemSyncTable
                        .where { $0.sourceURL.is(nil) || $0.sourceURL.eq("") }
                        .where { !($0.canonicalURL ?? "").like("\(SavedItem.importedBookURLPrefix)%") }
                        .select(\.id)
                    let alreadySynced = SavedTextContentSyncTable
                        .where { $0.rawSourceText.neq("") }
                        .select(\.id)
                    let locals = try SavedItemContentLocalTable
                        .where { $0.localStatus.eq("available") }
                        .where { $0.renderFormat.neq("pdf") }
                        .where { $0.itemID.in(textItemIDs) }
                        .where { !$0.itemID.in(alreadySynced) }
                        .fetchAll(db)
                    for local in locals {
                        // Build the compressed raw source text for the sync row.
                        let rawText: String
                        if !local.rawSourceText.isEmpty {
                            rawText = local.rawSourceText
                        } else if !local.documentJSON.isEmpty,
                                  let data = local.documentJSON.data(using: .utf8),
                                  let document = try? JSONDecoder().decode(ReaderDocument.self, from: data),
                                  !document.blocks.isEmpty {
                            rawText = ReaderDocumentMarkdownWriter.markdown(from: document)
                        } else {
                            rawText = local.plainText
                        }
                        guard !rawText.isEmpty else { continue }

                        let compressed = TextSyncCompression.compress(rawText)
                        let truncatedPlain = String(local.plainText.prefix(1000))

                        try SavedTextContentSyncTable
                            .upsert {
                                SavedTextContentSyncTable.Draft(
                                    id: local.itemID,
                                    plainText: truncatedPlain,
                                    rawSourceText: compressed,
                                    rawSourceMode: local.rawSourceMode,
                                    renderFormat: local.renderFormat,
                                    createdAt: now,
                                    updatedAt: now
                                )
                            }
                            .execute(db)
                        backfilled += 1
                    }
                    return .commit
                }
                return backfilled
            }
        }
    }

    /// Hydrates text/markdown items that arrived via CloudKit sync by enqueuing
    /// ingestion jobs. Unlike PDFs (which sync their full documentJSON), text
    /// items only sync `rawSourceText` to stay under CloudKit's 1 MB limit.
    /// The receiving device re-parses the raw source through the text ingestion
    /// client to rebuild the document blocks.
    static func _hydrateTextItemsFromSyncedContent(database: any DatabaseWriter) -> @Sendable () async throws -> Int {
        { () async throws -> Int in
            @Dependency(\.date.now)
            var now
            @Dependency(\.uuid)
            var uuid
            // Ids only, in a read; the write lock is taken just for text items
            // with nothing rendered yet. See `_hydratePDFItemsFromSyncedContent`.
            let pending: [UUID] = try await database.read { db in
                let textIDs = try SavedTextContentSyncTable.select(\.id).fetchAll(db)
                guard !textIDs.isEmpty else { return [] }
                let renderable = Set(
                    try SavedItemContentLocalTable
                        .where { $0.itemID.in(textIDs) }
                        .where { $0.documentJSON.neq("") }
                        .select(\.itemID)
                        .fetchAll(db)
                )
                let live = Set(
                    try SavedItemSyncTable
                        .where { $0.id.in(textIDs) }
                        .select(\.id)
                        .fetchAll(db)
                )
                // An item whose hydration job is still unprocessed needs
                // nothing more from this pass. Only the few items with
                // nothing rendered get this far.
                return try textIDs.filter { id in
                    guard live.contains(id), !renderable.contains(id) else { return false }
                    return try IngestionJobLocalTable
                        .where { $0.kind.eq(IngestionJob.Kind.hydrateText.rawValue) }
                        .where { $0.payload.like("%\(id.uuidString)%") }
                        .where { $0.processedAt.is(nil) }
                        .fetchCount(db) == 0
                }
            }
            guard !pending.isEmpty else { return 0 }

            return try await database.write { db -> Int in
                var enqueued = 0
                for id in pending {
                    guard let textRow = try SavedTextContentSyncTable.find(id).fetchOne(db) else {
                        continue
                    }
                    // Skip if we already have rendered content locally.
                    let existing: SavedItemContentLocalTable? = try SavedItemContentLocalTable
                        .find(textRow.id)
                        .fetchOne(db)
                    if let existing, !existing.documentJSON.isEmpty {
                        continue
                    }

                    // Need the sync row to get the item title.
                    guard let sync = try SavedItemSyncTable.find(textRow.id).fetchOne(db) else {
                        continue
                    }

                    // Decompress the raw source text (stored compressed in the
                    // sync table to stay under CloudKit's 1 MB limit).
                    let rawSourceText = TextSyncCompression.decompress(textRow.rawSourceText)

                    // Create a placeholder local row so the library shows the
                    // item with its plainText excerpt while ingestion runs.
                    if existing == nil {
                        try SavedItemContentLocalTable
                            .insert {
                                SavedItemContentLocalTable.Draft(
                                    itemID: textRow.id,
                                    renderFormat: textRow.renderFormat,
                                    documentVersion: 1,
                                    plainText: textRow.plainText,
                                    documentJSON: "",
                                    sourceHTMLHash: "",
                                    sourceHTML: "",
                                    rawSourceText: rawSourceText,
                                    rawSourceMode: textRow.rawSourceMode,
                                    localStatus: "downloading",
                                    localError: nil,
                                    createdAt: now,
                                    updatedAt: now
                                )
                            }
                            .execute(db)
                    } else {
                        try SavedItemContentLocalTable
                            .find(textRow.id)
                            .update {
                                $0.localStatus = "downloading"
                                $0.updatedAt = now
                            }
                            .execute(db)
                    }

                    // Enqueue a hydrateText job so the text ingestion client
                    // can parse the raw source into document blocks.
                    let payload = TextHydrationPayload(
                        itemID: textRow.id,
                        rawSourceText: rawSourceText,
                        rawSourceMode: textRow.rawSourceMode,
                        title: sync.title
                    )
                    let payloadJSON = try String(
                        bytes: JSONEncoder().encode(payload),
                        encoding: .utf8
                    ) ?? ""
                    let existingJob = try IngestionJobLocalTable
                        .where { $0.kind.eq(IngestionJob.Kind.hydrateText.rawValue) }
                        .where { $0.payload.eq(payloadJSON) }
                        .where { $0.processedAt.is(nil) }
                        .fetchCount(db)
                    guard existingJob == 0 else { continue }
                    try IngestionJobLocalTable
                        .insert {
                            IngestionJobLocalTable.Draft(
                                id: uuid(),
                                kind: IngestionJob.Kind.hydrateText.rawValue,
                                payload: payloadJSON,
                                createdAt: now,
                                processedAt: nil
                            )
                        }
                        .execute(db)
                    enqueued += 1
                }
                return enqueued
            }
        }
    }

    /// How long a newly synced article is given for its capture to arrive
    /// from the device that saved it before this device fetches the page
    /// itself.
    static let hydrationGracePeriod: TimeInterval = 5 * 60

    static func _enqueueHydrationJobsForMissingContent(database: any DatabaseWriter) -> @Sendable () async throws -> Int {
        { () async throws -> Int in
            @Dependency(\.date.now)
            var now
            @Dependency(\.uuid)
            var uuid
            // Scan in a read, write only what is missing.
            //
            // This used to be one write transaction wrapping two full-table
            // scans, which meant a write lock on the shared App Group database
            // was held for as long as the scans took. Periodic CloudKit sync
            // calls this in the background, so on a large library that lock was
            // routinely open when iOS suspended the app — the 0xDEAD10CC
            // termination seen in production. Holding a *read* during the scan
            // and taking the write only when there is something to insert
            // shrinks that window to near nothing, and skips it entirely for
            // the common case where nothing needs hydrating.
            //
            // Only IDs and URLs come off disk. The previous scan loaded every
            // content row in full — documentJSON and sourceHTML for the whole
            // library — just to collect IDs, which kept a read lock open for
            // seconds on a large library and is what iOS killed the app over.
            //
            // An article saved moments ago on another device arrives here
            // before its capture does: that device is still making it. Asking
            // for the page again now would fetch it a second time and can
            // produce a different copy than the one about to sync, so a new
            // article with no capture yet is left for a later scan. One with
            // a capture is installed straight away.
            let settledBefore = now.addingTimeInterval(-StowerRepository.hydrationGracePeriod)
            let pending: [(id: UUID, url: String)] = try await database.read { db in
                try SavedItemSyncTable
                    .where { !$0.isArchived }
                    .where { $0.sourceURL.isNot(nil) }
                    .where { !$0.id.in(SavedItemContentLocalTable.select(\.itemID)) }
                    .where {
                        $0.createdAt < settledBefore
                            || $0.id.in(SavedArticleCaptureSyncTable.select(\.itemID))
                    }
                    .select { ($0.id, $0.sourceURL) }
                    .fetchAll(db)
                    .compactMap { id, url in
                        guard let url, !url.isEmpty else { return nil }
                        return (id, url)
                    }
            }

            guard !pending.isEmpty else { return 0 }

            return try await database.write { db -> Int in
                var enqueued = 0
                for (id, url) in pending {
                    // Re-check inside the write: another process (the share
                    // extension) may have inserted content since the read.
                    let existing = try SavedItemContentLocalTable
                        .where { $0.itemID.eq(id) }
                        .select(\.itemID)
                        .fetchOne(db)
                    guard existing == nil else { continue }

                    try SavedItemContentLocalTable
                        .insert {
                            SavedItemContentLocalTable.Draft(
                                itemID: id,
                                renderFormat: "structuredV1",
                                documentVersion: 1,
                                plainText: "",
                                documentJSON: "",
                                sourceHTMLHash: "",
                                sourceHTML: "",
                                localStatus: "notDownloaded",
                                localError: nil,
                                createdAt: now,
                                updatedAt: now
                            )
                        }
                        .execute(db)

                    let payload = try String(
                        bytes: JSONEncoder().encode(HydrationPayload(itemID: id, url: url)),
                        encoding: .utf8
                    ) ?? ""
                    try IngestionJobLocalTable
                        .insert {
                            IngestionJobLocalTable.Draft(
                                id: uuid(),
                                kind: IngestionJob.Kind.hydrate.rawValue,
                                payload: payload,
                                createdAt: now,
                                processedAt: nil
                            )
                        }
                        .execute(db)
                    enqueued += 1
                }
                return enqueued
            }
        }
    }
}

private extension IngestionJob.Kind {
    /// Kinds whose payload identifies the work, so re-enqueuing the same
    /// payload while an earlier job is still unprocessed is a no-op.
    ///
    /// `.url` is included: when a share appears not to have worked, people
    /// share the same link again (and again). Each attempt used to queue
    /// another job, so one link became N captures of the same page — N × up to
    /// 3 attempts of a 30s WebKit capture, all of them head-of-line blocking
    /// every other pending import.
    ///
    /// `.pdf`/`.epub`/`.website` payloads are unique staging paths and `.text`/
    /// `.markdown` payloads are user content that can legitimately repeat, so
    /// those still enqueue unconditionally.
    var isDeduplicated: Bool {
        switch self {
        case .hydrate, .hydrateText, .hydrateWebsite, .url,
             .uploadAsset, .downloadAsset, .migrateWebsiteAsset, .migrateCaptureAsset:
            true
        case .pdf, .epub, .website, .text, .markdown:
            false
        }
    }
}

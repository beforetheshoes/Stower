import Dependencies
import Foundation
import StowerData

public struct ArticleSaveResult: Equatable, Sendable {
    public let item: SavedItem
    public let state: ProcessingState
    public let warnings: [String]

    public init(item: SavedItem, state: ProcessingState, warnings: [String] = []) {
        self.item = item
        self.state = state
        self.warnings = warnings
    }
}

/// The single transaction boundary for URL saves, refreshes and hydration.
/// Native capture packages are verified and atomically installed before the
/// local capture version is exposed to Reader View.
public struct ArticleSaveClient: Sendable {
    public var save: @Sendable (URL) async throws -> ArticleSaveResult
    public var refresh: @Sendable (UUID, URL) async throws -> ArticleSaveResult
    public var hydrate: @Sendable (UUID, URL) async throws -> ArticleSaveResult
    /// Saves just the article's text so it can be read while `save` captures
    /// the page. Returns the new article, or nil when there was nothing to
    /// do: the library already has it, or its text needs the full capture.
    public var saveReadableText: @Sendable (URL) async throws -> SavedItem?

    public init(
        save: @escaping @Sendable (URL) async throws -> ArticleSaveResult,
        refresh: @escaping @Sendable (UUID, URL) async throws -> ArticleSaveResult,
        hydrate: @escaping @Sendable (UUID, URL) async throws -> ArticleSaveResult,
        saveReadableText: @escaping @Sendable (URL) async throws -> SavedItem? = { _ in nil }
    ) {
        self.save = save
        self.refresh = refresh
        self.hydrate = hydrate
        self.saveReadableText = saveReadableText
    }

    public static let failing = ArticleSaveClient(
        save: { _ in throw RepositoryError.notBootstrapped },
        refresh: { _, _ in throw RepositoryError.notBootstrapped },
        hydrate: { _, _ in throw RepositoryError.notBootstrapped }
    )

    public static let live = ArticleSaveClient(
        save: { url in
            @Dependency(\.stowerRepository)
            var repository
            @Dependency(\.urlIngestionClient)
            var ingestionClient
            if let item = try await repository.keepSavedArticle(url.absoluteString, nil) {
                return ArticleSaveResult(item: item, state: item.processingState)
            }
            // A retry puts an article whose earlier capture failed back to
            // "still saving".
            try? await repository.markProvisionalCapture(url.absoluteString, nil)
            var captured: IngestionResult?
            do {
                // A page that needs its scripts to produce its text has
                // none to fetch ahead of time; the capture reports it as soon
                // as the page has rendered. Saving it is a no-op when the
                // text is already there.
                let result = try await WebCaptureProgress.$onText.withValue({ text in
                    _ = try? await repository.createProvisionalItem(text)
                }, operation: {
                    try await ingestionClient.ingest(url)
                })
                captured = result
                try Task.checkCancellation()
                // The page may turn out to be one the library has, under
                // another address.
                if let item = try await repository.keepSavedArticle(url.absoluteString, result.canonicalURL) {
                    discard(result)
                    return ArticleSaveResult(item: item, state: item.processingState)
                }
                // Finishes the article in place if its text was saved ahead
                // of this capture.
                let item = try await repository.createItemFromIngestion(result)
                return try await finish(result: result, item: item, repository: repository)
            } catch {
                // Nothing will install what was captured.
                discard(captured)
                // The text that was saved first stays readable; say why the
                // offline copy is missing. Being backgrounded or cancelled is
                // not a failure: the job runs again. Nor is an article that
                // was deleted meanwhile.
                if !(Task.isCancelled || error is CancellationError
                    || error is SaveCancelledError || error.isDatabaseSuspension) {
                    try? await repository.markProvisionalCapture(
                        url.absoluteString,
                        ProvisionalContentStatus.failureMessage(error.localizedDescription)
                    )
                }
                throw error
            }
        },
        refresh: { itemID, url in
            @Dependency(\.stowerRepository)
            var repository
            @Dependency(\.urlIngestionClient)
            var ingestionClient
            let result = try await ingestionClient.ingest(url)
            try Task.checkCancellation()
            guard let item = try await repository.updateItemFromIngestion(itemID, result) else {
                throw ArticleSaveError.itemNoLongerExists
            }
            return try await finish(result: result, item: item, repository: repository)
        },
        hydrate: { itemID, url in
            @Dependency(\.stowerRepository)
            var repository

            // Exact synced bytes always win. A source refetch is reserved for
            // legacy rows with no capture manifest.
            if let synced = try await repository.loadArticleCapture(itemID) {
                let packageData: Data
                if synced.manifest.chunkCount > 0 {
                    packageData = try ArticleCapturePackage.reconstruct(synced)
                } else {
                    // `chunkCount == 0`: the package lives in the CloudKit
                    // asset store. Download failures throw rather than fall
                    // through to a live refetch — a refetch would silently
                    // replace the exact capture with a new one.
                    packageData = try await downloadCapturePackage(manifest: synced.manifest)
                }
                try ArticleCapturePackage.install(
                    packageData: packageData,
                    expectedHash: synced.manifest.sha256,
                    expectedCaptureID: synced.manifest.captureID,
                    for: itemID
                )
                try await CapturedText.record(for: itemID, in: repository)
                try await repository.markArticleCaptureInstalled(
                    itemID,
                    synced.manifest.captureID,
                    synced.manifest.version
                )
                let metadata = ArticleCapturePackage.metadata(for: itemID)
                try await repository.updateLocalContentStatus(
                    itemID,
                    metadata?.completeness == .partial ? "partial" : "available",
                    nil
                )
                guard let item = try await repository.loadItem(itemID) else {
                    throw ArticleSaveError.itemNoLongerExists
                }
                return ArticleSaveResult(
                    item: item,
                    state: metadata?.completeness == .partial ? .partial : .ready,
                    warnings: metadata?.warnings ?? []
                )
            }

            @Dependency(\.urlIngestionClient)
            var ingestionClient
            let result = try await ingestionClient.ingest(url)
            try Task.checkCancellation()
            try await repository.hydrateItemContent(itemID, result)
            guard let item = try await repository.loadItem(itemID) else {
                throw ArticleSaveError.itemNoLongerExists
            }
            return try await finish(result: result, item: item, repository: repository)
        },
        saveReadableText: { url in
            @Dependency(\.stowerRepository)
            var repository
            @Dependency(\.readableTextClient)
            var readableTextClient
            do {
                guard try await repository.keepSavedArticle(url.absoluteString, nil) == nil else { return nil }
            } catch is SaveCancelledError {
                return nil
            }
            guard let result = try await readableTextClient.fetch(url) else { return nil }
            try Task.checkCancellation()
            return try await repository.createProvisionalItem(result)
        }
    )

    /// Fetches an asset-store capture package and verifies it against the
    /// synced capture manifest. The asset-manifest row usually names the
    /// record, but the name is also derivable from the capture manifest —
    /// so hydration works even when the asset-manifest row hasn't synced yet.
    private static func downloadCapturePackage(manifest: WebCaptureManifest) async throws -> Data {
        @Dependency(\.cloudAssetClient)
        var cloudAssetClient
        @Dependency(\.itemStorageClient)
        var itemStorageClient
        @Dependency(\.uuid)
        var uuid

        let recordName = (try? await itemStorageClient.manifest(manifest.itemID, .capture))?.recordName
            ?? AssetManifest.makeRecordName(
                kind: .capture,
                itemID: manifest.itemID,
                sha256: manifest.sha256
            )
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("StowerCaptureDownload-\(uuid().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await cloudAssetClient.download(recordName, scratch)
        let data = try Data(contentsOf: scratch, options: .mappedIfSafe)
        guard ArticleCapturePackage.sha256(data) == manifest.sha256 else {
            throw ArticleCapturePackageError.aggregateHashMismatch
        }
        return data
    }

    /// Deletes the files of a page that nothing is going to install.
    private static func discard(_ result: IngestionResult?) {
        if let artifact = result?.webCapture {
            try? FileManager.default.removeItem(at: artifact.stagedPackageURL.deletingLastPathComponent())
        }
        if let hash = result?.pdfSHA256 {
            try? FileManager.default.removeItem(at: stagedPDF(hash: hash))
        }
    }

    /// Where a PDF fetched from a link waits for its item.
    private static func stagedPDF(hash: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("stower-pdf-stage-\(hash).pdf")
    }

    private static func finish(
        result: IngestionResult,
        item: SavedItem,
        repository: StowerRepository
    ) async throws -> ArticleSaveResult {
        if let artifact = result.webCapture {
            defer { try? FileManager.default.removeItem(at: artifact.stagedPackageURL.deletingLastPathComponent()) }
            // The package bytes go to the CloudKit asset store, not chunk
            // rows — only the (small) capture manifest syncs through the
            // SyncEngine. Other devices verify downloads against its sha.
            let manifest = try ArticleCapturePackage.makeManifest(from: artifact, itemID: item.id)
            try Task.checkCancellation()
            try await repository.saveArticleCapture(manifest, [])
            try Task.checkCancellation()
            try ArticleCapturePackage.install(artifact, for: item.id)
            // Stage the package beside the installed archive until the upload
            // job confirms it reached CloudKit.
            let pendingZip = CloudAssetService.pendingUploadCaptureURL(for: item.id)
            try? FileManager.default.removeItem(at: pendingZip)
            try FileManager.default.copyItem(at: artifact.stagedPackageURL, to: pendingZip)
            if let payload = try? AssetJobPayload(
                itemID: item.id,
                kind: .capture,
                originalFilename: ArticleCapturePackage.installedPackageFilename
            ).encoded() {
                try? await repository.enqueueIngestionJob(.uploadAsset, payload)
            }
            try await repository.markArticleCaptureInstalled(item.id, artifact.captureID, artifact.version)
            let installedItem = try await repository.loadItem(item.id) ?? item
            return ArticleSaveResult(
                item: installedItem,
                state: result.processingState,
                warnings: artifact.warnings
            )
        }

        let replacesCapture = try await removeCapture(of: item.id, repository: repository)

        // Preserve the existing non-HTML short circuits and imported/legacy
        // behaviors while new ordinary web articles use native captures.
        if result.renderFormat == .pdf, let hash = result.pdfSHA256 {
            let staged = stagedPDF(hash: hash)
            if FileManager.default.fileExists(atPath: staged.path) {
                try PDFArchiver.archivePDF(from: staged, itemID: item.id)
                try? FileManager.default.removeItem(at: staged)
            }
        } else if result.renderFormat == .webView,
                  !result.sourceHTML.isEmpty,
                  let source = result.sourceURL,
                  let baseURL = URL(string: source) {
            await AssetArchiver.archiveAssets(html: result.sourceHTML, baseURL: baseURL, itemID: item.id)
        }
        let savedItem = replacesCapture ? try await repository.loadItem(item.id) ?? item : item
        return ArticleSaveResult(item: savedItem, state: result.processingState)
    }

    /// Removes the page captured for an item by an earlier save. The reader
    /// shows a capture before anything else, so left in place it would hide
    /// what was saved now. Returns whether there was one.
    private static func removeCapture(of itemID: UUID, repository: StowerRepository) async throws -> Bool {
        @Dependency(\.itemStorageClient)
        var itemStorageClient
        @Dependency(\.cloudAssetClient)
        var cloudAssetClient
        let uploaded = try? await itemStorageClient.manifest(itemID, .capture)
        guard try await repository.removeArticleCapture(itemID) else { return false }
        try? FileManager.default.removeItem(at: ArticleCapturePackage.captureDirectory(for: itemID))
        try? FileManager.default.removeItem(at: CloudAssetService.pendingUploadCaptureURL(for: itemID))
        if let uploaded {
            try? await cloudAssetClient.delete(uploaded.recordName)
        }
        return true
    }
}

public enum ArticleSaveError: Error, LocalizedError, Equatable {
    case itemNoLongerExists

    public var errorDescription: String? {
        switch self {
        case .itemNoLongerExists:
            "This saved item no longer exists."
        }
    }
}

private enum ArticleSaveClientKey: DependencyKey {
    static let liveValue = ArticleSaveClient.live
    // Preserve dependency overrides used by reducer tests: the live wrapper
    // resolves its repository/ingester lazily from the current test context.
    static let testValue = ArticleSaveClient.live
}

extension DependencyValues {
    public var articleSaveClient: ArticleSaveClient {
        get { self[ArticleSaveClientKey.self] }
        set { self[ArticleSaveClientKey.self] = newValue }
    }
}

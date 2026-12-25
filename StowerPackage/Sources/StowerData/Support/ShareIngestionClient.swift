import Dependencies
import Foundation

public enum ShareIngestionClient {
    public enum Error: Swift.Error, LocalizedError {
        case appGroupUnavailable

        public var errorDescription: String? {
            switch self {
            case .appGroupUnavailable:
                return "The shared App Group container is not available. Reinstall the share extension."
            }
        }
    }

    /// Queues whatever `SharedItemLoader` read, and removes its scratch copy.
    /// Returns the queued job, which `SharedSaveLink` opens in the app.
    @discardableResult
    public static func enqueue(_ content: SharedContent) async throws -> UUID {
        switch content {
        case .link(let url):
            let jobID = try await enqueueURL(url)
            // The link is saved. Fetch its page too while the extension is
            // still running, so the article is there to read the moment
            // Stower is opened.
            stagePageSoon(for: url)
            return jobID
        case let .text(text, titleHint, .markdown):
            return try await enqueueMarkdown(text, titleHint: titleHint)
        case let .text(text, titleHint, mode):
            return try await enqueueText(text, titleHint: titleHint, mode: mode)
        case .pdf(let file):
            defer { removeScratchDirectory(of: file) }
            return try await enqueuePDF(file)
        case .epub(let file):
            defer { removeScratchDirectory(of: file) }
            return try await enqueueEPUB(file)
        case .webPage(let file):
            defer { removeScratchDirectory(of: file) }
            return try await enqueueWebsite(file)
        }
    }

    private static func removeScratchDirectory(of file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    @discardableResult
    public static func enqueueURL(_ url: URL) async throws -> UUID {
        try await enqueueURL(url, repository: bootstrappedRepository())
    }

    /// Largest page fetched at share time. An extension has little memory.
    static let maximumStagedPageBytes = 4_000_000

    /// Fetches the page at `url` for the app to read when it next opens
    /// (see `StagedPageStore`), without holding up the share sheet.
    ///
    /// The link is already queued when this is called; nothing here can make
    /// the share fail. The system is asked to keep the extension running
    /// after its sheet is dismissed for as long as it allows, and the fetch
    /// is cancelled when that time is up.
    public static func stagePageSoon(for url: URL) {
        let fetch = Task.detached(priority: .utility) {
            await stagePage(for: url, session: .shared)
        }
        #if os(iOS)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Fetch the shared page") { expired in
            guard !expired else {
                fetch.cancel()
                return
            }
            let finished = DispatchSemaphore(value: 0)
            Task.detached {
                await fetch.value
                finished.signal()
            }
            finished.wait()
        }
        #endif
    }

    /// Returns whether a page was staged.
    @discardableResult
    static func stagePage(
        for url: URL,
        session: URLSession,
        container: URL? = StagedPageStore.liveContainer
    ) async -> Bool {
        @Dependency(\.date.now)
        var now
        guard let container, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        guard let page = try? await ArticlePageRequest.page(
            at: url,
            session: session,
            timeout: 10,
            maximumBytes: maximumStagedPageBytes
        ) else { return false }
        return (try? StagedPageStore.store(page, for: url, in: container, now: now)) != nil
    }

    @discardableResult
    public static func enqueueText(
        _ text: String,
        titleHint: String? = nil,
        mode: TextImportMode = .auto
    ) async throws -> UUID {
        try await enqueueText(
            text,
            titleHint: titleHint,
            mode: mode,
            as: .text,
            repository: bootstrappedRepository()
        )
    }

    @discardableResult
    public static func enqueueMarkdown(_ markdown: String, titleHint: String? = nil) async throws -> UUID {
        try await enqueueText(
            markdown,
            titleHint: titleHint,
            mode: .markdown,
            as: .markdown,
            repository: bootstrappedRepository()
        )
    }

    /// Copies a PDF into the shared App Group container and enqueues a `.pdf`
    /// job for it. See `stageAndEnqueue`.
    @discardableResult
    public static func enqueuePDF(_ sourceURL: URL) async throws -> UUID {
        try await stageAndEnqueue(
            sourceURL,
            as: .pdf,
            repository: bootstrappedRepository(),
            container: appGroupContainer()
        )
    }

    /// Copies an EPUB into the shared App Group container and enqueues an
    /// `.epub` job for it. See `stageAndEnqueue`.
    @discardableResult
    public static func enqueueEPUB(_ sourceURL: URL) async throws -> UUID {
        try await stageAndEnqueue(
            sourceURL,
            as: .epub,
            repository: bootstrappedRepository(),
            container: appGroupContainer()
        )
    }

    /// Copies a `.zip` website archive, or a single HTML file, into the shared
    /// App Group container and enqueues a `.website` job for it. See
    /// `stageAndEnqueue`.
    @discardableResult
    public static func enqueueWebsite(_ sourceURL: URL) async throws -> UUID {
        try await stageAndEnqueue(
            sourceURL,
            as: .website,
            repository: bootstrappedRepository(),
            container: appGroupContainer()
        )
    }

    // MARK: - Implementation

    /// A file kind the extension can hand over, with where it is staged.
    enum StagedKind {
        case pdf
        case epub
        case website

        var jobKind: IngestionJob.Kind {
            switch self {
            case .pdf:
                .pdf
            case .epub:
                .epub
            case .website:
                .website
            }
        }

        var folder: String {
            switch self {
            case .pdf:
                "PendingPDFs"
            case .epub:
                "PendingEPUBs"
            case .website:
                "PendingWebsites"
            }
        }

        var fallbackFilename: String {
            switch self {
            case .pdf:
                "document.pdf"
            case .epub:
                "book.epub"
            case .website:
                "website.zip"
            }
        }
    }

    @discardableResult
    static func enqueueURL(_ url: URL, repository: StowerRepository) async throws -> UUID {
        try await repository.enqueueSave(.url, url.absoluteString)
    }

    @discardableResult
    static func enqueueText(
        _ text: String,
        titleHint: String?,
        mode: TextImportMode,
        as jobKind: IngestionJob.Kind,
        repository: StowerRepository
    ) async throws -> UUID {
        let payload = try QueuedTextPayloadCodec.encode(
            QueuedTextPayload(content: text, mode: mode, titleHint: titleHint)
        )
        return try await repository.enqueueSave(jobKind, payload)
    }

    /// Copies the file at `sourceURL` into `container/{folder}/{uuid}/` and
    /// enqueues a job whose payload is the absolute destination path.
    ///
    /// The share extension's picker hands over a short-lived file URL that is
    /// removed as soon as its callback returns, so the file is copied (not
    /// moved) into long-lived storage before the main app drains the job.
    /// The source is left alone.
    ///
    /// The copy goes in a UUID-named subdirectory so the original filename
    /// survives: the ingesters use it as the title when the file carries
    /// none, and a file named after a UUID would title the item with one.
    @discardableResult
    static func stageAndEnqueue(
        _ sourceURL: URL,
        as kind: StagedKind,
        repository: StowerRepository,
        container: URL
    ) async throws -> UUID {
        @Dependency(\.uuid)
        var uuid
        let pendingDir = container
            .appendingPathComponent(kind.folder, isDirectory: true)
            .appendingPathComponent(uuid().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        let filename = sourceURL.lastPathComponent.isEmpty
            ? kind.fallbackFilename
            : sourceURL.lastPathComponent
        let destination = pendingDir.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return try await repository.enqueueSave(kind.jobKind, destination.path)
    }

    private static func bootstrappedRepository() throws -> StowerRepository {
        try prepareDependencies {
            // The share extension should avoid CloudKit work.
            try $0.bootstrapStowerDatabase(enableSync: false)
        }
        @Dependency(\.stowerRepository)
        var repository
        return repository
    }

    private static func appGroupContainer() throws -> URL {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: StowerDatabase.appGroupID)
        else {
            throw Error.appGroupUnavailable
        }
        return container
    }
}

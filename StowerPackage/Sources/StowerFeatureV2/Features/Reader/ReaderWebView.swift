import StowerData
import SwiftUI
import WebKit

/// Owns the native web resources for exactly one `ReaderWebView` identity.
///
/// WebKit traps if one `WebPage` is bound to two native `WebView` instances.
/// Keeping this session private and view-owned prevents navigation and split-view
/// transitions from sharing a page while SwiftUI dismantles the previous view.
@MainActor
@Observable
final class ReaderWebViewSession {
    struct LoadKey: Hashable {
        let contentVersion: Int
        let itemID: UUID
    }

    struct ShownPage: Identifiable {
        let page: WebPage
        var id: ObjectIdentifier { ObjectIdentifier(page) }
    }

    var archiveServer: LocalArchiveServer?
    /// Whether the item has a saved archive on disk. Set when the page
    /// loads; a later appearance update re-asks only while it is false.
    var hasArchive = false
    var hasRestoredPosition = false
    /// The latest insets and width, for the end of a load: the view that
    /// started it was made before either had been measured.
    var insets: ReaderInsets = .zero
    var viewportWidth: Double?
    /// The latest, for the same reason.
    var related = [RelatedArticle]()
    /// False until the page has loaded and its position is restored. The
    /// web view stays invisible (the themed background shows) until then, so
    /// the reader never paints a blank page or a mid-load jump.
    var isRevealed = false
    var loadKey: LoadKey?
    var showsOriginal = false
    var page: WebPage?
    /// The page this one takes the place of, on screen until this one is
    /// ready, so that a finished save does not blank what is being read.
    private(set) var previousPage: WebPage?

    /// The pages to show, the one being loaded last and on top.
    func shownPages() -> [ShownPage] {
        [previousPage, page].compactMap { $0.map(ShownPage.init) }
    }

    func beginLoading(_ key: LoadKey, keepingPage: Bool) {
        if !keepingPage {
            previousPage = nil
        } else if isRevealed {
            previousPage = page
        }
        ReaderProgressCoordinator.shared.unregister(page)
        archiveServer?.stop()
        archiveServer = nil
        hasRestoredPosition = false
        isRevealed = false
        loadKey = key
        page = nil
    }

    func reset() {
        ReaderProgressCoordinator.shared.unregister(page)
        archiveServer?.stop()
        archiveServer = nil
        hasArchive = false
        hasRestoredPosition = false
        isRevealed = false
        loadKey = nil
        page = nil
        previousPage = nil
    }

    func reveal() {
        isRevealed = true
        previousPage = nil
    }

    private var spokenPassage: ReaderSpokenPassage?
    private var followRequestShown = 0
    private var spokenPassageTask: Task<Void, Never>?

    /// Shows what is being read aloud. A page does not answer while the phone
    /// is locked, so it is told only the latest passage, not each in turn.
    func show(_ passage: ReaderSpokenPassage?, whenFollowingChanges followingChanged: @escaping (Bool) -> Void) {
        let isAsking = spokenPassageTask != nil
        spokenPassage = passage
        guard !isAsking else { return }
        spokenPassageTask = Task {
            repeat {
                let asked = spokenPassage
                guard let page else { break }
                if let asked {
                    let mustFollow = asked.followRequest != followRequestShown
                    if let follows = await ReaderSpokenPassagePage.show(asked, mustFollow: mustFollow, on: page) {
                        followRequestShown = asked.followRequest
                        followingChanged(follows)
                    }
                } else {
                    await ReaderSpokenPassagePage.clear(on: page)
                }
                if asked == spokenPassage { break }
            } while true
            spokenPassageTask = nil
        }
    }

    /// Starts the video the reader tapped, now that its player is ready.
    func playVideo() {
        guard let page else { return }
        Task { await ReaderVideoCard.play(on: page) }
    }

    /// Hands over the image the reader tapped, which is on the page this one
    /// takes the place of until this one is ready.
    func enlargeImage(_ open: @escaping @MainActor (ReaderImage) -> Void) {
        let pages = shownPages().map(\.page)
        Task {
            for page in pages {
                guard let image = await ReaderImageTap.tapped(on: page) else { continue }
                open(image)
                return
            }
        }
    }

    /// Forwards a position report from the page's runtime, ignoring reports
    /// from a page that is no longer this session's.
    func reportProgress(_ report: ReaderProgressReport) {
        guard let page, previousPage == nil else { return }
        ReaderProgressCoordinator.shared.report(report, from: page)
    }
}

/// Renders articles in a WKWebView — the single rendering path for the reader.
///
/// Two content sources are supported:
///  - **Interactive** (`isWebViewFormat == true`): the raw captured article
///    HTML is served through the local archive server so embedded JS/CSS/assets
///    work for offline viewing of dynamic pages.
///  - **Structured** (`isWebViewFormat == false`): a ready-to-display HTML
///    document produced by `ReaderDocumentHTMLBuilder` is loaded inline.
///
/// CSS is injected directly into the HTML before loading; live theme/font
/// changes use JavaScript to update the `<style id="stower-reader-css">` in
/// place. Reading position is polled from the page and persisted via
/// `onReadingProgress`. What is being read aloud arrives as `spokenPassage`.
public struct ReaderWebView: View {
    let htmlSourceProvider: () -> ReaderHTMLSource
    let sourceURL: String?
    let itemID: UUID
    let contentVersion: Int
    let appearance: ReaderAppearanceSettings
    let fontScale: Double
    let viewportWidth: Double?
    /// Safe-area insets the reader view draws under (see `readerCSS`).
    let insets: ReaderInsets
    let isWebViewFormat: Bool
    let usesNativeCapture: Bool
    let spokenPassage: ReaderSpokenPassage?
    let onFollowingSpeechChanged: (Bool) -> Void
    let restoreBlockIndex: Int?
    let scrollRequest: ReaderScrollRequest?
    /// The article's sections, which an original page is searched for.
    let contents: [ReaderContentsEntry]
    /// Whether an original page needs its own scripts to show its content.
    let runsPageScripts: Bool
    let onOpenInlineEmbed: ((String) -> Void)?
    let onContentTap: (() -> Void)?
    /// Called with an image of the article that was tapped.
    let onOpenImage: ((ReaderImage) -> Void)?
    /// Other articles to offer after this one.
    let related: [RelatedArticle]
    let onOpenRelated: ((UUID) -> Void)?
    /// Called when an original page has nothing to show for itself.
    let onUnreadable: (() -> Void)?
    /// Told how far the page is scrolled, in points from its top.
    let onScroll: ((CGFloat) -> Void)?

    @State private var session = ReaderWebViewSession()
    @Environment(\.openURL)
    private var openURL

    /// Takes HTML that already exists.
    public init(
        html: @escaping () -> String,
        sourceURL: String?,
        itemID: UUID,
        contentVersion: Int,
        appearance: ReaderAppearanceSettings,
        fontScale: Double = 1,
        viewportWidth: Double? = nil,
        insets: ReaderInsets = .zero,
        isWebViewFormat: Bool = false,
        usesNativeCapture: Bool = false,
        spokenPassage: ReaderSpokenPassage? = nil,
        onFollowingSpeechChanged: @escaping (Bool) -> Void = { _ in },
        restoreBlockIndex: Int? = nil,
        scrollRequest: ReaderScrollRequest? = nil,
        contents: [ReaderContentsEntry] = [],
        runsPageScripts: Bool = false,
        related: [RelatedArticle] = [],
        onOpenRelated: ((UUID) -> Void)? = nil,
        onOpenInlineEmbed: ((String) -> Void)? = nil,
        onContentTap: (() -> Void)? = nil,
        onOpenImage: ((ReaderImage) -> Void)? = nil,
        onScroll: ((CGFloat) -> Void)? = nil,
        onUnreadable: (() -> Void)? = nil
    ) {
        self.init(
            source: { .ready(html()) },
            sourceURL: sourceURL,
            itemID: itemID,
            contentVersion: contentVersion,
            appearance: appearance,
            fontScale: fontScale,
            viewportWidth: viewportWidth,
            insets: insets,
            isWebViewFormat: isWebViewFormat,
            usesNativeCapture: usesNativeCapture,
            spokenPassage: spokenPassage,
            onFollowingSpeechChanged: onFollowingSpeechChanged,
            restoreBlockIndex: restoreBlockIndex,
            scrollRequest: scrollRequest,
            contents: contents,
            runsPageScripts: runsPageScripts,
            related: related,
            onOpenRelated: onOpenRelated,
            onOpenInlineEmbed: onOpenInlineEmbed,
            onContentTap: onContentTap,
            onOpenImage: onOpenImage,
            onScroll: onScroll,
            onUnreadable: onUnreadable
        )
    }

    /// Takes a description of the page. The document is turned into HTML
    /// off the main actor when the page loads, which for a long article is
    /// the most expensive step of opening it.
    public init(
        source: @escaping () -> ReaderHTMLSource,
        sourceURL: String?,
        itemID: UUID,
        contentVersion: Int,
        appearance: ReaderAppearanceSettings,
        fontScale: Double = 1,
        viewportWidth: Double? = nil,
        insets: ReaderInsets = .zero,
        isWebViewFormat: Bool = false,
        usesNativeCapture: Bool = false,
        spokenPassage: ReaderSpokenPassage? = nil,
        onFollowingSpeechChanged: @escaping (Bool) -> Void = { _ in },
        restoreBlockIndex: Int? = nil,
        scrollRequest: ReaderScrollRequest? = nil,
        contents: [ReaderContentsEntry] = [],
        runsPageScripts: Bool = false,
        related: [RelatedArticle] = [],
        onOpenRelated: ((UUID) -> Void)? = nil,
        onOpenInlineEmbed: ((String) -> Void)? = nil,
        onContentTap: (() -> Void)? = nil,
        onOpenImage: ((ReaderImage) -> Void)? = nil,
        onScroll: ((CGFloat) -> Void)? = nil,
        onUnreadable: (() -> Void)? = nil
    ) {
        self.htmlSourceProvider = source
        self.sourceURL = sourceURL
        self.itemID = itemID
        self.contentVersion = contentVersion
        self.appearance = appearance
        self.fontScale = fontScale
        self.viewportWidth = viewportWidth
        self.insets = insets
        self.isWebViewFormat = isWebViewFormat
        self.usesNativeCapture = usesNativeCapture
        self.spokenPassage = spokenPassage
        self.onFollowingSpeechChanged = onFollowingSpeechChanged
        self.restoreBlockIndex = restoreBlockIndex
        self.scrollRequest = scrollRequest
        self.contents = contents
        self.runsPageScripts = runsPageScripts
        self.related = related
        self.onOpenRelated = onOpenRelated
        self.onOpenInlineEmbed = onOpenInlineEmbed
        self.onContentTap = onContentTap
        self.onOpenImage = onOpenImage
        self.onUnreadable = onUnreadable
        self.onScroll = onScroll
    }

    public var body: some View {
        // The container has to always occupy real space, even before the
        // `WebPage` has been created by `loadContent()`. `Group { if let }`
        // resolves to `EmptyView` while `page == nil`, which gives the
        // parent a zero-sized child — the WebView then never gets real
        // bounds when `page` finally becomes non-nil. A `ZStack` with the
        // theme color as its first layer guarantees the container is
        // flexibly-filled regardless of whether the WebView is ready yet.
        ZStack {
            appearance.backgroundColor

            ForEach(session.shownPages()) { shown in
                WebView(shown.page)
                    .webViewContentBackground(.hidden)
                    // Blur text as it scrolls under the status bar and the
                    // Liquid Glass toolbar instead of drawing through them.
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .webViewOnScrollGeometryChange(for: CGFloat.self) { geometry in
                        geometry.contentOffset.y + geometry.contentInsets.top
                    } action: { _, newOffset in
                        onScroll?(newOffset)
                    }
                    .opacity(session.isRevealed || shown.page !== session.page ? 1 : 0)
            }

            // Heavy original pages can take seconds to load; show a spinner
            // only once the wait is long enough to notice.
            if !session.isRevealed, session.previousPage == nil {
                RevealProgressView()
            }
        }
        // Reader View manages the safe area itself through CSS (see
        // `readerCSS`), so toolbar changes never resize the page. Original
        // pages cannot be styled and keep the system behavior.
        .ignoresSafeArea(edges: isWebViewFormat ? [] : .all)
        // Keyed on item identity plus content version, not on the rendered
        // HTML bytes. Appearance changes update CSS live; they must not tear
        // down and recreate the whole WKWebView while the user drags a slider.
        .task(id: ReaderWebViewSession.LoadKey(contentVersion: contentVersion, itemID: itemID)) {
            await loadContent()
        }
        .onChange(of: appearance) { _, newAppearance in
            updateCSS(newAppearance)
        }
        .onChange(of: viewportWidth, initial: true) { _, newWidth in
            session.viewportWidth = newWidth
            updateCSS(appearance)
        }
        .onChange(of: fontScale) { _, _ in
            updateCSS(appearance)
        }
        .onChange(of: insets, initial: true) { _, newInsets in
            session.insets = newInsets
            updateCSS(appearance)
        }
        .onChange(of: session.page?.isLoading) { _, isLoading in
            // The first load is followed by `show`. This is for what comes
            // after it: a link inside a saved original page loads a new
            // document, which needs the runtime installed again.
            if isLoading == false, session.isRevealed {
                Task { await finishLoading() }
            }
        }
        .onChange(of: isWebViewFormat ? .zero : insets, initial: true) { _, covered in
            ReaderProgressCoordinator.shared.insets = covered
        }
        .onChange(of: spokenPassage) { _, passage in
            session.show(passage, whenFollowingChanges: onFollowingSpeechChanged)
        }
        .onChange(of: scrollRequest) { _, request in
            guard let request, let page = session.page else { return }
            Task {
                if isWebViewFormat {
                    await ReaderOriginalPage.jump(to: request.blockIndex, in: contents, on: page)
                } else {
                    await ReaderWebPageFactory.jumpToBlock(request.blockIndex, on: page)
                }
            }
        }
        .onChange(of: related, initial: true) { _, articles in
            session.related = articles
            guard session.isRevealed else { return }
            Task { await showRelated() }
        }
        .onDisappear {
            session.reset()
        }
    }

    // MARK: - Loading

    /// Runs once the page has finished loading: installs the runtime pieces
    /// the content needs, restores the reading position, registers the page
    /// with the progress coordinator, and only then reveals the web view.
    ///
    /// Registration lives here (and not in `loadContent`) because
    /// `page.isLoading == false` is the first moment at which the runtime's
    /// `stowerGetTopBlockIndex()` is guaranteed to exist on the JS side.
    @MainActor
    private func finishLoading() async {
        guard let page = session.page else { return }
        let loadKey = session.loadKey
        if !isWebViewFormat {
            await ReaderImageTap.install(on: page)
        }
        await ReaderWebPageFactory.installContentTapHandler(on: page)
        if usesNativeCapture && !isWebViewFormat {
            // Captured articles carry no runtime of their own.
            await ReaderWebPageFactory.installReaderRuntime(on: page)
            await ReaderWebPageFactory.installProgressReporter(on: page)
            await ReaderWebPageFactory.installVideoCards(on: page)
        }
        if isWebViewFormat {
            await ReaderWebPageFactory.installHorizontalScrollLock(on: page)
            await ReaderOriginalPage.installRuntime(
                on: page,
                isCapture: usesNativeCapture,
                runsPageScripts: runsPageScripts
            )
        }
        guard session.loadKey == loadKey, session.page === page else { return }

        // The stylesheet sets the size of everything above the reading
        // position, so it has to be in place before that position is found.
        if let css = readerCSS(appearance) {
            await ReaderWebPageFactory.updateCSS(css, on: page)
        }
        guard session.loadKey == loadKey, session.page === page else { return }
        // Structured documents bake their restore into the HTML and are
        // already positioned; captured articles restore here.
        if usesNativeCapture && !isWebViewFormat {
            await restorePositionIfNeeded(on: page)
        } else {
            session.hasRestoredPosition = true
        }
        let isBlank = if isWebViewFormat, onUnreadable != nil {
            await ReaderOriginalPage.looksBlank(page)
        } else {
            false
        }
        guard session.loadKey == loadKey, session.page === page else { return }
        if isBlank {
            onUnreadable?()
        }

        ReaderProgressCoordinator.shared.register(page)
        // Over an earlier page there is nothing to fade in from: the photo
        // both of them show would dim and come back.
        withAnimation(session.previousPage == nil ? .easeOut(duration: 0.18) : nil) {
            session.reveal()
        }
        await showRelated()
    }

    /// Below the end of the article, so nothing on screen moves. An original
    /// page is shown as its site made it.
    @MainActor
    private func showRelated() async {
        guard !isWebViewFormat, let page = session.page else { return }
        await ReaderRelatedSection.show(session.related, on: page)
    }

    @MainActor
    private func loadContent() async {
        let loadKey = ReaderWebViewSession.LoadKey(contentVersion: contentVersion, itemID: itemID)
        guard session.loadKey != loadKey || session.page == nil else {
            ReaderProgressCoordinator.shared.register(session.page)
            return
        }
        // Another article, or this one's original page, is not a newer copy
        // of what is on screen.
        session.beginLoading(
            loadKey,
            keepingPage: session.loadKey?.itemID == itemID && session.showsOriginal == isWebViewFormat
        )
        session.showsOriginal = isWebViewFormat

        let hasArchive = AssetArchiver.archiveExists(for: itemID)
        session.hasArchive = hasArchive
        let isArchive = isWebViewFormat && hasArchive
        let nativeArchiveURL = usesNativeCapture
            ? ArticleCapturePackage.archiveURL(for: itemID, original: isWebViewFormat)
            : nil

        let currentSourceURL = sourceURL
        let currentItemID = itemID
        let currentAppearance = appearance
        let openEmbed = onOpenInlineEmbed ?? { _ in }
        let toggleChrome = onContentTap ?? {}
        let openImage = onOpenImage ?? { _ in }
        let openRelated = onOpenRelated ?? { _ in }

        // A captured article is shown from its archive and needs none of the
        // HTML below, so it is loaded before that HTML is built.
        let archiveData = nativeArchiveURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        // The inputs are read here, on the main actor; the HTML is built
        // off it.
        let currentHTML = archiveData == nil ? await htmlSourceProvider().build() : ""
        guard Task.isCancelled == false, session.loadKey == loadKey else { return }

        // Made here so each branch below only has to load it.
        func makePage(runsPageScripts: Bool = true) -> WebPage {
            ReaderWebPageFactory.makePage(
                openExternalURL: { [openURL] url in openURL(url) },
                openInlineEmbed: { openEmbed($0) },
                toggleChrome: { toggleChrome() },
                reportProgress: { [session] report in session.reportProgress(report) },
                playVideo: { [session] in session.playVideo() },
                enlargeImage: { [session] in session.enlargeImage { openImage($0) } },
                openRelated: { openRelated($0) },
                runsPageScripts: runsPageScripts
            )
        }

        if let archiveData {
            let baseURL = currentSourceURL.flatMap(URL.init(string:)) ?? URL(string: "about:blank")!
            // The reader's own capture is plain HTML and images, which load
            // far sooner unpacked than through WebKit's archive loader. An
            // original page can have frames and scripts, and stays with it.
            let unpacked = isWebViewFormat ? nil : await ReaderCaptureArchive.unpack(archiveData)
            guard Task.isCancelled == false, session.loadKey == loadKey else { return }
            let newPage = makePage(runsPageScripts: isWebViewFormat ? runsPageScripts : true)
            if isWebViewFormat {
                await ReaderOriginalPage.keepOffline(newPage, showing: archiveData)
                guard Task.isCancelled == false, session.loadKey == loadKey else { return }
            }
            if let unpacked, let handler = ReaderPagePool.shared.captureHandler(for: newPage) {
                handler.serve(unpacked.resources)
                // Every address in the page is already a full one, so where
                // it is loaded matters only to a player.
                let pageURL = ReaderVideoCard.isPresent(in: unpacked.html) ? ReaderVideoCard.pageURL : baseURL
                let html = readerCSS(currentAppearance).map(unpacked.page(styledWith:)) ?? unpacked.html
                await show(newPage, loading: newPage.load(html: html, baseURL: pageURL), for: loadKey)
            } else {
                await show(
                    newPage,
                    loading: newPage.load(
                        archiveData,
                        mimeType: "application/x-webarchive",
                        characterEncoding: .utf8,
                        baseURL: baseURL
                    ),
                    for: loadKey
                )
            }
        } else if isArchive {
            let (loadURL, server) = await Self.prepareArchive(
                html: currentHTML,
                sourceURL: currentSourceURL,
                itemID: currentItemID,
                appearance: currentAppearance
            )
            guard let loadURL, let server else { return }
            guard Task.isCancelled == false, session.loadKey == loadKey else {
                server.stop()
                return
            }

            let newPage = makePage()
            session.archiveServer = server
            await show(newPage, loading: newPage.load(URLRequest(url: loadURL)), for: loadKey)
        } else {
            // Structured / HTML-fallback path. Served by `LocalArchiveServer`
            // because the pictures of a PDF or a book are files next to the
            // page; the startup cost is ~10ms, well below perceivable latency.
            // A page with a video on it has no such files, and has to be at
            // an address of its own for the player.
            if ReaderVideoCard.isPresent(in: currentHTML) {
                let newPage = makePage()
                let navigation = newPage.load(html: currentHTML, baseURL: ReaderVideoCard.pageURL)
                await show(newPage, loading: navigation, for: loadKey)
            } else if let (loadURL, server) = await Self.prepareStructuredServer(
                html: currentHTML,
                itemID: currentItemID
            ) {
                guard Task.isCancelled == false, session.loadKey == loadKey else {
                    server.stop()
                    return
                }
                let newPage = makePage()
                session.archiveServer = server
                await show(newPage, loading: newPage.load(URLRequest(url: loadURL)), for: loadKey)
            } else {
                guard Task.isCancelled == false, session.loadKey == loadKey else { return }
                // Fallback: if the scratch dir write or server start fails,
                // fall back to an in-memory load so the reader still shows
                // content.
                let base = currentSourceURL.flatMap(URL.init(string:)) ?? URL(string: "about:blank")!
                let newPage = makePage()
                await show(newPage, loading: newPage.load(html: currentHTML, baseURL: base), for: loadKey)
            }
        }
    }

    /// Puts `page` on screen and finishes setting it up once `navigation`,
    /// the load that was just started on it, is done.
    ///
    /// The navigation's own events are followed instead of the page's
    /// `isLoading`: a page handed out by `ReaderPagePool` has loaded before,
    /// so `isLoading` can read false before this load has even begun, and
    /// the reader was revealed on a page that was still blank.
    @MainActor
    private func show<Navigation: AsyncSequence>(
        _ page: WebPage,
        loading navigation: Navigation,
        for loadKey: ReaderWebViewSession.LoadKey
    ) async where Navigation.Element == WebPage.NavigationEvent {
        session.page = page
        let patience = Task { [onUnreadable, session] in
            try await Task.sleep(for: ReaderOriginalPage.patience)
            if isWebViewFormat, session.loadKey == loadKey, !session.isRevealed {
                onUnreadable?()
            }
        }
        defer { patience.cancel() }
        do {
            for try await event in navigation where event == .finished {
                break
            }
        } catch {
            // A failed load still shows whatever arrived.
        }
        guard !Task.isCancelled, session.loadKey == loadKey, session.page === page else { return }
        await finishLoading()
    }

    /// Writes the structured reader HTML into a per-item scratch directory and
    /// starts a `LocalArchiveServer` pointing at it. The returned URL is what
    /// the WebView should load; the returned server must be retained for the
    /// lifetime of the reader view and stopped on dismiss.
    ///
    /// For PDF items, also symlinks every `pdf-page-N.jpg` from the
    /// permanent archive directory (`StowerArchive/{itemID}/`) into the
    /// scratch dir so the local server can serve them as relative-path
    /// assets alongside `index.html`. The PDF ingestion pipeline emits
    /// `<img src="pdf-page-N.jpg">` as relative URLs specifically because
    /// WKWebView blocks `file://` asset loads from documents loaded over
    /// HTTP — the symlinks keep the page images in the same origin as
    /// the HTML.
    nonisolated private static func prepareStructuredServer(
        html: String,
        itemID: UUID
    ) async -> (URL, LocalArchiveServer)? {
        let scratchDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StowerReader", isDirectory: true)
            .appendingPathComponent(itemID.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
            let indexURL = scratchDir.appendingPathComponent("index.html")
            try Data(html.utf8).write(to: indexURL, options: .atomic)
        } catch {
            return nil
        }

        // Symlink PDF page images from the archive into the scratch dir.
        // Skips any source file that doesn't exist on disk to prevent
        // dangling symlinks (which would cause the local server to 404).
        PDFArchiver.symlinkPageImages(for: itemID, into: scratchDir)
        EPUBBookArchiver.symlinkImages(for: itemID, into: scratchDir)

        let server = LocalArchiveServer(archiveDir: scratchDir, articlePath: "/", originURL: nil)
        guard let port = try? await server.start() else { return nil }
        let loadURL = URL(string: "http://localhost:\(port)/")!
        return (loadURL, server)
    }

    /// Prepares archive content off the main actor: patches HTML, injects CSS, starts server.
    nonisolated private static func prepareArchive(
        html: String,
        sourceURL: String?,
        itemID: UUID,
        appearance: ReaderAppearanceSettings
    ) async -> (URL?, LocalArchiveServer?) {
        // Interactive mode shows the original archived page unmodified —
        // that is the whole point of the `.webView` format. No theme CSS
        // injection, no background overrides. If the user wants themed,
        // comfortable text they switch to Reader View from the toolbar.
        if !html.isEmpty {
            AssetArchiver.refreshIndexHTML(for: itemID, sourceHTML: html)
        } else {
            AssetArchiver.refreshIndexHTML(for: itemID)
        }
        // Wipe any overlay CSS block baked in by an older build.
        AssetArchiver.stripLegacyInjectedCSS(for: itemID)

        let archiveDir = AssetArchiver.archiveDirectory(for: itemID)
        let sourceURLValue = sourceURL.flatMap(URL.init(string:))

        // For URL-ingested archives `index.html` sits at the archive root,
        // and the server's article-path shortcut maps the original URL path
        // to that root index. Zip-imported archives can instead have a
        // nested entry (e.g. `guide/index.html` referencing sibling folders
        // via `../`), and promoting those contents would silently break
        // those references. When the root index is missing, serve the
        // nested entry directly — `articlePath` is set to a sentinel that
        // matches nothing so the server's shortcut stays out of the way.
        let rootIndexExists = FileManager.default.fileExists(
            atPath: archiveDir.appendingPathComponent("index.html").path
        )

        let articlePath: String
        let loadURLPath: String
        if rootIndexExists {
            let path = sourceURLValue?.path ?? "/"
            articlePath = path
            loadURLPath = path
        } else if let nested = WebsiteArchiveUnpacker.findEntryURL(in: archiveDir),
                  let relative = WebsiteArchiveUnpacker.relativePath(of: nested, in: archiveDir) {
            articlePath = ""
            loadURLPath = "/\(relative)"
        } else {
            let path = sourceURLValue?.path ?? "/"
            articlePath = path
            loadURLPath = path
        }

        // Resolve the origin used by the local server's fetch-through.
        // Prefer the fresh `sourceURL` from the caller; fall back to the
        // archive's persisted metadata so archives created before the
        // metadata sidecar existed still self-heal on first open.
        let originURL: URL? = {
            if let sourceURLValue {
                var components = URLComponents(url: sourceURLValue, resolvingAgainstBaseURL: false)
                components?.path = ""
                components?.query = nil
                components?.fragment = nil
                if let stripped = components?.url {
                    AssetArchiver.saveMetadata(origin: stripped, for: itemID)
                    return stripped
                }
            }
            return AssetArchiver.loadOriginURL(for: itemID)
        }()

        let server = LocalArchiveServer(
            archiveDir: archiveDir,
            articlePath: articlePath,
            originURL: originURL
        )
        guard let port = try? await server.start() else { return (nil, nil) }

        let loadURL = URL(string: "http://localhost:\(port)\(loadURLPath)")!
        return (loadURL, server)
    }

    // MARK: - Live CSS updates

    @MainActor
    private func updateCSS(_ appearance: ReaderAppearanceSettings) {
        guard let page = session.page, let css = readerCSS(appearance) else { return }
        Task {
            await ReaderWebPageFactory.updateCSS(css, on: page)
        }
    }

    /// The reader stylesheet for the page on screen, or nil when the page
    /// is shown as its site made it.
    @MainActor
    private func readerCSS(_ appearance: ReaderAppearanceSettings) -> String? {
        // Interactive mode: leave the original page untouched. Appearance
        // settings apply only to Reader View.
        if isWebViewFormat {
            // An archive can be written while the reader is open (switching
            // to web view does it), so a "no" from load time is asked again.
            // A "yes" is kept: archives are not removed under an open reader.
            if !session.hasArchive, !usesNativeCapture {
                session.hasArchive = AssetArchiver.archiveExists(for: itemID)
            }
            if usesNativeCapture || session.hasArchive {
                return nil
            }
        }

        return appearance.readerCSS(
            pageWidth: CGFloat(session.viewportWidth ?? 0),
            fontScale: fontScale,
            insets: session.insets
        )
    }

    // MARK: - Restore reading position

    @MainActor
    private func restorePositionIfNeeded(on page: WebPage) async {
        guard
            !session.hasRestoredPosition,
            let restoreBlockIndex,
            restoreBlockIndex > 0
        else {
            session.hasRestoredPosition = true
            return
        }
        session.hasRestoredPosition = true
        await ReaderWebPageFactory.scrollToBlock(restoreBlockIndex, on: page)
    }
}

/// A spinner that appears only after a noticeable delay, so quick loads
/// show nothing but the themed background.
private struct RevealProgressView: View {
    @State private var isVisible = false

    var body: some View {
        ProgressView()
            .controlSize(.large)
            .opacity(isVisible ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(700))
                withAnimation(.easeIn(duration: 0.2)) {
                    isVisible = true
                }
            }
    }
}

import Dependencies
import Foundation
import StowerData
import WebKit

public struct CapturedWebArticle: Equatable, Sendable {
    public var ingestion: IngestionResult
    public var artifact: WebCaptureArtifact

    public init(ingestion: IngestionResult, artifact: WebCaptureArtifact) {
        self.ingestion = ingestion
        self.artifact = artifact
    }
}

public struct WebArticleCaptureClient: Sendable {
    public var capture: @Sendable (URL) async throws -> CapturedWebArticle

    public init(capture: @escaping @Sendable (URL) async throws -> CapturedWebArticle) {
        self.capture = capture
    }

    public static let failing = WebArticleCaptureClient { _ in throw URLError(.cannotLoadFromNetwork) }
    public static let live = WebArticleCaptureClient { url in
        try await WebArticleCaptureSession.capture(url)
    }
}

private enum WebArticleCaptureClientKey: DependencyKey {
    static let liveValue = WebArticleCaptureClient.live
    static let testValue = WebArticleCaptureClient.failing
}

extension DependencyValues {
    public var webArticleCaptureClient: WebArticleCaptureClient {
        get { self[WebArticleCaptureClientKey.self] }
        set { self[WebArticleCaptureClientKey.self] = newValue }
    }
}

/// The link led to a YouTube video, which is played rather than captured.
struct VideoLinkError: Error, Equatable {
    /// Where the link led.
    var address: URL
    var video: YouTubeURLDetector.Match

    init?(_ address: URL?) {
        guard let address, let video = YouTubeURLDetector.match(address) else { return nil }
        self.address = address
        self.video = video
    }
}

/// What a capture can hand over before it is finished.
public enum WebCaptureProgress {
    /// Called with the article's text as soon as the rendered page has it,
    /// while the capture goes on to wait for images and build its archives.
    /// A page whose article only exists after its scripts run has no other
    /// way to be read before the capture is done.
    @TaskLocal public static var onText: (@Sendable (IngestionResult) async -> Void)?
}

enum WebCaptureDOMProbe {
    static let deliveredTextJavaScript = "document.body ? document.body.textContent : ''"

    /// The number of images that have a real source and have not finished
    /// loading, as a string. Images are switched to eager first: the capture
    /// view never scrolls, so a lazy image below the fold would otherwise
    /// never start, and never finish. A failed image counts as finished.
    static let pendingImageCountJavaScript = """
        (() => {
          let pending = 0;
          for (const image of document.images) {
            const source = image.currentSrc || image.getAttribute('src') || '';
            if (!source || source.startsWith('data:')) continue;
            if (image.loading === 'lazy') image.loading = 'eager';
            if (!image.complete) pending += 1;
          }
          return String(pending);
        })()
        """

    /// Changes when something that can be read or seen is added to the page.
    /// Scripts and frames are not: on a page with ads, they never stop
    /// arriving.
    static let visibleContentJavaScript = """
        (() => {
          const body = document.body;
          if (!body) return '';
          const unseen = 'script, style, link, meta, noscript, template, iframe';
          const elements = body.querySelectorAll(`*:not(${unseen})`).length;
          const markup = [...body.querySelectorAll(unseen)].reduce((sum, el) => sum + el.textContent.length, 0);
          const sources = [...document.images].reduce((sum, image) => sum + (image.currentSrc || image.src).length, 0);
          return `${elements}:${body.textContent.length - markup}:${document.images.length}:${sources}`;
        })()
        """

    /// The addresses of the images `pendingImageCountJavaScript` counts.
    static let pendingImageSourcesJavaScript = """
        JSON.stringify([...document.images]
          .filter((image) => !image.complete)
          .map((image) => image.getAttribute('src') || ''))
        """

    static func containsUsableText(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40
    }
}

@MainActor
final class WebArticleCaptureSession {
    private let webView: WKWebView
    private let navigator = CaptureNavigationDelegate()

    /// Viewport the capture WebView lays out at.
    ///
    /// This is load-bearing for image quality, not cosmetic. Responsive images
    /// pick their source from `srcset` + `sizes`, and `sizes` is usually
    /// viewport-relative (`100vw` on Substack, most CMSs, and most news
    /// sites). Capturing at `.zero` made `100vw` resolve to 0, so the browser
    /// selected the *smallest* candidate every time — Substack's 424w variant
    /// out of 424/848/1272/1456 — and `normalizeRenderedResources` then
    /// stripped `srcset`, baking that thumbnail in permanently. Every archived
    /// article ended up with images too small and too soft to fill a phone
    /// column, let alone a 3x one.
    ///
    /// 1024pt wide selects a candidate around 1272w on typical `srcset`
    /// ladders — enough for a 3x phone and a Mac window, without pulling the
    /// largest variant of every image into the offline archive.
    private static let captureViewport = CGRect(x: 0, y: 0, width: 1024, height: 1366)

    private static let missingImagesWarning = "Some images had not finished loading when the page was saved."

    private static let missingDrawingsWarning = "Some of the page's charts could not be saved as pictures."

    private init(webView: WKWebView) {
        self.webView = webView
        webView.navigationDelegate = navigator
    }

    static func makeConfiguration(dataStore: WKWebsiteDataStore) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        return configuration
    }

    static func capture(_ url: URL, loadTimeout: Duration = .seconds(30)) async throws -> CapturedWebArticle {
        // A site the user has been checked by knows this device from the
        // cookies it set then, and from the browser it set them in.
        let isVerified = VerifiedSites.contains(url)
        let configuration = makeConfiguration(dataStore: isVerified ? VerifiedSites.dataStore : .nonPersistent())
        if let frames = DrawnFigures.framesScript() {
            configuration.userContentController.addUserScript(frames)
        }
        let webView = WKWebView(frame: captureViewport, configuration: configuration)
        if !isVerified {
            webView.customUserAgent = "Mozilla/5.0 (Macintosh; Apple Silicon Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Stower/1"
        }
        return try await WebArticleCaptureSession(webView: webView).run(url, loadTimeout: loadTimeout)
    }

    /// Captures a page that is already open in `webView`, as it stands.
    /// Loading it again could meet the check the user has just passed.
    static func capture(openIn webView: WKWebView, sourceURL: URL) async throws -> CapturedWebArticle {
        let session = WebArticleCaptureSession(webView: webView)
        webView.frame = captureViewport
        // The page chose its images for the window it was shown in. Setting
        // the candidates again makes it choose for this one. They have to be
        // cleared first: WebKit does nothing for a value that is the same.
        try await session.javascriptVoid("""
            (() => {
              for (const element of document.querySelectorAll('picture source[srcset], img[srcset]')) {
                const candidates = element.srcset;
                element.srcset = '';
                element.srcset = candidates;
              }
              return true;
            })()
            """)
        return try await session.archive(sourceURL: sourceURL)
    }

    private func run(_ sourceURL: URL, loadTimeout: Duration) async throws -> CapturedWebArticle {
        var didLoad = true
        var request = URLRequest(url: sourceURL)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        do {
            try await navigator.load(timeout: loadTimeout) { self.webView.load(request) }
        } catch CaptureNavigationError.timeout {
            let text = try? await javascriptString(WebCaptureDOMProbe.deliveredTextJavaScript)
            guard WebCaptureDOMProbe.containsUsableText(text) else { throw CaptureNavigationError.timeout }
            didLoad = false
        }
        return try await archive(sourceURL: sourceURL, didLoad: didLoad)
    }

    /// Saves the page the web view has loaded, or is still loading when
    /// `didLoad` is false.
    private func archive(sourceURL: URL, didLoad: Bool = true) async throws -> CapturedWebArticle {
        if let link = VideoLinkError(webView.url) { throw link }
        var warnings = [String]()
        var completeness: WebCaptureCompleteness = .complete

        // Most pages have their text by now; one drawn by scripts has it
        // once the page stops changing.
        var reportedText = await reportText(sourceURL: sourceURL)
        var settled = await waitForDOMQuiet()
        if !settled || !didLoad {
            // Ad slots, video players and counters never stand still, and
            // one ad that does not answer keeps a page loading for good.
            // What matters is whether the article among them is there.
            settled = await waitForArticleQuiet(sourceURL: sourceURL, didLoad: didLoad)
        }
        try Task.checkCancellation()
        if await waitForDecision() {
            // The rest of the article has only now been shown.
            _ = await waitForDOMQuiet()
        }
        if !reportedText {
            reportedText = await reportText(sourceURL: sourceURL)
        }
        if !settled {
            completeness = .partial
            warnings.append(
                didLoad
                    ? "The page kept changing while it was saved; late-loading media may be missing."
                    : "The page did not finish loading within 30 seconds; content that had rendered was saved."
            )
        }
        let drawnFigures = DrawnFigures(webView: webView)
        if await drawnFigures.revealStory() {
            // Its charts are drawn only now that there is room for them.
            _ = await waitForDOMQuiet()
        }
        try Task.checkCancellation()
        try await normalizeRenderedResources()
        // Normalizing switches lazy images to eager, which is the first time
        // anything below the fold starts to load. The archive holds only
        // what has arrived, so give them a chance to.
        let imagesArrived = await waitForImages(maximum: .seconds(6))
        let missingImages = imagesArrived ? [] : await pendingImageSources()
        try Task.checkCancellation()
        try await annotateRenderedSizes()
        await LinkedOriginals.mark(in: webView)
        let isMembersOnly = try await markHiddenContent() != .nothing
        if isMembersOnly {
            completeness = .partial
            warnings.insert(MembersOnlyWall.partialArticleWarning, at: 0)
        }

        await SlideshowCaptions.mark(in: webView)

        // A page that is only a stop on the way may take its time to send
        // the reader on.
        if let link = navigator.videoLink { throw link }
        let finalURL = webView.url ?? sourceURL
        let readability = try await runMozillaReadability()
        // Before anything else can arrive on the page that is not marked.
        guard let renderedHTML = try await javascriptString(FoldedSections.openedPageJavaScript) else {
            throw URLIngestionError.noExtractableContent
        }
        let archiver = PageArchiver(webView: webView)
        let originalArchive = try await archiver.archive()
        var extraction: RenderedArticleExtraction
        do {
            extraction = try await RenderedArticleExtractor.extractInBackground(
                renderedHTML: renderedHTML,
                sourceURL: finalURL,
                readability: readability
            )
        } catch URLIngestionError.noExtractableContent where isMembersOnly {
            throw URLIngestionError.membersOnly
        }
        var pictures = [DrawnFigures.Picture]()
        _ = try await webView.evaluateJavaScript(FoldedSections.definitionJavaScript + ";null", in: nil, contentWorld: .defaultClient)
        if let drawn = await drawnFigures.photograph(),
           let illustrated = try? await RenderedArticleExtractor.extractInBackground(
               renderedHTML: drawn.html,
               sourceURL: finalURL,
               readability: try await runMozillaReadability(on: .drawnFigures),
               pageHTML: renderedHTML
           ),
           // The words come first, should the pictures cost any.
           illustrated.plainText.count * 2 > extraction.plainText.count {
            extraction = illustrated
            pictures = drawn.pictures.filter { illustrated.readerHTML.contains($0.address) }
            if drawn.isPartial {
                completeness = .partial
                warnings.append(Self.missingDrawingsWarning)
            }
        }
        try Task.checkCancellation()
        // Trackers and ads are images too. One that never answers is only
        // missed if it is in the article.
        if missingImages.contains(where: extraction.shows(image:)) {
            completeness = .partial
            warnings.append(Self.missingImagesWarning)
        }
        extraction.warnings.append(contentsOf: warnings)

        // ReaderDocument remains a derived index for listening/search/AI. The
        // actual reader renders the archive built from the preserved DOM.
        var indexed = try await extraction.indexedResult(sourceURL: sourceURL, finalURL: finalURL)
        indexed.processingState = completeness == .complete ? .ready : .partial
        indexed.processingError = warnings.isEmpty ? nil : warnings.joined(separator: " ")
        indexed.sourceHTML = renderedHTML
        extraction.addLeadPhoto(above: indexed.document)

        let readerHTML = PageArchiver.holding(pictures, in: extraction.readerHTML)
        async let posters: Void = ReaderVideoPoster.live.save(forVideosIn: readerHTML)
        do {
            try await navigator.load(timeout: .seconds(15)) {
                self.webView.loadHTMLString(readerHTML, baseURL: finalURL)
            }
        } catch CaptureNavigationError.timeout {
            // The text is already in hand; only slow images are outstanding.
            // Save what arrived instead of failing the whole article.
            completeness = .partial
            if !warnings.contains(Self.missingImagesWarning) { warnings.append(Self.missingImagesWarning) }
        }
        // The reader page is what gets read offline. It has no scripts, so
        // nothing changes it after load; only its images can still be in
        // flight, and an archive made before they land has none of them.
        if await waitForImages(maximum: .seconds(8)) == false, completeness == .complete {
            completeness = .partial
            warnings.append(Self.missingImagesWarning)
        }
        try Task.checkCancellation()
        try await javascriptVoid(RenderedArticleExtraction.dropUnusableLeadPhotoJavaScript)
        let readerArchive = try await archiver.archive(with: pictures)
        await posters
        let captureID = UUID()
        let artifact = try await ArticleCapturePackage.stageFitting(
            captureID: captureID,
            sourceURL: finalURL,
            content: ArticleCapturePackage.Content(
                readerArchive: readerArchive,
                originalArchive: originalArchive,
                document: indexed.document,
                plainText: indexed.plainText
            ),
            completeness: completeness,
            warnings: warnings
        )
        if artifact.warnings != warnings {
            // Something had to be left out for the package to fit.
            indexed.processingState = .partial
            indexed.processingError = artifact.warnings.joined(separator: " ")
        }
        indexed.webCapture = artifact
        return CapturedWebArticle(ingestion: indexed, artifact: artifact)
    }

    /// Hands the article's text, as rendered so far, to whoever asked for
    /// it. Returns whether there was enough of it to hand over.
    private func reportText(sourceURL: URL) async -> Bool {
        guard let onText = WebCaptureProgress.onText else { return true }
        let finalURL = webView.url ?? sourceURL
        // What the site hides from the reader is not to be handed over. The
        // page may still show other things it hides now, so nothing stays
        // marked.
        let finding = try? await markHiddenContent()
        let shown = await extractRenderedArticle(finalURL: finalURL)
        await forgetMarks()
        guard let finding, finding != .undecided,
              let extraction = shown,
              extraction.plainText.count >= ReadableTextClient.minimumTextLength,
              var result = try? await extraction.indexedResult(sourceURL: sourceURL, finalURL: finalURL),
              !result.document.blocks.isEmpty
        else { return false }
        result.renderFormat = .structuredV1
        result.sourceHTML = ""
        result.processingError = nil
        await onText(result)
        return true
    }

    /// The article as the page shows it now, or nil when there is none yet.
    private func extractRenderedArticle(finalURL: URL) async -> RenderedArticleExtraction? {
        guard let readability = try? await runMozillaReadability(),
              let renderedHTML = try? await javascriptString(FoldedSections.openedPageJavaScript)
        else { return nil }
        return try? await RenderedArticleExtractor.extractInBackground(
            renderedHTML: renderedHTML,
            sourceURL: finalURL,
            readability: readability
        )
    }

    private func normalizeRenderedResources() async throws {
        try await javascriptVoid("""
            (() => {
              // Script-driven lazy loaders park a placeholder in `src` and keep
              // the real address in a data attribute until the image scrolls
              // into view. The capture view never scrolls, so below the fold
              // the placeholder is all there is. Left alone, every such image
              // carries the same placeholder address, and the reader page
              // drops all but the first as duplicates.
              //
              // Lists name each address with its width or density, in any
              // order. The narrowest one that fills the page will do, or
              // else the largest. A comma can be part of an address.
              const needed = window.innerWidth * window.devicePixelRatio;
              const bestCandidate = (set) => {
                const listed = [...(set || '').matchAll(/([^\\s,]\\S*[^\\s,])(?:\\s+([\\d.]+)([wx]))?\\s*(?:,|$)/g)]
                  .map(([, address, size, unit]) => ({ address, size: Number(size) || 1, isWidth: unit === 'w' }))
                  .sort((a, b) => a.size - b.size);
                return listed.find((one) => one.isWidth && one.size >= needed) || listed.pop();
              };
              const addressIn = (set) => bestCandidate(set)?.address || '';
              const listOf = (image) => image.dataset.srcset || image.dataset.lazySrcset;
              const deferredSource = (image) => {
                const data = image.dataset;
                return data.src || data.lazySrc || data.original || data.lazy || data.url
                  || data.hiResSrc || data.fullSrc
                  || addressIn(listOf(image)) || '';
              };
              const isPlaceholder = (image) => {
                const current = image.currentSrc || image.getAttribute('src') || '';
                if (!current || current.startsWith('data:')) return true;
                if (image.complete && image.naturalWidth > 0 && image.naturalWidth <= 2) return true;
                const classes = image.classList;
                return classes.contains('lazyload') || classes.contains('lazy') || classes.contains('b-lazy');
              };
              // The stand-in can also be a real picture, a few points wide.
              const isStandIn = (image) => {
                const listed = bestCandidate(listOf(image));
                return !!listed?.isWidth && !image.srcset && listed.size > image.naturalWidth;
              };
              for (const image of document.images) {
                const deferred = deferredSource(image);
                let chosen = image.currentSrc || image.src || deferred;
                if (deferred && isPlaceholder(image)) chosen = deferred;
                else if (isStandIn(image)) chosen = addressIn(listOf(image));
                if (chosen) image.src = new URL(chosen, document.baseURI).href;
                image.removeAttribute('srcset'); image.removeAttribute('sizes'); image.loading = 'eager';
              }
              for (const source of document.querySelectorAll('picture source,video source,audio source')) {
                const chosen = source.src || source.dataset.src
                  || addressIn(source.srcset || source.dataset.srcset);
                if (chosen) source.src = new URL(chosen, document.baseURI).href;
                source.removeAttribute('srcset');
              }
              for (const media of document.querySelectorAll('[poster]')) {
                media.poster = new URL(media.poster, document.baseURI).href;
              }
              return true;
            })()
            """)
    }

    /// Records the size the page shows its drawings and shrunken images at.
    ///
    /// Extraction leaves the site's style sheets out, and with them the only
    /// thing that says a drawing is a 20-point icon. An image is recorded
    /// only when the page shows it small, like an author's portrait, and it
    /// is really larger; any other is shown at its own size, up to the width
    /// of the page.
    ///
    /// In a button, an image shown small is its icon, and one shown large is
    /// a picture that the button opens.
    private func annotateRenderedSizes() async throws {
        let attribute = RenderedArticleExtractor.renderedSizeAttribute
        try await javascriptVoid("""
            (() => {
              const small = 200;
              for (const element of document.querySelectorAll('svg, img')) {
                const box = element.getBoundingClientRect();
                if (element.localName === 'img') {
                  if (!element.complete || !box.width || !box.height) continue;
                  const isInButton = !!element.closest('button');
                  if (isInButton && Math.min(box.width, box.height) > small) {
                    element.setAttribute('\(RenderedArticleExtractor.largeAttribute)', '1');
                  }
                  if (Math.max(box.width, box.height) > small) continue;
                  if (!isInButton && element.naturalWidth <= box.width) continue;
                }
                element.setAttribute('\(attribute)', `${box.width}x${box.height}`);
              }
              return true;
            })()
            """)
    }

    /// Marks what is on the page and is not the article's to show. Returns
    /// whether the site keeps the article, or the rest of it, for members.
    private func markHiddenContent() async throws -> MembersOnlyWall.Finding {
        // Before hidden text is looked for, which this block then counts as.
        let finding = try await findWall()
        try await annotateHiddenContent()
        return finding
    }

    private func findWall() async throws -> MembersOnlyWall.Finding {
        // Questions folded away below an article are not the rest of it.
        try await javascriptVoid(FoldedSections.markJavaScript)
        let finding = try await javascriptString(MembersOnlyWall.findJavaScript).flatMap(MembersOnlyWall.Finding.init) ?? .nothing
        if finding != .nothing {
            try await javascriptVoid(FoldedSections.forgetJavaScript)
        }
        return finding
    }

    private func forgetMarks() async {
        try? await javascriptVoid(MembersOnlyWall.forgetJavaScript)
        try? await javascriptVoid(FoldedSections.forgetJavaScript)
    }

    /// Waits for a site that hides the rest of an article to either show it
    /// or ask for a subscription. Returns whether it was shown.
    ///
    /// The site asks a server first, and the page stands still meanwhile. A
    /// site that never decides has not shown the rest.
    private func waitForDecision(maximum: Duration = .seconds(8)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: maximum)
        var hasWaited = false
        while true {
            let finding = try? await findWall()
            await forgetMarks()
            guard finding == .undecided else { return hasWaited && finding == .nothing }
            guard clock.now < deadline else { return false }
            hasWaited = true
            guard await pause(for: .milliseconds(250)) else { return false }
        }
    }

    /// Marks elements the page is not actually showing, so extraction can drop
    /// them.
    ///
    /// Extraction runs on the serialized DOM with SwiftSoup, which has no CSS
    /// engine — so anything a page keeps in the DOM but hides with CSS gets
    /// read as article text. Quiz widgets that stack every question and *both*
    /// the "correct" and "incorrect" explanations as `display:none` panels,
    /// inactive tabs and off-screen menus all came through as walls of
    /// nonsense.
    ///
    /// The capture WebView does have a CSS engine, so the visibility question
    /// is answered here, where it can actually be answered, and the result is
    /// recorded as an attribute for `RenderedArticleExtractor` to act on.
    ///
    /// Marking (not removing) keeps the Original View archive faithful — the
    /// elements are invisible there anyway.
    ///
    /// Deliberately conservative:
    ///   * Only `display:none` / `visibility:hidden|collapse` count. Zero-size
    ///     and off-viewport elements are left alone, because that is also what
    ///     lazy-loaded and not-yet-scrolled-to content looks like.
    ///   * Anything containing media is left alone. Carousels legitimately
    ///     hide every slide but the active one, so marking on visibility alone
    ///     deleted whole galleries — on a How-To Geek article, 20 of its 26
    ///     images sat inside a `display:none` wrapper. A drawing counts only
    ///     when it has labels or pictures in it, as a chart does: every closed
    ///     menu has icons.
    ///   * A folded section of the article, which `FoldedSections` has marked,
    ///     is kept. What is hidden inside one is still looked at.
    ///   * If marking would hide nearly all of the page's text the whole pass
    ///     is abandoned, so a page still mid-hydration is never gutted.
    private func annotateHiddenContent() async throws {
        try await javascriptVoid("""
            (() => {
              const body = document.body;
              if (!body) return true;

              // Scripts sit in the page as undisplayed text, often far more
              // of it than the article: counted, they make any page look as
              // if hiding things would leave too little of it.
              const CODE = 'script, style, noscript, template';
              const textLength = (el) => {
                let length = (el.textContent || '').trim().length;
                for (const code of el.querySelectorAll(CODE)) length -= (code.textContent || '').length;
                return Math.max(0, length);
              };
              const totalText = textLength(body);
              const MEDIA = 'img, picture, video, audio, figure, iframe, svg:has(text, image)';
              const candidates = [];
              for (const el of body.querySelectorAll('*')) {
                if (el.matches(CODE) || el.closest('[data-stower-hidden]')) continue;
                // Already inside something hidden, and counted with it.
                if (candidates.length && candidates[candidates.length - 1].contains(el)) continue;
                if (el.matches('[data-stower-folded]')) continue;
                const style = window.getComputedStyle(el);
                const fold = el.closest('[data-stower-folded]');
                const isUnseen = (style.visibility === 'hidden' || style.visibility === 'collapse')
                  && !(fold && window.getComputedStyle(fold).visibility === style.visibility);
                if (style.display !== 'none' && !isUnseen) continue;
                // Hidden media is usually an off-screen carousel slide, which
                // is content worth keeping. Only hidden *text* is dropped.
                if (el.matches(MEDIA) || el.querySelector(MEDIA)) continue;
                if (!(el.textContent || '').trim()) continue;
                candidates.push(el);
              }

              // Bail out if what is left would be too thin to be the article.
              let hiddenText = 0;
              for (const el of candidates) {
                hiddenText += textLength(el);
              }
              if (totalText > 0 && (totalText - hiddenText) < Math.max(400, totalText * 0.15)) {
                return true;
              }

              for (const el of candidates) {
                el.setAttribute('data-stower-hidden', '1');
              }
              return true;
            })()
            """)
    }

    /// What Readability is run on.
    private enum ReadabilitySource {
        case page
        /// The copy of the page with pictures in the place of its drawings.
        case drawnFigures
    }

    private func runMozillaReadability(on page: ReadabilitySource = .page) async throws -> MozillaReadabilityResult? {
        guard let source = MozillaReadabilityResult.scriptSource() else { return nil }
        // The copy is out of reach of the page's own scripts.
        let world: WKContentWorld = page == .page ? .page : .defaultClient
        try await webView.evaluateJavaScript(source + ";" + FoldedSections.definitionJavaScript + ";null", in: nil, contentWorld: world)
        let script = """
            (() => {
              try {
                const rename = (element, name) => {
                  const other = (element.ownerDocument ?? document).createElement(name);
                  for (const { name, value } of [...element.attributes]) other.setAttribute(name, value);
                  other.append(...element.childNodes);
                  element.replaceWith(other);
                  return other;
                };
                const bare = (text) => text.replace(/\\s+/g, '');
                const read = (left) => {
                  const clone = (globalThis.stowerFigures?.page ?? document).cloneNode(true);
                  stowerFolds.open(clone);
                  const folds = [...clone.querySelectorAll('[data-stower-opened]')];
                  const words = folds.map((fold) => bare(fold.textContent));
                  for (const index of left) folds[index].remove();
                  // A menu can have more words than the article. Readability
                  // then takes the whole page for it, and drops the parts of
                  // the article that look least like one. Some sites have the
                  // article itself in such an element.
                  const NAVIGATION = 'nav, [role=navigation]';
                  const proseIn = (root) => [...root.querySelectorAll('p')]
                    .filter((p) => !p.closest('[data-stower-hidden]') && p.textContent.trim().length >= 80)
                    .reduce((sum, p) => sum + p.textContent.trim().length, 0);
                  const prose = proseIn(clone);
                  if (prose) {
                    for (const element of clone.querySelectorAll(NAVIGATION)) {
                      if (proseIn(element) * 4 >= prose) rename(element, 'div').removeAttribute('role');
                      else if (!element.querySelector('h1, main, article, [itemprop~=articleBody]')) element.remove();
                    }
                  }
                  // Readability scores elements by class and id, and counts
                  // "media", "meta", "scroll" and "widget" against them. Sites
                  // name their image wrappers exactly that
                  // (`figure > div.figure-media > img`), so the picture went
                  // and its caption stayed. A figure is content by definition:
                  // hide the names inside one while Readability runs, then
                  // put them back for the class-based rules downstream.
                  for (const element of clone.querySelectorAll('figure, figure *')) {
                    for (const name of ['class', 'id']) {
                      if (!element.hasAttribute(name)) continue;
                      element.setAttribute('data-stower-' + name, element.getAttribute(name));
                      element.removeAttribute(name);
                    }
                  }
                  // It also drops every button and what is hidden from screen
                  // readers. A picture in one goes through as something else,
                  // for `releasePictures` to decide about.
                  const holdsPicture = (element) => element.querySelector('img') && element.textContent.trim().length <= \(RenderedArticleExtractor.longestSlideText);
                  for (const button of clone.querySelectorAll('button')) {
                    if (holdsPicture(button)) rename(button, 'span').setAttribute('data-stower-button', '');
                  }
                  for (const element of clone.querySelectorAll('[aria-hidden="true"], [hidden]')) {
                    if (!holdsPicture(element)) continue;
                    element.setAttribute('data-stower-waiting', '');
                    element.removeAttribute('aria-hidden');
                    element.removeAttribute('hidden');
                  }
                  return { words, result: new Readability(clone, { keepClasses: true }).parse() };
                };
                // One folded section can have more words than any part of the
                // article around it, like what is said in a video. Readability
                // then takes it for the article.
                const left = new Set();
                let result;
                while (true) {
                  const reading = read(left);
                  result = reading.result;
                  const said = bare(result?.textContent ?? '');
                  const samples = [said.slice(0, 200), said.slice(said.length / 2, said.length / 2 + 200), said.slice(-200)];
                  const fold = said ? reading.words.findIndex((text, index) => !left.has(index) && samples.every((sample) => text.includes(sample))) : -1;
                  if (fold < 0 || left.size >= 3) break;
                  left.add(fold);
                }
                if (!result) return null;
                if (result.content) {
                  const holder = document.createElement('template');
                  holder.innerHTML = result.content;
                  for (const name of ['class', 'id']) {
                    for (const element of holder.content.querySelectorAll('[data-stower-' + name + ']')) {
                      element.setAttribute(name, element.getAttribute('data-stower-' + name));
                      element.removeAttribute('data-stower-' + name);
                    }
                  }
                  for (const element of holder.content.querySelectorAll('[data-stower-waiting]')) {
                    element.setAttribute('aria-hidden', 'true');
                    element.removeAttribute('data-stower-waiting');
                  }
                  for (const element of holder.content.querySelectorAll('[data-stower-button]')) {
                    rename(element, 'button').removeAttribute('data-stower-button');
                  }
                  result.content = holder.innerHTML;
                }
                return JSON.stringify(result);
              } catch (_) { return null; }
            })()
            """
        let json = try await webView.evaluateJavaScript(script, in: nil, contentWorld: world) as? String
        guard let json else { return nil }
        return await Self.readabilityResult(from: json)
    }

    @concurrent
    private static func readabilityResult(from json: String) async -> MozillaReadabilityResult? {
        try? JSONDecoder().decode(MozillaReadabilityResult.self, from: Data(json.utf8))
    }

    /// Waits until every image on the page has either loaded or failed.
    /// Returns false if some were still loading when time ran out.
    private func waitForImages(maximum: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: maximum)
        while true {
            let pending = (try? await javascriptString(WebCaptureDOMProbe.pendingImageCountJavaScript)) ?? "0"
            if pending == "0" {
                return true
            }
            guard clock.now < deadline else { return false }
            guard await pause(for: .milliseconds(200)) else { return false }
        }
    }

    private func pendingImageSources() async -> [String] {
        guard let json = try? await javascriptString(WebCaptureDOMProbe.pendingImageSourcesJavaScript) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    /// Waits until the page stops changing. Returns false if it was still
    /// changing when time ran out.
    private func waitForDOMQuiet() async -> Bool {
        await waitForQuiet {
            (try? await self.javascriptString(WebCaptureDOMProbe.visibleContentJavaScript)) ?? ""
        }
    }

    /// Waits until the article stops changing, whatever the page around it
    /// does. Returns false if it was still changing when time ran out, or if
    /// the page has no article.
    ///
    /// On a page that is still loading, the article may also stand still
    /// because the rest of it is on its way. It counts as there once the
    /// page's own HTML has arrived and it has an article's worth of text.
    private func waitForArticleQuiet(sourceURL: URL, didLoad: Bool) async -> Bool {
        let finalURL = webView.url ?? sourceURL
        return await waitForQuiet {
            if !didLoad {
                let state = try? await self.javascriptString("document.readyState")
                guard let state, state != "loading" else { return "" }
            }
            guard let article = await self.extractRenderedArticle(finalURL: finalURL),
                  didLoad || article.plainText.count >= ReadableTextClient.minimumTextLength
            else { return "" }
            return await Self.signature(of: article)
        }
    }

    /// Text and elements only: a site may give the same picture a new address
    /// or an element a new name at any moment.
    @concurrent
    private static func signature(of article: RenderedArticleExtraction) async -> String {
        let elements = article.readerHTML.utf8.count { $0 == UInt8(ascii: "<") }
        return "\(elements):\(article.plainText)"
    }

    /// Waits until `signature` stays the same for three samples in a row.
    /// An empty one stands for content that is not there yet.
    ///
    /// A page that stands still but answers slowly, as every page does on a
    /// busy device, gets until `slowest` to show it.
    private func waitForQuiet(
        maximum: Duration = .seconds(4),
        slowest: Duration = .seconds(20),
        signature currentSignature: () async -> String
    ) async -> Bool {
        let clock = ContinuousClock()
        let start = clock.now
        var previous = ""
        var stableSamples = 0
        var isChanging = false
        while clock.now < start.advanced(by: isChanging ? maximum : slowest) {
            let signature = await currentSignature()
            isChanging = signature.isEmpty || (!previous.isEmpty && signature != previous)
            if !isChanging, !previous.isEmpty {
                stableSamples += 1
                if stableSamples >= 3 {
                    return true
                }
            } else {
                previous = signature
                stableSamples = 0
            }
            guard await pause(for: .milliseconds(350)) else { return false }
        }
        return false
    }

    /// Waits between two looks at the page. Returns false if the save was
    /// cancelled, when a wait ends at once and there is no use in looking on.
    private func pause(for duration: Duration) async -> Bool {
        (try? await Task.sleep(for: duration)) != nil
    }

    private func javascriptString(_ source: String) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(source) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: result as? String)
                }
            }
        }
    }

    private func javascriptVoid(_ source: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            webView.evaluateJavaScript(source) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}

/// Failures while loading a page for capture.
///
/// These reach the user directly — the add-URL sheet and the failed-import
/// banner both show `localizedDescription`. Without `LocalizedError` the
/// default description is raw Swift internals ("The operation couldn't be
/// completed. (StowerFeature.(unknown context at $10686a9c4)
/// .CaptureNavigationError error 1.)"), which tells nobody anything.
private enum CaptureNavigationError: Error, LocalizedError, ConnectivityFailureReporting {
    case timeout
    case navigationFailed(Error)
    case loadRejected

    var isConnectivityFailure: Bool {
        guard case .navigationFailed(let underlying) = self else { return false }
        return StowerFeature.isConnectivityFailure(underlying)
    }

    var errorDescription: String? {
        switch self {
        case .timeout:
            return "The page took too long to load. It may be very large, very slow, or blocking automated readers."
        case .navigationFailed(let underlying):
            return "The page couldn't be loaded: \(underlying.localizedDescription)"
        case .loadRejected:
            return "The page refused to load. It may require a login or block automated readers."
        }
    }
}

@MainActor
private final class CaptureNavigationDelegate: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?

    /// The video the page tried to go to. Links in newsletters and short
    /// links reach one through a page of their own.
    private(set) var videoLink: VideoLinkError?

    func load(timeout: Duration, action: () -> WKNavigation?) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard action() != nil else {
                    finish(.failure(CaptureNavigationError.loadRejected))
                    return
                }
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.finish(.failure(CaptureNavigationError.timeout))
                }
            }
        } onCancel: {
            Task { await self.finish(.failure(CancellationError())) }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        // Neither a check nor a refusal is the article. Saved as one, it
        // would take the place of a copy the library already has.
        let response = navigationResponse.response
        guard navigationResponse.isForMainFrame, SiteCheck.isCheck(response) || SiteCheck.isRefusal(response)
        else { return .allow }
        finish(.failure(SiteVerificationRequiredError()))
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: Error) {
        fail(error)
    }

    private func fail(_ error: Error) {
        // A load is cancelled when another replaces it. The one being waited
        // for is the other one, and it reports for itself.
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        finish(.failure(CaptureNavigationError.navigationFailed(error)))
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased(),
              ["http", "https", "about", "data", "blob"].contains(scheme)
        else {
            return .cancel
        }
        // Redirects come through here too, so the video's page is never
        // loaded.
        if navigationAction.targetFrame?.isMainFrame == true,
           let link = VideoLinkError(navigationAction.request.url) {
            videoLink = link
            finish(.failure(link))
            return .cancel
        }
        return .allow
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation.resume(with: result)
    }
}

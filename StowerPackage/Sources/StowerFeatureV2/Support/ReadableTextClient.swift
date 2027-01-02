import Dependencies
import Foundation
import StowerData
import SwiftSoup

/// Fetches an article's text with one plain request, without rendering the
/// page.
///
/// A full capture loads the page in WebKit, waits for it to settle and for
/// its images, and archives it twice; that is many seconds on a good day.
/// The words are usually in the HTML the server sends, so they can be on
/// screen long before the capture is done. The capture still runs and
/// replaces what this produced.
public struct ReadableTextClient: Sendable {
    /// Returns nil when the URL is not an article this can read by itself:
    /// not HTML, an error page, or a page whose text only exists after its
    /// scripts run. Those wait for the capture as before.
    public var fetch: @Sendable (URL) async throws -> IngestionResult?

    public init(fetch: @escaping @Sendable (URL) async throws -> IngestionResult?) {
        self.fetch = fetch
    }

    /// Below this much text the page is more likely a consent wall, a
    /// "please enable JavaScript" shell or a teaser than the article.
    static let minimumTextLength = 500

    /// Pages larger than this are left to the capture.
    static let maximumHTMLBytes = 8_000_000

    public static let live = ReadableTextClient { url in
        // Video pages have no article text; their own ingestion is quick.
        guard YouTubeURLDetector.match(url) == nil else { return nil }

        // A link shared from another app may have had its page fetched then
        // and there. That copy is on disk: no request, and no connection
        // needed.
        @Dependency(\.date.now)
        var now
        if let container = StagedPageStore.liveContainer,
           let staged = StagedPageStore.take(for: url, in: container, now: now) {
            return try await readableText(staged: staged, sourceURL: url)
        }

        guard let page = try await ArticlePageRequest.page(
            at: url,
            session: networkSession(),
            timeout: 15,
            maximumBytes: maximumHTMLBytes
        ) else { return nil }
        return try await readableText(staged: page, sourceURL: url)
    }

    /// The article in a page fetched as is, now or by the share extension
    /// when its link was shared.
    static func readableText(staged: StagedPageStore.Page, sourceURL: URL) async throws -> IngestionResult? {
        // The link looked like any other and led to a video.
        guard YouTubeURLDetector.match(staged.finalURL) == nil else { return nil }
        guard let html = decodeHTML(staged.html, declaredEncoding: staged.textEncodingName) else { return nil }
        return try await readableText(html: html, sourceURL: sourceURL, finalURL: staged.finalURL)
    }

    /// Runs the capture's own extraction over HTML that was never rendered.
    static func readableText(html: String, sourceURL: URL, finalURL: URL) async throws -> IngestionResult? {
        let page = try SwiftSoup.parse(html)
        // The rest of a members-only article, most likely.
        guard try !MembersOnlyWall.hidesParagraphs(page) else { return nil }
        let extraction: RenderedArticleExtraction
        do {
            extraction = try RenderedArticleExtractor.extract(
                renderedHTML: try promotingDeferredImages(html, baseURL: finalURL),
                sourceURL: finalURL,
                // The title the capture will give it, so it does not change
                // when the capture lands.
                readability: MozillaReadabilityResult(title: ReadabilityTitle.title(in: page))
            )
        } catch URLIngestionError.noExtractableContent {
            return nil
        }
        guard extraction.plainText.count >= minimumTextLength else { return nil }

        var result = try await extraction.indexedResult(sourceURL: sourceURL, finalURL: finalURL)
        guard !result.document.blocks.isEmpty else { return nil }
        // Always the reader's own rendering of the text: no archive exists
        // yet for the original page to be shown from.
        result.renderFormat = .structuredV1
        result.sourceHTML = ""
        result.processingError = nil
        return result
    }

    /// Lazy loaders keep the real image address in a data attribute until
    /// the image scrolls into view. Nothing scrolls here, so copy it across;
    /// the capture does the same in the page itself.
    static func promotingDeferredImages(_ html: String, baseURL: URL) throws -> String {
        let document = try SwiftSoup.parse(html, baseURL.absoluteString)
        var changed = false
        for image in try document.select("img").array() {
            let current = try image.attr("src")
            // A small stand-in is one of the sizes the real picture has.
            if !current.isEmpty, !image.hasAttr("srcset"),
               try image.attr("data-srcset").split(whereSeparator: { $0.isWhitespace || $0 == "," }).contains(current[...]),
               let best = bestSourceFromSrcSet(image) {
                try image.attr("src", best)
                changed = true
                continue
            }
            guard current.isEmpty || current.hasPrefix("data:") else { continue }
            // Some images are listed only by size.
            let listed = try image.attr("srcset").split(whereSeparator: \.isWhitespace).first
            let deferred = try ["data-src", "data-lazy-src", "data-original", "data-lazy", "data-url"]
                .lazy
                .map { try image.attr($0) }
                .first { !$0.isEmpty }
                ?? listed?.trimmingCharacters(in: CharacterSet(charactersIn: ","))
            guard let deferred, !deferred.isEmpty else { continue }
            try image.attr("src", deferred)
            changed = true
        }
        return changed ? try document.outerHtml() : html
    }

    /// Decodes with the charset the response or the page declares, falling
    /// back to UTF-8 and then Latin-1, which accepts any bytes.
    static func decodeHTML(_ data: Data, declaredEncoding: String?) -> String? {
        let declared = declaredEncoding ?? metaCharset(in: data)
        if let declared {
            let encoding = CFStringConvertIANACharSetNameToEncoding(declared as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let html = String(
                   data: data,
                   encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
               ) {
                return html
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// The charset named in the first part of the document, as in
    /// `<meta charset="windows-1252">` or a `Content-Type` meta tag.
    private static func metaCharset(in data: Data) -> String? {
        guard let head = String(data: data.prefix(2048), encoding: .isoLatin1),
              let match = head.firstMatch(of: /charset\s*=\s*["']?([A-Za-z0-9_\-]+)/)
        else { return nil }
        return String(match.1)
    }
}

extension RenderedArticleExtraction {
    /// The reader document and library metadata for this extraction.
    ///
    /// Shared by the capture and the text-first fetch so an article saved
    /// one way and then the other carries the same canonical URL, and with
    /// it the same item ID.
    func indexedResult(sourceURL: URL, finalURL: URL) async throws -> IngestionResult {
        var indexed = try await ExtractionPipelineClient.live.extract(readerHTML, finalURL)
        indexed.title = title
        indexed.sourceURL = sourceURL.absoluteString
        indexed.canonicalURL = canonicalURL ?? finalURL.absoluteString
        indexed.author = author
        indexed.publishedAt = publishedAt
        indexed.siteName = siteName
        indexed.heroImageURL = heroImageURL
        indexed.plainText = plainText
        indexed.excerpt = standfirst ?? String(plainText.prefix(220))
        indexed.readingTimeMinutes = estimateReadingTime(text: plainText)
        indexed.hasRichMedia = indexed.hasRichMedia || isInteractive
        indexed.renderFormat = isInteractive ? .webView : .structuredV1
        return indexed
    }
}

private enum ReadableTextClientKey: DependencyKey {
    static var liveValue: ReadableTextClient { .live }
    static var testValue: ReadableTextClient {
        ReadableTextClient { _ in nil }
    }
}

extension DependencyValues {
    public var readableTextClient: ReadableTextClient {
        get { self[ReadableTextClientKey.self] }
        set { self[ReadableTextClientKey.self] = newValue }
    }
}

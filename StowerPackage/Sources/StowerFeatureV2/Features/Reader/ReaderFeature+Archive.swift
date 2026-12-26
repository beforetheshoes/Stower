import ComposableArchitecture
import Foundation

extension ReaderFeature {
    /// Triggers asset archiving if the article is a webView format but has no local archive.
    /// Called on initial load — only fires for articles ingested as `.webView` to avoid
    /// wastefully downloading assets for articles the user reads in structured view.
    /// For manual switches to web view, `archiveForWebView` is called directly.
    func archiveIfNeeded(item: SavedItem?, sourceHTML: String?) -> EffectOf<Self> {
        guard let item, item.renderFormat == .webView, item.captureVersion == 0,
              let html = sourceHTML, !html.isEmpty,
              !AssetArchiver.archiveExists(for: item.id),
              let source = item.sourceURL,
              let baseURL = URL(string: source) else {
            return .none
        }
        let itemID = item.id
        return .run { _ in
            await AssetArchiver.archiveAssets(
                html: html,
                baseURL: baseURL,
                itemID: itemID
            )
        }
    }

    /// Archives assets for any article the user manually switches to web view,
    /// regardless of its original `renderFormat`. Unlike `archiveIfNeeded`
    /// (which only fires for `.webView`-ingested articles on load), this has
    /// no format gate — so SVG-rich or interactive pages that were ingested as
    /// `.structuredV1` still get their CSS/JS/images downloaded once the user
    /// flips the switch. No-ops if an archive already exists, or if the page
    /// itself was saved with the article: Original View shows that, and what
    /// this fetches, the page's ads among it, would never be used.
    func archiveForWebView(item: SavedItem?, sourceHTML: String?) -> EffectOf<Self> {
        guard let item, item.captureVersion == 0,
              let html = sourceHTML, !html.isEmpty,
              !AssetArchiver.archiveExists(for: item.id),
              let source = item.sourceURL,
              let baseURL = URL(string: source) else {
            return .none
        }
        let itemID = item.id
        return .run { _ in
            await AssetArchiver.archiveAssets(
                html: html,
                baseURL: baseURL,
                itemID: itemID
            )
        }
    }
}

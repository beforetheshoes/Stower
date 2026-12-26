import ComposableArchitecture
import Foundation
import StowerData

// Which of its two views an article that was saved as interactive opens in.
extension ReaderFeature.State {
    /// True while it is not known yet which view an article that was
    /// saved as interactive opens in. Showing one and then the other
    /// would take away the page someone had begun to read.
    var isChoosingFormat: Bool {
        guard let item, renderModeOverride == nil else { return false }
        return !isFormatChecked && item.renderFormat == .webView && item.captureVersion > 0
    }

    /// Keeps an article that is open in Reader View there, whatever its
    /// finished copy turns out to be. Original View is in the menu.
    mutating func replaceItem(with newItem: SavedItem) {
        if let item, item.renderFormat != .webView, newItem.renderFormat == .webView, renderModeOverride == nil {
            renderModeOverride = .structuredV1
        }
        item = newItem
    }

    /// Takes a refreshed article and lets go of what is on screen: that is
    /// from before the refresh, and `load` keeps what it finds.
    mutating func showRefreshed(_ newItem: SavedItem) {
        replaceItem(with: newItem)
        if newItem.captureVersion == 0, newItem.renderFormat != .webView {
            // It has no original page any more.
            renderModeOverride = nil
        }
        document = nil
        contents = []
        sourceHTML = nil
    }
}

extension ReaderFeature {
    /// Finds out how an article that was saved as interactive opens: in the
    /// view chosen for its site, or else by judging the saved page again.
    /// The rules it was saved by took the ads around it for a part of it.
    func chooseFormat(_ state: State) -> EffectOf<Self> {
        let host = state.item?.sourceURL.flatMap(URL.init(string:))?.host
        let preferenceClient = self.readerDisplayPreferenceClient
        let repository = self.repository
        return .run { [id = state.itemID, html = state.sourceHTML, document = state.document] send in
            if let host, let choice = await preferenceClient.load(host) {
                await send(.displayPreferenceLoaded(choice))
                return
            }
            guard let html, let document,
                  try await !RenderedArticleExtractor.isInteractive(savedPage: html, document: document)
            else {
                await send(.formatChecked(isInteractive: true))
                return
            }
            // Judged again on the next opening if it cannot be written now.
            try? await repository.saveRenderFormat(id, .structuredV1)
            await send(.formatChecked(isInteractive: false))
        } catch: { _, send in
            await send(.formatChecked(isInteractive: true))
        }
    }
}

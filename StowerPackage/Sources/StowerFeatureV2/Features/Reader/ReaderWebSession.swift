import CoreGraphics
import Observation

/// Owns reader controls that should remain stable across transient SwiftUI updates.
///
/// The live `WebPage` deliberately does not live here. A `WebPage` can be bound
/// to only one native `WebView`, while a shared reader session can briefly be
/// observed by more than one SwiftUI view during navigation transitions.
@MainActor
@Observable
public final class ReaderWebSession {
    var isAIPanelPresented = false
    var isAppearancePanelPresented = false
    var isFindNavigatorPresented = false
    var isListenPanelPresented = false
    var isPDFViewerPresented = false
    /// How tall the notice above the article is, which the page leaves free.
    var noticeHeight: CGFloat = 0
    /// How far the page has carried the notice out of sight. Kept here, and
    /// not in the screen, so that scrolling only redraws the notice.
    private(set) var noticeOffset: CGFloat = 0

    public init() {}

    func pageScrolled(to offset: CGFloat) {
        let newOffset = min(max(0, offset), noticeHeight)
        if newOffset != noticeOffset { noticeOffset = newOffset }
    }

    func reset() {
        isAIPanelPresented = false
        isAppearancePanelPresented = false
        isFindNavigatorPresented = false
        isListenPanelPresented = false
        isPDFViewerPresented = false
    }
}

import ComposableArchitecture
import SwiftUI

extension ReaderScreen {
    @ViewBuilder var listenToolbarButton: some View {
        let isActive = store.speech.isSpeaking && !store.speech.isPaused
        Button {
            session.isListenPanelPresented.toggle()
        } label: {
            Label("Listen", systemImage: listenButtonSymbol)
        }
        // No explicit buttonStyle — the toolbar already renders items as
        // Liquid Glass automatically on iOS 26 / macOS 26. Adding
        // `.buttonStyle(.glass)` with a forced tint on top rendered as a
        // solid filled capsule, which is the opposite of what we want.
        // The active-state tint only kicks in while speech is running so
        // the symbol shifts to the secondary accent; otherwise the button
        // inherits the window's `palette.primary` tint naturally.
        .tint(isActive ? palette.secondary : nil)
        .popover(isPresented: $session.isListenPanelPresented, arrowEdge: .top) {
            listenPanelContent
                .frame(width: 320)
                .padding(16)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var listenButtonSymbol: String {
        if store.speech.isSpeaking {
            return store.speech.isPaused ? "speaker.slash" : "speaker.wave.2.fill"
        }
        return "speaker.wave.2"
    }

    @ViewBuilder var listenPanelContent: some View {
        // Start from block-level speech output (one unit per paragraph /
        // heading / list / etc.) and then expand each block into
        // sentence-level units so the Listen skip buttons move by
        // sentence instead of by paragraph. Sentences inherit their
        // parent block's `index` (for scroll / highlight) but get a
        // fresh monotonic `sequence` the feature uses for skip
        // filtering.
        let blockLevel = ReaderSpeechTextBuilder.speechBlocks(
            item: store.item,
            document: store.document
        )
        let speechBlocks = ReaderSpeechTextBuilder.sentenceSplit(blockLevel)
        ReaderListenControls(
            speech: store.speech,
            speechBlocks: speechBlocks,
            onListen: {
                store.send(.speech(.listenTapped(blocks: speechBlocks, title: store.item?.title ?? "")))
                // Out of the way of the text. The controls are over the page.
                session.isListenPanelPresented = false
            },
            onPause: { store.send(.speech(.pauseTapped)) },
            onResume: { store.send(.speech(.resumeTapped)) },
            onStop: { store.send(.speech(.stopTapped)) },
            onSkipBackward: { store.send(.speech(.skipBackwardTapped)) },
            onSkipForward: { store.send(.speech(.skipForwardTapped)) },
            onRateChanged: { store.send(.speech(.rateChanged($0))) },
            onVoiceChanged: { store.send(.speech(.voiceChanged($0))) }
        )
    }

    /// The controls that stay on screen while the article is read aloud, and
    /// what went wrong when that ended it.
    @ViewBuilder var listenBar: some View {
        let isShown = store.speech.isSpeaking
            || (store.speech.errorMessage != nil && !session.isListenPanelPresented)
        ZStack {
            if isShown {
                ReaderListenBar(store: store.scope(\.speech, action: \.speech))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        // The button over the controls comes and goes. Only
                        // the controls themselves count.
                        if store.speech.isFollowing { session.listenBarHeight = height }
                    }
                    .onDisappear { session.listenBarHeight = 0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.3), value: isShown)
    }

    /// What the page highlights and follows.
    var spokenPassage: ReaderSpokenPassage? {
        guard store.speech.isSpeaking, let current = store.speech.currentSequence else { return nil }
        var insets = store.effectiveRenderFormat == .webView ? ReaderInsets.zero : readerInsets
        insets.bottom += session.listenBarHeight
        return ReaderSpokenPassage(
            passages: store.speech.currentBlocks,
            current: current,
            followRequest: store.speech.followRequest,
            insets: insets,
            isDark: palette.isDark
        )
    }
}

import ComposableArchitecture
import SwiftUI
import WebKit

/// Shows one image of an article by itself, to be zoomed and moved around.
@Reducer
public struct ReaderImageFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        public var image: ReaderImage

        public init(image: ReaderImage) {
            self.image = image
        }
    }

    public enum Action: Equatable {
        case closeButtonTapped
        case swipedDown
    }

    @Dependency(\.dismiss)
    var dismiss

    public var body: some ReducerOf<Self> {
        Reduce { _, action in
            switch action {
            case .closeButtonTapped, .swipedDown:
                return .run { [dismiss] _ in await dismiss() }
            }
        }
    }
}

struct ReaderImageScreen: View {
    let store: StoreOf<ReaderImageFeature>
    let appearance: ReaderAppearanceSettings
    @State private var page: WebPage?
    /// The picture itself, until the page has drawn it. A new page takes a
    /// second to do so, and a tap is to be answered at once.
    @State private var preview: CGImage?
    @State private var isDrawn = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // Drawings and transparent images are made to be seen on the page.
            appearance.backgroundColor
                .ignoresSafeArea()
            if let preview, !isDrawn {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
            }
            if let page {
                WebView(page)
                    .webViewContentBackground(.hidden)
                    .webViewMagnificationGestures(.enabled)
                    .webViewBackForwardNavigationGestures(.disabled)
                    .ignoresSafeArea()
                    // Until it is drawn, the page does not answer to touches.
                    .accessibilityHidden(!isDrawn)
                    .accessibilityIdentifier("Enlarged Image")
            }
            Button("Close", systemImage: "xmark") { store.send(.closeButtonTapped) }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("Close Image")
                .padding()
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 1100, maxWidth: .infinity, minHeight: 480, idealHeight: 800, maxHeight: .infinity)
        .presentationSizing(.fitted)
        #endif
        .task { await task() }
    }

    private func task() async {
        guard page == nil else { return }
        let newPage = ReaderImagePage.make(for: store.image) { isDrawn = true } onSwipeDown: { store.send(.swipedDown) }
        _ = newPage.load(html: ReaderImagePage.html(for: store.image, appearance: appearance), baseURL: URL(string: "about:blank")!)
        page = newPage
        preview = await store.image.preview()
    }
}

extension View {
    /// Presents the image the reader tapped: over everything on an iPhone or
    /// iPad, and over the window on a Mac.
    func readerImage(
        _ item: Binding<StoreOf<ReaderImageFeature>?>,
        appearance: ReaderAppearanceSettings
    ) -> some View {
        #if os(iOS)
        fullScreenCover(item: item) { ReaderImageScreen(store: $0, appearance: appearance) }
        #else
        sheet(item: item) { ReaderImageScreen(store: $0, appearance: appearance) }
        #endif
    }
}

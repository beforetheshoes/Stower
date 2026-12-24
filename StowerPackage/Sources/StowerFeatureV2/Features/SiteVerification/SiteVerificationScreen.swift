import ComposableArchitecture
import SwiftUI
import WebKit

struct SiteVerificationScreen: View {
    let store: StoreOf<SiteVerificationFeature>

    @Environment(\.flexokiPalette)
    private var palette

    var body: some View {
        VStack(spacing: 0) {
            Text(
                store.isRefused
                    ? "The site isn’t showing the article. If it lets you in from this page, Stower saves it then."
                    : "Complete the site’s check. Stower saves the article as soon as you’re let in."
            )
                .font(.callout)
                .foregroundStyle(palette.tx2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(store.url.host() ?? "Verify")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .frame(minWidth: 520, idealWidth: 760, minHeight: 480, idealHeight: 640)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { store.send(.cancelTapped) }
            }
        }
        .interactiveDismissDisabled(store.phase == .saving)
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .checking:
            SiteVerificationWebView(url: store.url) { event, page in
                switch event {
                case .passed:
                    store.send(.pagePassed(page))
                case .refused:
                    store.send(.pageRefused)
                case .failed(let message):
                    store.send(.pageFailed(message))
                }
            }
            .id(store.attempt)
        case .saving:
            ProgressView("Saving article…")
                .accessibilityIdentifier("siteVerificationSaving")
        case .failed(let message):
            VStack(spacing: 12) {
                CopyableText(text: message, font: .callout)
                Button("Try Again") { store.send(.tryAgainTapped) }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }
}

/// Hosts the page. The web view sits inside a plain container, so that the
/// capture can take it out and lay it out at a size of its own.
@MainActor
private struct SiteVerificationWebView {
    let url: URL
    let onEvent: (SiteVerificationPage.Event, SiteVerificationPage) -> Void

    func makeCoordinator() -> SiteVerificationPage {
        SiteVerificationPage(url: url)
    }

    private func start(_ page: SiteVerificationPage) {
        page.onEvent = { [weak page] event in
            guard let page else { return }
            onEvent(event, page)
        }
        page.load()
    }
}

#if os(iOS)
private typealias PlatformView = UIView
#else
private typealias PlatformView = NSView
#endif

/// The container has no size yet when the page is added to it, so the page
/// follows its edges rather than a starting frame.
@MainActor
private func pin(_ view: PlatformView, to container: PlatformView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        view.topAnchor.constraint(equalTo: container.topAnchor),
        view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
}

#if os(iOS)
extension SiteVerificationWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.addSubview(context.coordinator.webView)
        pin(context.coordinator.webView, to: container)
        start(context.coordinator)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#else
extension SiteVerificationWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.addSubview(context.coordinator.webView)
        pin(context.coordinator.webView, to: container)
        start(context.coordinator)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif

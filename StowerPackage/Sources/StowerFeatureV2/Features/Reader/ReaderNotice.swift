import ComposableArchitecture
import StowerData
import SwiftUI

/// What an article that could not be saved whole is missing.
public struct ReaderNotice: Equatable, Sendable {
    public var message: String
    /// Whether it was closed. It is then only in the reader's menu.
    public var isDismissed: Bool

    public init(message: String, isDismissed: Bool = false) {
        self.message = message
        self.isDismissed = isDismissed
    }

    static func message(for item: SavedItem) -> String {
        let warnings = ArticleCapturePackage.metadata(for: item.id)?.warnings ?? []
        guard warnings.isEmpty else { return warnings.joined(separator: " ") }
        // No package at all: the text was saved but the capture failed.
        return item.processingError ?? "Some article media could not be saved for offline use."
    }
}

extension ReaderFeature {
    /// Looks up what the article is missing and whether that was closed here
    /// before. The notice waits for both, so that one closed for good does
    /// not show for a moment on every opening.
    func loadNotice(_ state: inout State) -> EffectOf<Self> {
        guard let item = state.item, item.processingState == .partial else {
            state.notice = nil
            return .cancel(id: CancelID.notice)
        }
        let repository = self.repository
        return .run { send in
            let message = ReaderNotice.message(for: item)
            var isDismissed = false
            await reportingErrors {
                isDismissed = try await repository.dismissedNotice(item.id) == message
            }
            await send(.noticeLoaded(ReaderNotice(message: message, isDismissed: isDismissed)))
        }
        .cancellable(id: CancelID.notice, cancelInFlight: true)
    }

    func saveDismissal(of notice: ReaderNotice, itemID: UUID) -> EffectOf<Self> {
        let repository = self.repository
        return .run { _ in
            await reportingErrors { try await repository.dismissNotice(itemID, notice.message) }
        }
    }
}

extension AlertState where Action == ReaderFeature.Action.Alert {
    static func incompleteArticle(_ notice: ReaderNotice) -> Self {
        AlertState {
            TextState("This Article Is Incomplete")
        } actions: {
            ButtonState(action: .refreshButtonTapped) {
                TextState("Refresh")
            }
            ButtonState(role: .cancel) {
                TextState("Close")
            }
        } message: {
            TextState(notice.message)
        }
    }
}

/// The notice at the top of an incomplete article. It lies over space the
/// page leaves free for it and scrolls away with the page.
struct ReaderNoticeView: View {
    let message: String
    let appearance: ReaderAppearanceSettings
    let session: ReaderWebSession
    let onDismiss: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        card
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                session.noticeHeight = newHeight
            }
            .offset(y: -session.noticeOffset)
            // Slides out under the edge it rests against.
            .clipped()
            .allowsHitTesting(!isScrolledAway)
            .accessibilityHidden(isScrolledAway)
    }

    private var isScrolledAway: Bool {
        session.noticeHeight > 0 && session.noticeOffset >= session.noticeHeight
    }

    private var card: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(appearance.palette.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .foregroundStyle(appearance.secondaryTextColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    Button("Refresh", action: onRefresh)
                        .buttonStyle(.borderless)
                        .fontWeight(.semibold)
                    CopyButton(text: message, style: .compact)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Close", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(appearance.secondaryTextColor)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                // The target is larger than the row it stands in.
                .padding(-12)
                .help("Close this notice for good")
                .accessibilityIdentifier("reader.notice.close")
        }
        .font(.footnote)
        .padding(12)
        .background(appearance.palette.warning.opacity(0.12), in: .rect(cornerRadius: 12))
        .frame(maxWidth: appearance.lineWidth)
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }
}

import ComposableArchitecture
import StowerData
import SwiftUI

/// The article's point and its takeaways. A takeaway whose passage was found
/// is a button that goes there.
struct ReaderBriefView: View {
    let store: StoreOf<ReaderBriefFeature>
    /// False for the original page, whose passages cannot be scrolled to.
    let canScrollToPassages: Bool
    let onScroll: () -> Void

    @Environment(\.flexokiPalette)
    private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let shown = store.shown {
                ScrollView {
                    briefText(shown)
                }
                .frame(maxHeight: .infinity)
                footer(shown)
            } else if store.isMaking {
                ProgressView {
                    Text(progressText)
                        .font(.caption)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Button {
                    store.send(.makeButtonTapped)
                } label: {
                    Label("Generate summary", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Text("Made on this device. Nothing is sent anywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let message = store.errorMessage {
                CopyableText(text: message, textColor: palette.error)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { store.send(.appeared) }
    }

    private func briefText(_ shown: ReaderBriefFeature.State.Shown) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(shown.brief.point)
                .font(.headline)
                .textSelection(.enabled)
                .accessibilityIdentifier("brief.point")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(shown.brief.takeaways.enumerated()), id: \.offset) { index, takeaway in
                    takeawayRow(takeaway, blockIndex: shown.blockIndexes[index])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func takeawayRow(_ takeaway: String, blockIndex: Int?) -> some View {
        if canScrollToPassages, let blockIndex {
            Button {
                store.send(.takeawayTapped(blockIndex: blockIndex))
                onScroll()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    bullet
                    Text(takeaway)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        .font(.caption)
                        .foregroundStyle(palette.primary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Goes to this part of the article")
            .contextMenu {
                Button("Copy") { ClipboardSupport.copy(takeaway) }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                bullet
                Text(takeaway)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var bullet: some View {
        Text(verbatim: "•")
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    private func footer(_ shown: ReaderBriefFeature.State.Shown) -> some View {
        HStack {
            if store.isMaking {
                ProgressView()
                    .controlSize(.small)
                Text(progressText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("On-device · \(shown.generatedAt, format: .relative(presentation: .named))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            CopyButton(text: shown.brief.copyText, style: .compact)
            Button("Regenerate", systemImage: "arrow.clockwise") {
                store.send(.makeButtonTapped)
            }
            .disabled(store.isMaking)
        }
    }

    private var progressText: String {
        switch store.progress {
        case let .readingPart(part, count):
            "Reading part \(part) of \(count)…"
        case .writing, nil:
            "Summarizing…"
        }
    }
}

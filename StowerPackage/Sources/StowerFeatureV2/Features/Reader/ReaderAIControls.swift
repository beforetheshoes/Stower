import ComposableArchitecture
import StowerData
import SwiftUI

/// Popover contents for the reader's AI tools. Two tabs via a segmented
/// `Picker`:
///
///   • **Summary** — the article's brief: its point and its takeaways.
///   • **Ask** — chat-style Q&A scoped to the current article. Ephemeral:
///     the transcript lives in reducer state and is cleared when the popover
///     is dismissed (via `cancelAll`) or the reader navigates away.
///
/// When Apple Intelligence isn't available on the device, the body is replaced
/// with a per-reason explanation instead of the tabs.
struct ReaderAIControls: View {
    @Bindable var store: StoreOf<ReaderAIFeature>
    let briefStore: StoreOf<ReaderBriefFeature>
    @Environment(\.flexokiPalette)
    private var palette
    let document: ReaderDocument?
    let plainText: String
    /// False for the original page, whose passages cannot be scrolled to.
    let canScrollToPassages: Bool
    /// A takeaway was tapped, and the reader is scrolling to its passage.
    let onScrollToPassage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
                .padding(16)
        }
    }

    // MARK: - Header

    @ViewBuilder private var header: some View {
        HStack {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
                .accessibilityLabel("AI")
            Picker("Mode", selection: $store.mode.sending(\.modeChanged)) {
                Text("Summary").tag(ReaderAIFeature.State.Mode.summary)
                Text("Ask").tag(ReaderAIFeature.State.Mode.ask)
            }
            .pickerStyle(.segmented)
            .disabled(store.availability != .available)
        }
        .padding(12)
    }

    // MARK: - Content routing

    @ViewBuilder private var content: some View {
        switch store.mode {
        case .summary:
            if store.availability == .available {
                ReaderBriefView(
                    store: briefStore,
                    canScrollToPassages: canScrollToPassages,
                    onScroll: onScrollToPassage
                )
            } else {
                availabilityCard(for: store.availability, features: "AI summaries")
            }
        case .ask:
            switch store.availability {
            case .available:
                askTab
            default:
                availabilityCard(for: store.availability, features: "Ask")
            }
        }
    }

    @ViewBuilder
    private func availabilityCard(
        for availability: ArticleAIClient.Availability,
        features: String
    ) -> some View {
        switch availability {
        case .available:
            EmptyView()
        case .appleIntelligenceNotEnabled:
            unavailableCard(
                title: "Apple Intelligence is off",
                message: "Turn on Apple Intelligence in Settings to use \(features)."
            )
        case .deviceNotEligible:
            unavailableCard(
                title: "Not supported",
                message: "This device doesn't support Apple Intelligence."
            )
        case .modelNotReady:
            unavailableCard(
                title: "Preparing model",
                message: "Apple Intelligence is still getting ready. Try again in a minute."
            )
        case .quotaLimitReached:
            unavailableCard(
                title: "AI temporarily unavailable",
                message: "Try again later."
            )
        case .other(let message):
            unavailableCard(
                title: "AI features unavailable",
                message: message
            )
        }
    }

    @ViewBuilder
    private func unavailableCard(title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            CopyableText(text: message, font: .subheadline)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Ask tab

    @ViewBuilder private var askTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.transcript.isEmpty && store.pendingAnswer.isEmpty && !store.isAnswering {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ask a question about this article.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Answers come from the article text only. The model will say so if the answer isn't in the article.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(store.transcript) { entry in
                            transcriptEntry(question: entry.question, answer: entry.answer, isPending: false)
                        }
                        if store.isAnswering {
                            transcriptEntry(
                                question: store.question.trimmingCharacters(in: .whitespacesAndNewlines),
                                answer: store.pendingAnswer,
                                isPending: true
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            if let error = store.askError {
                CopyableText(text: error, textColor: palette.error)
            }

            HStack(spacing: 8) {
                TextField(
                    "Ask about this article",
                    text: $store.question.sending(\.questionChanged),
                    axis: .vertical
                )
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .disabled(store.isAnswering)
                .onSubmit(submitQuestion)

                Button {
                    submitQuestion()
                } label: {
                    Image(systemName: "paperplane.fill")
                        .accessibilityLabel("Send")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isAnswering || store.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || plainText.isEmpty)
            }
        }
    }

    private func submitQuestion() {
        store.send(.askSubmitted(document: document, plainText: plainText))
    }

    @ViewBuilder
    private func transcriptEntry(question: String, answer: String, isPending: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !question.isEmpty {
                Text(question)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            if isPending && answer.isEmpty && store.isRetrieving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Searching the article…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if isPending && answer.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(answer)
                    .font(.subheadline)
                    .textSelection(.enabled)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // A context menu rather than a visible button: a Copy
                    // control on every bubble is noise in a scrolling
                    // transcript, and selection already works here.
                    .contextMenu {
                        Button("Copy") {
                            ClipboardSupport.copy(answer)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        // A filled card, not glass: this is content, and it sits inside a
        // panel that is already glass. Glass belongs to the navigation
        // layer, and glass on glass is muddy.
        .background(palette.bg2, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(palette.ui, lineWidth: 1)
        }
    }
}

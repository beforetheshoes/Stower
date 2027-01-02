import ComposableArchitecture
import SwiftUI

/// The controls for Listen, which float over the article for as long as it is
/// being read aloud. They stay when the toolbar is hidden.
struct ReaderListenBar: View {
    @Bindable var store: StoreOf<ReaderSpeechFeature>
    @Environment(\.flexokiPalette)
    private var palette

    var body: some View {
        VStack(spacing: 8) {
            if !store.isFollowing {
                Button("Back to Reading", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    store.send(.followTapped)
                }
                .buttonStyle(.glass)
                .transition(.opacity)
            }
            Group {
                if let message = store.errorMessage {
                    failure(message)
                } else {
                    VStack(spacing: 0) {
                        controls
                        if store.isPreparingVoice {
                            Text("Preparing the voice. The first time, this downloads about 100 MB.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 260)
                                .padding(.bottom, 6)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                // A tap between the buttons, or on one that is off, would go
                // through to the page and hide the toolbar.
                Color.clear
                    .contentShape(.rect(cornerRadius: 30))
                    .onTapGesture {}
                    .accessibilityHidden(true)
            }
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 30))
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.snappy(duration: 0.25), value: store.isFollowing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.listenBar")
    }

    private var controls: some View {
        HStack(spacing: 4) {
            button("Previous Sentence", systemImage: "backward.fill") {
                store.send(.skipBackwardTapped)
            }
            .disabled(!store.canSkipBackward)

            if store.isPreparingVoice {
                ProgressView()
                    .frame(width: 52, height: 44)
                    .accessibilityLabel("Preparing voice")
            } else {
                button(
                    store.isPaused ? "Resume" : "Pause",
                    systemImage: store.isPaused ? "play.fill" : "pause.fill",
                    font: .title
                ) {
                    store.send(store.isPaused ? .resumeTapped : .pauseTapped)
                }
                .contentTransition(.symbolEffect(.replace))
            }

            button("Next Sentence", systemImage: "forward.fill") {
                store.send(.skipForwardTapped)
            }
            .disabled(!store.canSkipForward)

            Menu {
                Picker("Speed", selection: $store.rate.sending(\.rateChanged)) {
                    ForEach(ReaderSpeechFeature.speeds, id: \.self) { speed in
                        Text("\(speed.formatted())×").tag(speed)
                    }
                }
                Picker("Voice", selection: $store.voiceID.sending(\.voiceChanged)) {
                    ForEach(ReaderSpeechVoice.allCases) { voice in
                        Text(voice.displayName).tag(voice.rawValue as String?)
                    }
                }
                .pickerStyle(.menu)
            } label: {
                label("Speed and Voice", systemImage: "gauge.with.dots.needle.50percent", font: .title3)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("Speed and Voice")

            button("Stop", systemImage: "xmark") {
                store.send(.stopTapped)
            }
        }
        .foregroundStyle(palette.tx)
    }

    private func failure(_ message: String) -> some View {
        HStack(spacing: 8) {
            CopyableText(text: message, font: .callout, textColor: palette.error)
                .padding(.leading, 12)
            button("Dismiss", systemImage: "xmark") {
                store.send(.errorDismissed)
            }
        }
        .frame(maxWidth: 400)
    }

    private func button(
        _ title: LocalizedStringKey,
        systemImage: String,
        font: Font = .title3,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            label(title, systemImage: systemImage, font: font)
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func label(_ title: LocalizedStringKey, systemImage: String, font: Font) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(font)
            .frame(width: 52, height: 44)
            .contentShape(.rect)
    }
}

#if os(macOS)
import AppKit
import Observation
import StowerData
import SwiftUI

/// The share extension's principal view controller on the Mac.
///
/// macOS shows it as a small sheet over the app that is sharing. What it does
/// matches the iPhone's: save, say so for a moment, and offer to open Stower.
final class ShareViewController: NSViewController {
    override func loadView() {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let model = ShareModel(providers: SharedItemLoader.providers(in: items)) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let hostingView = NSHostingView(rootView: ShareView(model: model))
        // The sheet keeps the size its view starts with, which would be zero.
        hostingView.setFrameSize(hostingView.fittingSize)
        view = hostingView
    }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case saving
        case saved(jobID: UUID)
        case savedButNotOpened
        case failed(String)
    }

    private(set) var phase = Phase.saving
    private(set) var wantsToOpen = false

    @ObservationIgnored private let providers: [NSItemProvider]
    @ObservationIgnored private let onFinish: () -> Void
    @ObservationIgnored private var hasFinished = false

    init(providers: [NSItemProvider], onFinish: @escaping () -> Void) {
        self.providers = providers
        self.onFinish = onFinish
    }

    func save() async {
        guard !providers.isEmpty else {
            await fail("Nothing to save.")
            return
        }
        let content: SharedContent
        do {
            content = try await SharedItemLoader.load(providers)
        } catch {
            await fail(error.localizedDescription)
            return
        }
        do {
            let jobID = try await ShareIngestionClient.enqueue(content)
            guard phase == .saving else { return }
            phase = .saved(jobID: jobID)
            if wantsToOpen {
                await open(jobID)
            } else {
                await finishUnlessOpening(after: .seconds(NSWorkspace.shared.isVoiceOverEnabled ? 15 : 2.5))
            }
        } catch {
            await fail("Couldn't save: \(error.localizedDescription)")
        }
    }

    /// An app can offer something it never delivers. Without this the sheet
    /// would stay up for good.
    func giveUpWhenStuck() async {
        try? await Task.sleep(for: .seconds(8))
        guard !Task.isCancelled else { return }
        await fail("Save timed out.")
    }

    func openButtonTapped() async {
        guard !wantsToOpen else { return }
        wantsToOpen = true
        if case .saved(let jobID) = phase {
            await open(jobID)
        }
    }

    func doneButtonTapped() {
        finish()
    }

    /// Opens the Stower this extension is inside. Asking for the link alone
    /// would leave the choice to macOS when there is another copy of the app.
    private func open(_ jobID: UUID) async {
        let app = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        do {
            guard let scheme = Bundle.main.object(forInfoDictionaryKey: "StowerURLScheme") as? String,
                  let link = SharedSaveLink(jobID: jobID).url(scheme: scheme)
            else { throw CocoaError(.featureUnsupported) }
            _ = try await NSWorkspace.shared.open(
                [link],
                withApplicationAt: app,
                configuration: NSWorkspace.OpenConfiguration()
            )
            finish()
        } catch {
            phase = .savedButNotOpened
            await finish(after: .seconds(2.5))
        }
    }

    private func fail(_ message: String) async {
        guard phase == .saving else { return }
        phase = .failed(message)
        await finish(after: .seconds(4))
    }

    private func finishUnlessOpening(after delay: Duration) async {
        try? await Task.sleep(for: delay)
        guard !wantsToOpen else { return }
        finish()
    }

    private func finish(after delay: Duration) async {
        try? await Task.sleep(for: delay)
        finish()
    }

    private func finish() {
        guard !hasFinished else { return }
        hasFinished = true
        onFinish()
    }
}

struct ShareView: View {
    let model: ShareModel

    var body: some View {
        VStack(spacing: 14) {
            icon
                .font(.system(size: 32, weight: .semibold))
                .frame(height: 40)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .minimumScaleFactor(0.8)
            buttons
        }
        .padding(20)
        // Room for the longest message, since the sheet does not grow.
        .frame(width: 280, height: 184)
        .task { await model.save() }
        .task { await model.giveUpWhenStuck() }
    }

    @ViewBuilder private var icon: some View {
        switch model.phase {
        case .saving:
            ProgressView()
                .controlSize(.small)
        case .saved, .savedButNotOpened:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
        }
    }

    private var message: String {
        switch model.phase {
        case .saving:
            "Saving to Stower…"
        case .saved:
            "Saved to Stower"
        case .savedButNotOpened:
            "Saved. Open Stower to read it."
        case .failed(let message):
            message
        }
    }

    private var canOpen: Bool {
        switch model.phase {
        case .saving, .saved:
            true
        case .savedButNotOpened, .failed:
            false
        }
    }

    private var buttons: some View {
        HStack {
            Button("Done") { model.doneButtonTapped() }
                .keyboardShortcut(.cancelAction)
                .disabled(model.phase == .saving)
            if canOpen {
                Button("Open in Stower") { Task { await model.openButtonTapped() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.wantsToOpen)
            }
        }
        .controlSize(.large)
    }
}
#endif

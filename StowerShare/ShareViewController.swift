#if os(iOS)
import Social
import StowerData
import UIKit

/// The share extension's principal view controller.
///
/// When the user taps "Save to Stower" in the system share sheet, iOS presents
/// this view controller and immediately calls `viewDidLoad`. The flow is:
///
/// 1. Show a loading state (background + spinner + "Saving to Stower…") so the
///    user gets instant feedback instead of a blank page.
/// 2. Read what was shared with `SharedItemLoader`.
/// 3. Bootstrap the shared app-group database on a background task and enqueue
///    an ingestion job so the main app processes the URL on next launch.
/// 4. Transition to a success or error state for a moment, then complete the
///    extension request so the sheet auto-dismisses.
///
/// "Open in Stower" is there from the start: tapped while the save is still
/// running, it opens the app as soon as the save is queued.
///
/// Previous versions called `completeRequest` immediately after kicking off a
/// 0.2s fade-in animation — the animation never finished and the user saw a
/// "blank page". The explicit hold time below fixes that.
final class ShareViewController: UIViewController {
    private enum Phase {
        case loading
        case success
        case failure(String)
    }

    private let containerView = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    private let openButton = UIButton(configuration: .borderedProminent())

    /// What makes room on the card for the button.
    private var buttonConstraints = [NSLayoutConstraint]()

    /// The queued save, once there is one to open.
    private var jobID: UUID?
    private var wantsToOpen = false
    private var hasCompleted = false
    private var loadTimeoutTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        configureUI()
        apply(phase: .loading)
        handleSharedContent()
        startLoadTimeout()
    }

    // MARK: - UI

    private func configureUI() {
        view.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.08, alpha: 1.0)
                : UIColor(white: 0.98, alpha: 1.0)
        }

        containerView.translatesAutoresizingMaskIntoConstraints = false
        containerView.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.14, alpha: 1.0)
                : .white
        }
        containerView.layer.cornerRadius = 14
        containerView.layer.cornerCurve = .continuous

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .systemBlue
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: 32, weight: .semibold
        )

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true

        containerView.addSubview(iconView)
        containerView.addSubview(titleLabel)
        containerView.addSubview(spinner)
        containerView.addSubview(openButton)
        view.addSubview(containerView)

        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.configuration?.title = "Open in Stower"
        openButton.configuration?.buttonSize = .large
        openButton.configuration?.cornerStyle = .capsule
        openButton.addAction(UIAction { [weak self] _ in self?.openTapped() }, for: .primaryActionTriggered)

        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped))
        dismissTap.delegate = self
        view.addGestureRecognizer(dismissTap)

        buttonConstraints = [
            openButton.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 18),
            openButton.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -20),
        ]

        NSLayoutConstraint.activate([
            containerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            containerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            containerView.widthAnchor.constraint(equalToConstant: 260),

            iconView.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 24),
            iconView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 40),
            iconView.heightAnchor.constraint(equalToConstant: 40),

            spinner.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -20),

            openButton.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 20),
            openButton.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -20),
        ] + buttonConstraints)
    }

    private func apply(phase: Phase) {
        switch phase {
        case .loading:
            iconView.image = nil
            iconView.isHidden = true
            spinner.startAnimating()
            titleLabel.text = "Saving to Stower…"
            titleLabel.textColor = .label
        case .success:
            spinner.stopAnimating()
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "checkmark.circle.fill")
            iconView.tintColor = .systemGreen
            titleLabel.text = "Saved to Stower"
            titleLabel.textColor = .label
        case .failure(let message):
            spinner.stopAnimating()
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "exclamationmark.triangle.fill")
            iconView.tintColor = .systemOrange
            titleLabel.text = message
            titleLabel.textColor = .label
            hideOpenButton()
        }
    }

    /// Takes the button away and closes the gap it leaves.
    private func hideOpenButton() {
        guard !openButton.isHidden else { return }
        openButton.isHidden = true
        NSLayoutConstraint.deactivate(buttonConstraints)
        titleLabel.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -24).isActive = true
    }

    // MARK: - Sharing flow

    private func handleSharedContent() {
        guard let extensionContext,
              let inputItems = extensionContext.inputItems as? [NSExtensionItem] else {
            finish(with: .failure("Nothing to save."))
            return
        }

        let providers = inputItems.flatMap { $0.attachments ?? [] }
        Task { [weak self] in
            do {
                let content = try await SharedItemLoader.load(providers)
                self?.enqueueOnBackground {
                    try await ShareIngestionClient.enqueue(content)
                }
            } catch {
                self?.reportFailureOnMain(error.localizedDescription)
            }
        }
    }

    /// Runs the database bootstrap + job enqueue on a detached task so the
    /// UI thread stays responsive while migrations run.
    private func enqueueOnBackground(
        _ work: @escaping @Sendable () async throws -> UUID
    ) {
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let jobID = try await work()
                await self?.reportSuccessOnMain(jobID)
            } catch {
                await self?.reportFailureOnMain("Couldn't save: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func reportSuccessOnMain(_ jobID: UUID) {
        loadTimeoutTask?.cancel()
        self.jobID = jobID
        apply(phase: .success)
        guard !wantsToOpen else {
            openStower()
            return
        }
        // Long enough to read and to reach the button, then out of the way.
        // Someone moving between controls one at a time needs longer.
        let isNavigatingByControl = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        DispatchQueue.main.asyncAfter(deadline: .now() + (isNavigatingByControl ? 15 : 2.5)) { [weak self] in
            guard let self, !self.wantsToOpen else { return }
            self.completeRequest()
        }
    }

    // MARK: - Opening Stower

    private func openTapped() {
        guard !wantsToOpen else { return }
        wantsToOpen = true
        openButton.isEnabled = false
        if jobID != nil { openStower() }
    }

    /// Tapping beside the card puts the sheet away without waiting.
    @objc private func backgroundTapped() {
        guard jobID != nil, !wantsToOpen else { return }
        completeRequest()
    }

    override func accessibilityPerformEscape() -> Bool {
        guard jobID != nil else { return false }
        completeRequest()
        return true
    }

    /// Opens the app at what was just shared, then ends the request.
    ///
    /// Through the scene, because `NSExtensionContext.open` works only in
    /// Today and iMessage extensions: from a share sheet it reports failure.
    /// Apple does not document a way for a share extension to open its app, so
    /// this may stop working in a later iOS. The article is saved regardless.
    private func openStower() {
        guard let jobID,
              let scheme = Bundle.main.object(forInfoDictionaryKey: "StowerURLScheme") as? String,
              let url = SharedSaveLink(jobID: jobID).url(scheme: scheme),
              let scene = view.window?.windowScene
        else {
            reportOpenFailure()
            return
        }
        scene.open(url, options: nil) { [weak self] didOpen in
            if didOpen {
                self?.completeRequest()
            } else {
                self?.reportOpenFailure()
            }
        }
    }

    private func reportOpenFailure() {
        hideOpenButton()
        titleLabel.text = "Saved. Open Stower to read it."
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.completeRequest()
        }
    }

    @MainActor
    private func reportFailureOnMain(_ message: String) {
        loadTimeoutTask?.cancel()
        apply(phase: .failure(message))
        // Hold failure state for longer so the user can actually read it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.completeRequest()
        }
    }

    // MARK: - Timeout + completion

    /// If `NSItemProvider.loadItem` never calls back (which happens when the
    /// host app offers a type we declared but actually can't deliver), the
    /// extension would otherwise stay on screen as a permanent blank page.
    /// This timeout guarantees the sheet either completes or shows an error
    /// within 8 seconds regardless of what the OS does.
    private func startLoadTimeout() {
        loadTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, !self.hasCompleted else { return }
                self.apply(phase: .failure("Save timed out."))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.completeRequest()
                }
            }
        }
    }

    private func completeRequest() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasCompleted else { return }
            self.hasCompleted = true
            self.loadTimeoutTask?.cancel()
            self.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }

    private func finish(with phase: Phase) {
        apply(phase: phase)
        let hold: TimeInterval
        switch phase {
        case .loading:
            hold = 0.0
        case .success:
            hold = 0.9
        case .failure:
            hold = 1.8
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
            self?.completeRequest()
        }
    }
}

extension ShareViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !containerView.bounds.contains(touch.location(in: containerView))
    }
}
#endif

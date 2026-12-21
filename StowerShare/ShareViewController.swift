import Social
import StowerData
import UIKit
import UniformTypeIdentifiers

/// The share extension's principal view controller.
///
/// When the user taps "Save to Stower" in the system share sheet, iOS presents
/// this view controller and immediately calls `viewDidLoad`. The flow is:
///
/// 1. Show a loading state (background + spinner + "Saving to Stower…") so the
///    user gets instant feedback instead of a blank page.
/// 2. Pull the shared URL or text off the main thread via `NSItemProvider`.
/// 3. Bootstrap the shared app-group database on a background task and enqueue
///    an ingestion job so the main app processes the URL on next launch.
/// 4. Transition to a success or error state for ~0.9 seconds, then complete
///    the extension request so the sheet auto-dismisses.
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
        view.addSubview(containerView)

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
            titleLabel.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -24),
        ])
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
        }
    }

    // MARK: - Sharing flow

    private func handleSharedContent() {
        guard let extensionContext,
              let inputItems = extensionContext.inputItems as? [NSExtensionItem] else {
            finish(with: .failure("Nothing to save."))
            return
        }

        for inputItem in inputItems {
            guard let attachments = inputItem.attachments else { continue }
            for attachment in attachments {
                // PDF must be checked BEFORE url/text — Safari-shared PDFs
                // often carry a companion URL attachment for the page where
                // the PDF was found, which would otherwise misroute into the
                // URL path and try to HTML-scrape an `about:blank` target.
                if attachment.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                    processPDFAttachment(attachment)
                    return
                }
                if attachment.hasItemConformingToTypeIdentifier(UTType.epub.identifier) {
                    processEPUBAttachment(attachment)
                    return
                }
                if attachment.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    processPotentialTextFileAttachment(attachment)
                    return
                }
                if attachment.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    processURLAttachment(attachment)
                    return
                }
                if attachment.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
                    processTextAttachment(attachment)
                    return
                }
            }
        }

        finish(with: .failure("No URL, text, markdown, PDF, or EPUB in the share."))
    }

    /// Share extensions have a ~120 MB memory ceiling. `loadItem` can return
    /// a fully-materialized `Data` blob (which blows the budget on anything
    /// larger than ~15 MB); `loadFileRepresentation` hands us a short-lived
    /// file URL instead. We copy that file into our own temp scratch before
    /// returning from the callback (the URL becomes invalid immediately
    /// after) and hand the scratch off to `ShareIngestionClient.enqueuePDF`,
    /// which copies again into the shared App Group container so the main
    /// app can find it when it drains the ingestion queue.
    private func processPDFAttachment(_ attachment: NSItemProvider) {
        attachment.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { [weak self] url, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Share load failed: \(error.localizedDescription)")
                }
                return
            }
            guard let url else {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Shared item isn't a PDF file.")
                }
                return
            }
            do {
                let scratch = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).pdf")
                try FileManager.default.copyItem(at: url, to: scratch)
                Task { @MainActor [weak self] in
                    self?.enqueueOnBackground {
                        defer { try? FileManager.default.removeItem(at: scratch) }
                        try await ShareIngestionClient.enqueuePDF(scratch)
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Couldn't copy PDF: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Same copy-before-returning handling as `processPDFAttachment`. The
    /// scratch copy keeps the shared file's name inside a UUID-named
    /// directory, because the name is the title fallback for books whose
    /// package document has no title.
    private func processEPUBAttachment(_ attachment: NSItemProvider) {
        let suggestedName = attachment.suggestedName
        attachment.loadFileRepresentation(forTypeIdentifier: UTType.epub.identifier) { [weak self] url, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Share load failed: \(error.localizedDescription)")
                }
                return
            }
            guard let url else {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Shared item isn't an EPUB file.")
                }
                return
            }
            do {
                let scratchDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
                var filename = url.lastPathComponent.isEmpty ? (suggestedName ?? "book") : url.lastPathComponent
                if !filename.lowercased().hasSuffix(".epub") {
                    filename += ".epub"
                }
                let scratch = scratchDir.appendingPathComponent(filename)
                try FileManager.default.copyItem(at: url, to: scratch)
                Task { @MainActor [weak self] in
                    self?.enqueueOnBackground {
                        defer { try? FileManager.default.removeItem(at: scratchDir) }
                        try await ShareIngestionClient.enqueueEPUB(scratch)
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Couldn't copy EPUB: \(error.localizedDescription)")
                }
            }
        }
    }

    private func processURLAttachment(_ attachment: NSItemProvider) {
        attachment.loadObject(ofClass: NSURL.self) { [weak self] object, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Share load failed: \(error.localizedDescription)")
                }
                return
            }
            guard let object = object as? NSURL else {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Shared item isn't a URL.")
                }
                return
            }
            let url = object as URL
            Task { @MainActor [weak self] in
                self?.enqueueOnBackground {
                    try await ShareIngestionClient.enqueueURL(url)
                    // The link is saved. Fetch its page too while the
                    // extension is still running, so the article is there to
                    // read the moment Stower is opened.
                    ShareIngestionClient.stagePageSoon(for: url)
                }
            }
        }
    }

    private func processPotentialTextFileAttachment(_ attachment: NSItemProvider) {
        attachment.loadFileRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier
        ) { [weak self] url, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Share load failed: \(error.localizedDescription)")
                }
                return
            }
            guard let url else {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Shared file isn't readable.")
                }
                return
            }
            guard let mode = TextImportDetector.importMode(for: url) else {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Unsupported shared file type.")
                }
                return
            }
            do {
                let data = try Data(contentsOf: url)
                let text = Self.decodedImportedText(from: data)
                let titleHint = TextImportDetector.normalizedTitleHint(from: url)
                Task { @MainActor [weak self] in
                    self?.enqueueOnBackground {
                        switch mode {
                        case .markdown:
                            try await ShareIngestionClient.enqueueMarkdown(text, titleHint: titleHint)
                        case .auto, .plainText:
                            try await ShareIngestionClient.enqueueText(text, titleHint: titleHint, mode: mode)
                        }
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Couldn't read shared text file: \(error.localizedDescription)")
                }
            }
        }
    }

    private func processTextAttachment(_ attachment: NSItemProvider) {
        attachment.loadObject(ofClass: NSString.self) { [weak self] object, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Share load failed: \(error.localizedDescription)")
                }
                return
            }
            guard let object = object as? NSString else {
                Task { @MainActor [weak self] in
                    self?.reportFailureOnMain("Shared item isn't text.")
                }
                return
            }
            let text = object as String
            Task { @MainActor [weak self] in
                self?.enqueueOnBackground {
                    switch SharedTextClassifier.classify(text) {
                    case .singleURL(let url):
                        try await ShareIngestionClient.enqueueURL(url)
                        ShareIngestionClient.stagePageSoon(for: url)
                    case .text(let payload):
                        try await ShareIngestionClient.enqueueText(
                            payload.content,
                            titleHint: payload.titleHint,
                            mode: payload.mode
                        )
                    }
                }
            }
        }
    }

    /// Runs the database bootstrap + job enqueue on a detached task so the
    /// UI thread stays responsive while migrations run.
    private func enqueueOnBackground(
        _ work: @escaping @Sendable () async throws -> Void
    ) {
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await work()
                await self?.reportSuccessOnMain()
            } catch {
                await self?.reportFailureOnMain("Couldn't save: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func reportSuccessOnMain() {
        loadTimeoutTask?.cancel()
        apply(phase: .success)
        // Hold the success state long enough to actually register visually,
        // then dismiss. 0.9s matches the system "toast" feel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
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

    nonisolated private static func decodedImportedText(from data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .utf16) {
            return text
        }
        if let text = String(data: data, encoding: .utf16LittleEndian) {
            return text
        }
        if let text = String(data: data, encoding: .utf16BigEndian) {
            return text
        }
        return String(bytes: data, encoding: .utf8) ?? ""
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

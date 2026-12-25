import SwiftUI

/// A save that is still being fetched, or waiting for the user to pass the
/// site's check, shown where the article will land.
struct LibraryPendingSaveRow: View {
    let save: PendingSave
    var onVerify: () -> Void = {}

    @Environment(\.flexokiPalette)
    private var palette

    var body: some View {
        if save.needsVerification {
            VStack(alignment: .leading, spacing: 9) {
                labels
                    .accessibilityElement(children: .combine)
                Button("Verify and Save", action: onVerify)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("verifyAndSaveButton")
            }
            .padding(.vertical, 3)
        } else {
            progressRow
        }
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.tx)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(status)
                .font(.subheadline)
                .foregroundStyle(palette.tx2)
                .lineLimit(save.needsVerification ? 2 : 1)
        }
    }

    private var progressRow: some View {
        HStack(alignment: .center, spacing: 12) {
            labels
            ProgressView()
                .controlSize(.small)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(status)")
        .accessibilityIdentifier("pendingSaveRow")
    }

    private var title: String {
        switch save.kind {
        case .url:
            FailedImport.displayURL(save.payload)
        case .pdf:
            // Imported files are staged under a generated name.
            "PDF"
        case .epub:
            "Book"
        default:
            "Website"
        }
    }

    private var status: String {
        if save.needsVerification {
            return "This site didn’t let Stower in. Open the page to save it."
        }
        // An article's text is fetched as soon as it is queued, whether or
        // not the queue has reached it, so a URL is never just waiting.
        if save.kind == .url {
            return "Saving…"
        } else if !save.isProcessing {
            return "Waiting to import…"
        } else {
            return "Importing…"
        }
    }
}

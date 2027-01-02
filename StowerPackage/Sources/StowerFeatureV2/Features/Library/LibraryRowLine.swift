import StowerData
import SwiftUI

/// The line under a row's details that says what the article is about.
enum LibraryRowLine: Equatable {
    /// Made on this device.
    case brief(String)
    /// The publisher's own.
    case standfirst(String)

    init?(item: SavedItem, note: LibraryRowNote?) {
        if let point = note?.point {
            self = .brief(point)
        } else if let standfirst = Self.standfirst(in: item.excerpt) {
            self = .standfirst(standfirst)
        } else {
            return nil
        }
    }

    var accessibilityText: String {
        switch self {
        case .brief(let text):
            "AI summary: \(text)"
        case .standfirst(let text):
            text
        }
    }

    /// A save without a standfirst has the first 220 characters of its text
    /// as its excerpt, give or take the spaces at the ends. Cut off in the
    /// middle of a sentence, that says less than the title does.
    private static func standfirst(in excerpt: String?) -> String? {
        let text = excerpt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty || (212...220).contains(text.count) ? nil : text
    }
}

/// The line as a row shows it. What the model wrote carries a small mark.
struct LibraryRowLineView: View {
    let line: LibraryRowLine

    @Environment(\.flexokiPalette)
    private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if case .brief = line {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            Text(text)
                .lineLimit(2)
        }
        .font(.subheadline)
        .foregroundStyle(palette.tx2)
    }

    private var text: String {
        switch line {
        case .brief(let text), .standfirst(let text):
            text
        }
    }
}

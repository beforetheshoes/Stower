import Foundation
import SwiftSoup

func extractTitle(document: Document, sourceURL: URL) throws -> String {
    let candidates: [String?] = [
        nonEmpty(try? document.select("meta[property=og:title]").first()?.attr("content")),
        nonEmpty(try? document.select("meta[name=twitter:title]").first()?.attr("content")),
        nonEmpty(try? document.title()),
        sourceURL.host,
        sourceURL.absoluteString,
    ]
    for candidate in candidates {
        if let candidate {
            return candidate
        }
    }
    return sourceURL.absoluteString
}

func plainTextFromBlocks(_ blocks: [ReaderBlock]) -> String {
    var parts = [String]()
    for block in blocks {
        switch block {
        case .paragraph(let inlines):
            parts.append(inlineText(inlines))
        case .heading(_, let inlines):
            parts.append(inlineText(inlines))
        case .list(_, let items):
            parts.append(items.map(inlineText).joined(separator: "\n"))
        case .blockquote(let inlines):
            parts.append(inlineText(inlines))
        case .code(_, let code):
            parts.append(code)
        case .figure(let media):
            if let caption = media.caption { parts.append(caption) }
        case .video(let media):
            if let caption = media.caption { parts.append(caption) }
        case .embed:
            continue
        case .table(let markdown):
            parts.append(markdown)
        case .horizontalRule:
            continue
        case let .callout(title, inlines):
            if let title { parts.append(title) }
            parts.append(inlineText(inlines))
        }
    }

    return parts
        .joined(separator: "\n\n")
        .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

func inlineText(_ inlines: [ReaderInline]) -> String {
    ReaderTextLayoutSupport.inlinePlainText(from: inlines)
        .replacingOccurrences(of: "[\\t ]+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

func confidenceScore(blockCount: Int, textLength: Int) -> Double {
    let lengthScore = min(Double(textLength) / 2500.0, 1.0)
    let blockScore = min(Double(blockCount) / 30.0, 1.0)
    return (lengthScore * 0.6) + (blockScore * 0.4)
}

func estimateReadingTime(text: String) -> Int {
    let words = text.split(separator: " ").count
    return max(1, Int(ceil(Double(words) / 225.0)))
}

func parseDate(_ raw: String) -> Date? {
    let iso = ISO8601DateFormatter()
    if let value = iso.date(from: raw) {
        return value
    }
    iso.formatOptions.insert(.withFractionalSeconds)
    if let value = iso.date(from: raw) {
        return value
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    // "22nd December 2026"
    let text = cleanText(raw).trimmingCharacters(in: .whitespaces)
        .replacingOccurrences(of: "(?<=\\d)(st|nd|rd|th)\\b", with: "", options: .regularExpression)
    for format in [
        "yyyy-MM-dd", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss Z zzz", "MMMM d, yyyy", "MMM d, yyyy", "d MMMM yyyy", "d MMM yyyy",
    ] {
        formatter.dateFormat = format
        if let value = formatter.date(from: text) {
            return value
        }
    }
    return nil
}

func nonEmpty(_ value: String?) -> String? {
    guard let value else { return nil }
    let cleaned = cleanText(value)
    return cleaned.isEmpty ? nil : cleaned
}

func cleanText(_ text: String) -> String {
    var cleaned = (try? Entities.unescape(text)) ?? text
    // Reading an article cleans every piece of it many times over, and most
    // have nothing to replace. Looking first is far quicker than replacing.
    if hasLooseSpaces(cleaned) {
        cleaned = cleaned.replacingOccurrences(of: "[\\t\\n\\r ]+", with: " ", options: .regularExpression)
    }
    if cleaned.unicodeScalars.contains(where: { scalar in
        !scalar.isASCII && kReplacedMarks.contains { $0.key == scalar }
    }) {
        for (mark, replacement) in kReplacedMarks {
            cleaned = cleaned.replacingOccurrences(of: String(mark), with: replacement)
        }
    }
    return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
}

private let kReplacedMarks: KeyValuePairs<Unicode.Scalar, String> = [
    "\u{00A0}": " ", // non-breaking space
    "\u{00B6}": "", // pilcrow ¶
    "\u{204B}": "", // reversed pilcrow ⁋
    "\u{2761}": "", // curved stem paragraph ornament ❡
    "\u{200B}": "", // zero-width space
    "\u{FEFF}": "", // zero-width no-break space
]

/// Whether `text` has any space but single ones between words.
private func hasLooseSpaces(_ text: String) -> Bool {
    var previous: UInt8 = 0
    for byte in text.utf8 {
        if byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x20 && previous == 0x20 {
            return true
        }
        previous = byte
    }
    return false
}

/// Like `cleanText`, but preserves a single leading/trailing space when the
/// original text had boundary whitespace. Used for TextNode siblings of inline
/// formatting elements (`<a>`, `<strong>`, etc.) so that the space separating
/// e.g. `"word "` from a following `<a>link</a>` survives parsing.
///
/// - Collapses any run of `\t\n\r ` or non-breaking spaces to a single space.
/// - Does NOT trim: if the decoded input starts/ends with whitespace, the
///   result starts/ends with a single `" "`.
/// - Returns `" "` when the input is entirely whitespace, so a pure-whitespace
///   text node between two elements still contributes a space boundary.
/// - Returns `""` only when the input (after stripping removable characters
///   like pilcrows / zero-width spaces) is empty.
func cleanInlineText(_ text: String) -> String {
    let unescaped = (try? Entities.unescape(text)) ?? text
    let normalized = unescaped
        .replacingOccurrences(of: "\u{00A0}", with: " ")   // non-breaking space
        .replacingOccurrences(of: "\u{00B6}", with: "")    // pilcrow ¶
        .replacingOccurrences(of: "\u{204B}", with: "")    // reversed pilcrow ⁋
        .replacingOccurrences(of: "\u{2761}", with: "")    // curved stem paragraph ornament ❡
        .replacingOccurrences(of: "\u{200B}", with: "")    // zero-width space
        .replacingOccurrences(of: "\u{FEFF}", with: "")    // zero-width no-break space
        .replacingOccurrences(of: "[\\t\\n\\r ]+", with: " ", options: .regularExpression)

    if normalized.isEmpty {
        return ""
    }
    if normalized == " " {
        return " "
    }

    // Preserve boundary whitespace explicitly so string trimming elsewhere
    // can't accidentally strip it.
    let hasLeading = normalized.first == " "
    let hasTrailing = normalized.last == " "
    let trimmed = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        return " "
    }

    return (hasLeading ? " " : "") + trimmed + (hasTrailing ? " " : "")
}

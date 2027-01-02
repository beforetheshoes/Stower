import Foundation
import StowerData

/// Reads a brief out of the model's plain text.
///
/// The model is asked for three labelled parts, and mostly gives them. It also
/// adds labels of its own ("Article: …"), names kinds that are not on the
/// list, uses Markdown, and sometimes declines in a sentence instead.
enum BriefTextParser {
    static let maximumTakeaways = 5

    static func brief(from text: String) -> ArticleBrief? {
        guard !isRefusal(text) else { return nil }
        var kind: ArticleBrief.Kind?
        var point = ""
        var takeaways = [String]()
        var section = Section.none

        for line in text.components(separatedBy: .newlines) {
            let content = stripped(line)
            guard !content.isEmpty else { continue }
            let (label, value) = labelled(content)
            switch label {
            case .kind:
                kind = self.kind(named: value)
                section = value.isEmpty ? .kind : .none
            case .point:
                if point.isEmpty { point = value }
                section = value.isEmpty ? .point : .none
            case .takeaways:
                section = .takeaways
                if !value.isEmpty { takeaways.append(value) }
            case .other:
                // A label of the model's own ends the part before it.
                section = .none
            case nil:
                switch section {
                case .kind:
                    kind = self.kind(named: content)
                    section = .none
                case .point:
                    point = content
                    section = .none
                case .takeaways:
                    takeaways.append(content)
                case .none:
                    if isBullet(line) { takeaways.append(content) }
                }
            }
        }
        return tidied(ArticleBrief(point: point, takeaways: takeaways, kind: kind))
    }

    /// The bulleted or numbered lines of a reply, for the notes on one part of
    /// a long article.
    static func points(from text: String) -> [String] {
        guard !isRefusal(text) else { return [] }
        return text.components(separatedBy: .newlines)
            .filter(isBullet)
            .map(stripped)
            .filter { !$0.isEmpty && !isRefusal($0) }
    }

    /// Cleans a brief from either route, or nil if nothing usable is left.
    static func tidied(_ brief: ArticleBrief) -> ArticleBrief? {
        let point = stripped(brief.point)
        guard point.split(separator: " ").count >= 3, !isRefusal(point) else { return nil }
        var seen = Set<String>()
        let takeaways = withoutTornSentences(brief.takeaways.map(stripped))
            .filter { $0.split(separator: " ").count >= 3 && !isRefusal($0) }
            .filter { seen.insert($0.lowercased()).inserted && !repeats(point, in: $0) }
        return ArticleBrief(
            point: point,
            takeaways: Array(takeaways.prefix(maximumTakeaways)),
            kind: brief.kind
        )
    }

    /// Without sentences that came back in two pieces. A quotation mark
    /// inside one, such as an inch mark, ends it early in guided output.
    private static func withoutTornSentences(_ lines: [String]) -> [String] {
        func isRest(_ line: String) -> Bool { line.first.map { ",;:.)]".contains($0) } ?? false }
        return zip(lines, lines.dropFirst() + [""]).filter { !isRest($0) && !isRest($1) }.map(\.0)
    }

    /// Whether `takeaway` has next to nothing that the point does not say.
    private static func repeats(_ point: String, in takeaway: String) -> Bool {
        func words(_ text: String) -> Set<Substring> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber })
        }
        let (said, new) = (words(point), words(takeaway))
        return Double(new.subtracting(said).count) <= 0.15 * Double(new.count)
    }

    static func kind(named name: String) -> ArticleBrief.Kind? {
        let word = name.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if let kind = ArticleBrief.Kind(rawValue: word) {
            return kind
        }
        return switch word {
        case "how to", "howto", "recipe", "tutorial", "guide", "instructions":
            .howTo
        case "opinion", "essay", "editorial", "analysis", "review", "commentary":
            .argument
        case "news report", "report", "announcement":
            .news
        case "feature", "profile", "narrative", "memoir", "fiction":
            .story
        case "explanation", "explainers", "science":
            .explainer
        case "documentation", "list":
            .reference
        default:
            nil
        }
    }

    /// Whether the text opens by declining. Only the opening counts: an
    /// article may well quote someone who is sorry.
    static func isRefusal(_ text: String) -> Bool {
        let opening = text
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“")))
            .prefix(120)
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
        if opening.isEmpty {
            return true
        }
        if opening.hasPrefix("as an ai") || opening.hasPrefix("i'm an ai") {
            return true
        }
        let declines = [
            "i can't", "i cannot", "i can not", "i'm unable", "i am unable", "i won't", "i'm not able", "i am not able",
        ]
        if declines.contains(where: opening.hasPrefix) {
            return true
        }
        let apologies = ["sorry", "i'm sorry", "i am sorry", "i apologize", "my apologies", "unfortunately"]
        return apologies.contains(where: opening.hasPrefix)
            && (declines + ["can't", "cannot", "unable to", "not able to"]).contains(where: opening.contains)
    }

    // MARK: - Lines

    private enum Section {
        case none
        case kind
        case point
        case takeaways
    }

    private enum LineLabel {
        case kind
        case point
        case takeaways
        case other
    }

    private static func labelled(_ line: String) -> (label: LineLabel?, value: String) {
        guard let colon = line.firstIndex(of: ":") else {
            // A heading without a colon, such as "Key takeaways".
            return label(named: line).map { ($0, "") } ?? (nil, line)
        }
        let name = String(line[..<colon])
        let value = stripped(String(line[line.index(after: colon)...]))
        if let label = label(named: name) {
            return (label, value)
        }
        return (nil, line)
    }

    private static func label(named name: String) -> LineLabel? {
        let word = name.lowercased()
            .trimmingCharacters(in: .whitespaces.union(.decimalDigits))
        return switch word {
        case "kind", "type", "article kind", "article type":
            .kind
        case "point", "main point", "the point", "key point":
            .point
        case "takeaway", "takeaways", "key takeaways", "main takeaways", "key points":
            .takeaways
        case "article", "saved article", "recipe", "title", "author", "site", "summary", "note", "hook":
            .other
        default:
            nil
        }
    }

    private static func isBullet(_ line: String) -> Bool {
        line.range(of: #"^\s*(?:[-*•–—]|\d{1,2}[.)])\s+\S"#, options: .regularExpression) != nil
    }

    private static func stripped(_ line: String) -> String {
        line
            .replacingOccurrences(of: #"^\s*(?:#{1,6}|[-*•–—]|\d{1,2}[.)])\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

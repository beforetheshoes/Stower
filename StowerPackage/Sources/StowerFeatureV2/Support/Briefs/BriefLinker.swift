import Foundation

/// Finds the passage a takeaway came from, by the words they share.
///
/// Rare words count for more than common ones. A takeaway stays unlinked
/// unless the best passage holds a good part of what it says: a jump to the
/// wrong place is worse than none.
enum BriefLinker {
    private static let minimumScore = 0.4
    private static let minimumSharedWords = 3

    static func blockIndexes(for takeaways: [String], in blocks: [SpeechBlock]) -> [Int?] {
        let passages = blocks
            .filter { $0.kind != .heading }
            .map { (index: $0.index, words: words(in: $0.text)) }
        guard !passages.isEmpty else { return takeaways.map { _ in nil } }

        var passagesWithWord = [String: Int]()
        for passage in passages {
            for word in passage.words { passagesWithWord[word, default: 0] += 1 }
        }
        func weight(_ word: String) -> Double {
            log(Double(passages.count + 1) / (Double(passagesWithWord[word] ?? 0) + 0.5))
        }

        return takeaways.map { takeaway in
            let sought = words(in: takeaway)
            let whole = sought.reduce(0) { $0 + max(0, weight($1)) }
            guard whole > 0 else { return nil }
            var best: (index: Int, score: Double, length: Int)?
            for passage in passages {
                let shared = sought.intersection(passage.words)
                guard shared.count >= minimumSharedWords else { continue }
                let score = shared.reduce(0) { $0 + max(0, weight($1)) } / whole
                guard score >= minimumScore else { continue }
                // Of two that hold as much, the shorter says it more plainly.
                if let best, (score, -passage.words.count) <= (best.score, -best.length) { continue }
                best = (passage.index, score, passage.words.count)
            }
            return best?.index
        }
    }

    private static func words(in text: String) -> Set<String> {
        Set(
            text.lowercased()
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "'s", with: "")
                .replacingOccurrences(of: #"(?<=\d),(?=\d)"#, with: "", options: .regularExpression)
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .filter { ($0.count > 2 || $0.first?.isNumber == true) && !commonWords.contains($0) }
                .map(stem)
        )
    }

    /// Enough to match "repaired" with "repairing" and "opens" with
    /// "openings".
    private static func stem(_ word: String) -> String {
        var word = word
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { word.removeLast() }
        for ending in ["ing", "ed"] where word.count > ending.count + 3 && word.hasSuffix(ending) {
            word.removeLast(ending.count)
            break
        }
        if word.count > 4, word.hasSuffix("e") { word.removeLast() }
        return word
    }

    private static let commonWords: Set<String> = [
        "the", "and", "for", "that", "with", "this", "from", "are", "was", "were", "has", "have", "had", "but",
        "not", "its", "it's", "they", "their", "them", "than", "then", "which", "who", "whom", "what", "when",
        "where", "while", "will", "would", "can", "could", "should", "may", "might", "must", "about", "into",
        "over", "under", "after", "before", "between", "because", "been", "being", "also", "such", "these",
        "those", "there", "here", "some", "any", "all", "more", "most", "other", "only", "own", "same", "very",
        "you", "your", "our", "his", "her", "she", "him", "how", "why", "says", "said", "say", "one", "out", "now",
    ]
}

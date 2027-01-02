import Foundation
import NaturalLanguage

/// Whether a sentence about an article uses the article's numbers for what
/// the article uses them for.
///
/// `BriefNumbers` only asks whether a number is there at all. The model also
/// takes a real number and gives it to something else: one law's date to
/// another, or a price abroad to the price at home. So a number has to come
/// from a sentence that shares the words around it. This goes by words alone
/// and catches the plain cases, not every one.
struct BriefFacts {
    private struct Passage {
        let words: Set<String>
        /// The paragraph's, which may be what the sentence goes on about.
        let wordsAround: Set<String>
        let names: Set<String>
        let mentions: [Mention]

        /// All of a sentence such as "Serves 4."
        func isWhole(in words: Set<String>) -> Bool {
            !self.words.isEmpty && self.words.isSubset(of: words)
        }
    }

    private struct Mention {
        enum Kind: Equatable {
            case time(String), percent, money, degrees, year, other
        }

        let values: Set<Decimal>
        let kind: Kind

        var isLength: Bool {
            if case .time = kind { true } else { false }
        }

        func agrees(with other: Self) -> Bool {
            guard !values.isDisjoint(with: other.values) else { return false }
            let areStrict = [self, other].contains { $0.isLength || $0.kind == .degrees }
            return areStrict ? kind == other.kind : true
        }
    }

    /// How much of what a clause says its number's sentence has to hold.
    private static let enoughShared = 0.25
    /// Or this little, when its paragraph holds most of it.
    private static let littleShared = 0.1
    private static let enoughAround = 0.55
    /// How much more another sentence may hold before the number looks
    /// swapped for that one's.
    private static let swapMargin = 0.15

    private let numbers: BriefNumbers
    private let passages: [Passage]
    private let weights: [String: Double]
    private let names: Set<String>
    private let author: Set<String>
    private let authorWords: Set<String>
    /// Such as "Apollo 11", whose number counts nothing.
    private let namesWithNumber: Set<String>
    private let totals: [Mention]

    init(article: String, title: String = "", author: String? = nil) {
        numbers = BriefNumbers(article)
        let paragraphs = article.components(separatedBy: .newlines).map(Self.sentences).filter { !$0.isEmpty }
        let names = Self.names(in: paragraphs.flatMap(\.self))
        self.names = names
        self.author = Set(Self.spelled(author ?? ""))
        authorWords = Self.words(in: author ?? "")
        passages = paragraphs.flatMap { sentences in
            let around = Set(sentences.flatMap(Self.spelled)).intersection(names)
            let words = sentences.map(Self.words)
            let all = words.reduce(into: Set()) { $0.formUnion($1) }
            return zip(sentences, words).map {
                Passage(words: $1, wordsAround: all, names: around, mentions: Self.mentions(in: $0))
            }
        }
        var counts = [String: Int]()
        for passage in passages {
            for word in passage.words { counts[word, default: 0] += 1 }
        }
        weights = counts.mapValues { [count = Double(passages.count)] in log((count + 1) / (Double($0) + 0.5)) }
        namesWithNumber = Set(
            BriefNumbers.matches(of: Self.nameWithNumber, in: article)
                .map { $0[0] }
                .filter { !Self.dates.contains($0.components(separatedBy: " ")[0]) }
        )
        totals = Self.totals(in: paragraphs.flatMap(\.self)) + Self.mentions(in: title)
    }

    func supports(_ sentence: String) -> Bool {
        guard numbers.supports(sentence) else { return false }
        let sentence = namesWithNumber.reduce(sentence) { text, name in
            text.replacingOccurrences(
                of: #"\b\#(NSRegularExpression.escapedPattern(for: name))\b(?!\.\d)"#,
                with: name.components(separatedBy: " ")[0],
                options: .regularExpression
            )
        }
        let whole = known(sentence)
        let all = Self.mentions(in: sentence)
        return Self.clauses(of: sentence).allSatisfy { clause in
            // A clause such as "doubling a year later" says little by itself.
            let own = known(clause)
            let names = names(in: clause)
            return holdsRanges(clause) && Self.mentions(in: clause).allSatisfy { mention in
                isUsed(mention, with: own.count > 1 ? own : whole, names) && !isSwapped(mention, in: whole, all)
            }
        }
    }

    /// Whether both ends of each "25 to 35" come from one sentence. A change
    /// "from 4 to 1" may be told in two.
    private func holdsRanges(_ clause: String) -> Bool {
        let range = #"(?<!from )(?<![\d.,])[$€£]?\d[\d.,]*(?: to |\s?[-–]\s?)[$€£]?\d[\d.,]*(?:\s?[%°a-z]+)?"#
        return BriefNumbers.matches(of: range, in: clause).allSatisfy { match in
            let ends = Self.mentions(in: match[0])
            return passages.contains { passage in
                ends.allSatisfy { end in passage.mentions.contains { end.agrees(with: $0) } }
            }
        }
    }

    /// The words of a text that the article has too.
    private func known(_ text: String) -> Set<String> {
        Self.words(in: text).subtracting(authorWords).filter { weights[$0] != nil }
    }

    /// How much of the words, by weight, a sentence of the article holds.
    private func share(_ words: Set<String>, in held: Set<String>) -> Double {
        func weight(_ words: Set<String>) -> Double { words.reduce(0) { $0 + (weights[$1] ?? 0) } }
        let whole = weight(words)
        return whole > 0 ? weight(words.intersection(held)) / whole : 0
    }

    /// The names in a text. Those that follow each other, such as a title, a
    /// first name and a last name, are one.
    private func names(in text: String) -> [Set<String>] {
        Self.spelled(text)
            .split { !names.contains($0) || author.contains($0) }
            .map(Set.init)
    }

    private func isUsed(_ mention: Mention, with words: Set<String>, _ names: [Set<String>]) -> Bool {
        passages.contains { passage in
            guard passage.mentions.contains(where: { mention.agrees(with: $0) }),
                  passage.names.isEmpty || names.allSatisfy({ !$0.isDisjoint(with: passage.names) })
            else { return false }
            // A temperature is given once, often away from what it is for.
            if mention.kind == .degrees {
                return true
            }
            let share = share(words, in: passage.words)
            return passage.isWhole(in: words) || share >= Self.enoughShared
                || (share >= Self.littleShared && self.share(words, in: passage.wordsAround) >= Self.enoughAround)
        }
    }

    /// Whether another sentence says this much better, with a number of its
    /// own that the sentence does not give.
    private func isSwapped(_ mention: Mention, in words: Set<String>, _ given: [Mention]) -> Bool {
        // Two words are too little to tell one sentence from another by.
        guard words.count > 2 else { return false }
        let sources = passages.filter { $0.mentions.contains { mention.agrees(with: $0) } }
        guard !sources.contains(where: { $0.isWhole(in: words) }) else { return false }
        let best = sources
            .map { share(words, in: $0.words) }
            .max() ?? 0
        return passages.contains { passage in
            passage.mentions.contains { $0.kind == mention.kind }
                && !passage.mentions.contains { rival in given.contains { $0.agrees(with: rival) } }
                && share(words, in: passage.words) > best + Self.swapMargin
        }
    }

    // MARK: - How long it takes

    /// Whether a how-to's point gives a length of time that the article does
    /// not call the total. The time of one step is no use for deciding.
    func givesPartialTime(_ point: String) -> Bool {
        // How long it keeps is no time to set aside.
        let keeps = #"\b(?:keep|last|stay|freeze|store)s?\b(?:\s+\S+){0,4}?\s+(?:days?|weeks?|months?|years?)\b"#
        let point = point.replacingOccurrences(of: keeps, with: "", options: .regularExpression)
        let times = Self.mentions(in: point).filter(\.isLength)
        if times.isEmpty {
            return totals.isEmpty && point.range(of: #"\b(?:an|half an) hour\b"#, options: .regularExpression) != nil
        }
        return !times.allSatisfy { time in totals.contains { time.agrees(with: $0) } }
    }

    private static func totals(in sentences: [String]) -> [Mention] {
        let cue = #"(?i)\b(?:total|altogether|in all|all told|start to finish|ready (?:to \w+ )?(?:in|after|within))\b"#
        return sentences.indices.flatMap { index -> [Mention] in
            // A recipe's "Total time" is often a line above the time itself.
            let above = index > 0 && sentences[index - 1].count < 30 ? sentences[index - 1] : ""
            return [above, sentences[index]].contains { $0.range(of: cue, options: .regularExpression) != nil }
                ? mentions(in: sentences[index])
                : []
        }
    }

    // MARK: - Without the number

    /// The sentence without the phrase it ends in, when that holds its only
    /// numbers: "… bans the cars until 2030" becomes "… bans the cars". Nil
    /// when something would be left hanging.
    static func withoutClosingNumber(_ sentence: String) -> String? {
        let preposition = #"(?:in|until|till|by|for|after|within|over|since|at(?! least| most))"#
        let phrase = #"^(\D+?)(?:,?\s+\#(preposition))+\s+(?:(?!\#(preposition)\s)[^\s\d]+\s+){0,3}[$€£]?\d(.*)$"#
        guard let match = BriefNumbers.matches(of: phrase, in: sentence).first,
              match[1].split(separator: " ").count >= 5,
              match[2].range(of: #"[,;]\s|\b(?:and|but|while)\b"#, options: .regularExpression) == nil
        else { return nil }
        return match[1] + "."
    }
}

// MARK: - Reading sentences

extension BriefFacts {
    private static func sentences(in paragraph: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        return tokenizer.tokens(for: paragraph.startIndex..<paragraph.endIndex)
            .map { paragraph[$0].trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .reduce(into: []) { sentences, next in
                // "(1%?) that …" is not the end of a sentence.
                if next.first?.isLowercase == true, let last = sentences.popLast() {
                    sentences.append(last + " " + next)
                } else {
                    sentences.append(next)
                }
            }
    }

    private static func clauses(of sentence: String) -> [String] {
        sentence
            .replacingOccurrences(of: #"[,;:]\s+|\s[–—]\s|\s(?:and|but|while)\s"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
    }

    private static func words(in text: String) -> Set<String> {
        Set(
            BriefLinker.words(in: text)
                .filter { $0.contains(where: \.isLetter) && !timeWords.contains($0) }
                .map(root)
        )
    }

    /// Cut short, so that "baking" is found as "bake", "napped" as "nap" and
    /// "refrigerator" as "refrigerate".
    private static func root(of word: String) -> String {
        let endings = ["ing", "ed", "e"]
        let ending = endings.first { word.hasSuffix($0) && word.count - $0.count >= 3 } ?? ""
        var root = word.dropLast(ending.count)
        // "Napped" and "spinning" double a letter.
        if root.count > 3, root.last == root.dropLast().last { root.removeLast() }
        return String(root.prefix(7))
    }

    /// These go with any number. In the form `BriefLinker` gives them.
    private static let timeWords: Set<String> = [
        "until", "least", "almost", "nearly", "later", "last", "per", "percent",
        "second", "minut", "hour", "day", "week", "month", "year",
    ]
    private static let nameWithNumber = #"(?<=[\p{Ll},] )\p{Lu}[\p{L}-]+ \d+(?:\.\d+)?\b(?!\s?[%°]|,\d)"#

    private static func spelled(_ text: String) -> [String] {
        text.replacingOccurrences(of: "U.S.", with: "US")
            .replacingOccurrences(of: #"['’]s\b"#, with: "", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Words the article writes with a capital inside a sentence and never
    /// without one. Days and months name nothing that a number is about.
    private static func names(in sentences: [String]) -> Set<String> {
        var names = Set<String>()
        var plain = Set<String>()
        for sentence in sentences {
            for (index, word) in spelled(sentence).enumerated() where word.count > 1 {
                if word.first?.isUppercase != true {
                    plain.insert(word)
                } else if index > 0 {
                    names.insert(word)
                }
            }
        }
        return names.filter { !plain.contains($0.lowercased()) && !dates.contains($0) }
    }

    private static let dates: Set<String> = [
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "January", "February", "March",
        "April", "May", "June", "July", "August", "September", "October", "November", "December",
    ]

    private static func mentions(in text: String) -> [Mention] {
        let pattern = #"([$€£]\s?)?(\d+(?:\.\d+)?)(?:[\s-]*(hundred|thousand|million|billion|trillion|k|mn|m|bn|b|tn)\b)?"#
            + #"[\s-]*(%|°|[a-z]+)?(?:[\s-]*(?=(?:to|or|and)?[\s–-]*\d))?"#
        let found = BriefNumbers.matches(of: pattern, in: BriefNumbers.normalized(text, readsLoneOne: false))
        var mentions = [Mention]()
        // From the end, because "2 to 3 hours" gives the unit last.
        var unitAfter: Mention.Kind?
        for match in found.reversed() {
            guard let value = Decimal(string: match[2], locale: Locale(identifier: "en_US_POSIX")) else { continue }
            let scale = BriefNumbers.scales[match[3]]
            var kind = kind(ofUnit: match[4])
            if !match[1].isEmpty {
                kind = .money
            } else if kind == .other, ["to", "or", ""].contains(match[4]), let unitAfter {
                kind = unitAfter
            } else if kind == .other, scale == nil, match[2].count == 4, (1500...2100).contains(value) {
                kind = .year
            }
            mentions.append(Mention(values: scale.map { [value, value * $0] } ?? [value], kind: kind))
            unitAfter = kind == .year || kind == .other ? nil : kind
        }
        return mentions.reversed()
    }

    private static func kind(ofUnit unit: String) -> Mention.Kind {
        if let length = lengths.first(where: { $0.contains(unit) }) {
            return .time(length[0])
        }
        if ["%", "percent", "per"].contains(unit) {
            return .percent
        }
        return ["°", "degrees", "f", "c"].contains(unit) ? .degrees : .other
    }

    private static let lengths = [
        ["second", "seconds", "sec", "secs"],
        ["minute", "minutes", "min", "mins"],
        ["hour", "hours", "hr", "hrs"],
        ["day", "days"],
        ["week", "weeks"],
        ["month", "months"],
        ["year", "years"],
    ]
}

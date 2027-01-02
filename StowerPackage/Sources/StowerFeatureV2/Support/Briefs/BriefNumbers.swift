import Foundation

/// The numbers in an article, for checking a sentence written about it.
///
/// Numbers are compared by value, so 1,000 is 1000, 40% is "forty percent" and
/// $1.5bn is "1.5 billion". A score or fraction such as 9/10 has to be in the
/// article as one: a made-up 10/10 is not excused by two separate tens.
struct BriefNumbers {
    private let values: Set<Decimal>
    private let ratios: Set<String>

    init(_ article: String) {
        let text = Self.normalized(article, readsLoneOne: true)
        ratios = Set(Self.ratios(in: text))
        var values = Set(Self.mentions(in: text).flatMap(\.self))
        if text.range(of: #"\b(?:both|pair|couple|twice|twin|twins)\b"#, options: .regularExpression) != nil {
            values.insert(2)
        }
        self.values = values
    }

    /// Whether every number in the sentence is in the article too. "One" is
    /// left alone, being a pronoun as often as a number.
    func supports(_ sentence: String) -> Bool {
        let text = Self.normalized(sentence, readsLoneOne: false)
        return Self.ratios(in: text).allSatisfy(ratios.contains)
            && Self.mentions(in: text).allSatisfy { !values.isDisjoint(with: $0) }
    }

    // MARK: - Digits

    private static func ratios(in text: String) -> [String] {
        matches(of: #"(\d+(?:\.\d+)?)\s*(?:/|out of)\s*(\d+(?:\.\d+)?)"#, in: text).map { "\($0[1])/\($0[2])" }
    }

    /// Every number, each as the values it could stand for: "5m" may be five
    /// metres or five million.
    private static func mentions(in text: String) -> [Set<Decimal>] {
        matches(
            of: #"(\d+(?:\.\d+)?)(?:\s*(hundred|thousand|million|billion|trillion|k|mn|m|bn|b|tn)\b)?"#,
            in: text
        )
        .compactMap { match in
            guard let value = Decimal(string: match[1], locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            guard let scale = scales[match[2]] else { return [value] }
            return match[2].count > 2 ? [value * scale] : [value, value * scale]
        }
    }

    private static let scales: [String: Decimal] = Dictionary(
        uniqueKeysWithValues: zip(
            ["hundred", "thousand", "million", "billion", "trillion", "k", "m", "mn", "b", "bn", "tn"],
            [100, 1e3, 1e6, 1e9, 1e12, 1e3, 1e6, 1e6, 1e9, 1e9, 1e12]
        )
    )

    private static func matches(of pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    // MARK: - Words

    private static let small: [String: Int] = {
        let units = """
            one two three four five six seven eight nine ten eleven twelve thirteen \
            fourteen fifteen sixteen seventeen eighteen nineteen
            """
        let tens = "twenty thirty forty fifty sixty seventy eighty ninety"
        return Dictionary(
            uniqueKeysWithValues: Array(zip(units.split(separator: " ").map(String.init), 1...19))
                + Array(zip(tens.split(separator: " ").map(String.init), stride(from: 20, through: 90, by: 10)))
        )
    }()
    private static let large: [String: Int] = Dictionary(
        uniqueKeysWithValues: zip(
            ["dozen", "hundred", "thousand", "million", "billion", "trillion"],
            [12, 100, 1000, 1_000_000, 1_000_000_000, 1_000_000_000_000]
        )
    )
    private static let runPattern: String = {
        let first = small.keys.sorted().joined(separator: "|")
        let rest = (Array(small.keys) + Array(large.keys)).sorted().joined(separator: "|")
        let big = large.keys.sorted().joined(separator: "|")
        return #"\b(?:(?:\#(first))|an?[\s-]+(?:\#(big)))(?:[\s-]+(?:and[\s-]+)?(?:\#(rest)))*\b"#
    }()

    /// Lowercases, drops thousands separators and writes number words as
    /// digits, so that one pattern can read all of them.
    private static func normalized(_ text: String, readsLoneOne: Bool) -> String {
        var text = text.lowercased()
        for (symbol, fraction) in ["½": " 1/2", "¼": " 1/4", "¾": " 3/4", "⅓": " 1/3", "⅔": " 2/3"] {
            text = text.replacingOccurrences(of: symbol, with: fraction)
        }
        text = text.replacingOccurrences(
            of: #"(?<=\d)[,\u00A0\u202F\u2009](?=\d{3}(?!\d))"#,
            with: "",
            options: .regularExpression
        )
        guard let regex = try? NSRegularExpression(pattern: runPattern) else { return text }
        var result = ""
        var position = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            result += text[position..<range.lowerBound]
            let run = String(text[range])
            result += run == "one" && !readsLoneOne
                ? run
                : Self.values(ofRun: run).map(String.init).joined(separator: " ")
            position = range.upperBound
        }
        return result + text[position...]
    }

    /// The numbers a run of number words spells: usually one, but "nineteen,
    /// ninety-five" style years are joined and "two three" stays two.
    private static func values(ofRun run: String) -> [Int] {
        var values = [Int]()
        var total = 0
        var current = 0
        func finish() {
            if total + current > 0 { values.append(total + current) }
            total = 0
            current = 0
        }
        for word in run.split(whereSeparator: { !$0.isLetter }).map(String.init) {
            if let value = small[word] {
                let fits = current.isMultiple(of: 100)
                    || (value < 10 && current.isMultiple(of: 10) && current % 100 >= 20)
                if fits {
                    current += value
                } else if total == 0, (10...20).contains(current), value >= 10 {
                    // A year said in two halves.
                    current = current * 100 + value
                } else {
                    finish()
                    current = value
                }
            } else if let scale = large[word] {
                if scale <= 100 {
                    current = max(current, 1) * scale
                } else {
                    total += max(current, 1) * scale
                    current = 0
                }
            }
        }
        finish()
        return values
    }
}

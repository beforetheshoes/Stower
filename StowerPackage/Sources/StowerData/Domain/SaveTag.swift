import Foundation

/// The tag a save can name, from a `stower://save` link or a shortcut.
public enum SaveTag {
    /// A name longer than this is cut short: it comes from outside the app,
    /// and it has to fit in a list.
    public static let maximumLength = 50

    /// The name to use, on one line, or nil when there is nothing in it.
    public static func name(from raw: String?) -> String? {
        let words = (raw ?? "").split(whereSeparator: \.isWhitespace)
        let name = words.joined(separator: " ")
            .prefix(maximumLength)
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

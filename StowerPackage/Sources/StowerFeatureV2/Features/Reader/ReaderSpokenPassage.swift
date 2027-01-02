import Foundation
import WebKit

/// The passage being read aloud, for the page to show.
public struct ReaderSpokenPassage: Equatable {
    var passages: [SpeechBlock]
    /// The `sequence` of the one being read.
    var current: Int
    /// Changes when the listener asks to be taken to the passage, by starting,
    /// skipping or tapping the button for it. Otherwise the page follows only
    /// while what is being read is on screen.
    var followRequest: Int
    /// What covers the top and the bottom of the page.
    var insets: ReaderInsets
    var isDark: Bool
}

/// The page's side of Listen, in `SpokenPassage.js`.
enum ReaderSpokenPassagePage {
    private static let script: String = {
        guard let url = Bundle.module.url(forResource: "SpokenPassage", withExtension: "js") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    /// Highlights the passage and brings it on screen. Returns whether the
    /// page is following the reading, or nil when it could not be asked.
    @MainActor
    static func show(_ passage: ReaderSpokenPassage, mustFollow: Bool, on page: WebPage) async -> Bool? {
        // A page that was loaded since, or whose text has changed, has to be
        // told the passages first. They are too much to send with each one.
        let key = key(for: passage.passages)
        let view = view(passage.insets)
        let color = "rgba(255, 220, 0, \(passage.isDark ? 0.24 : 0.38))"
        for _ in 0..<2 {
            let follows = try? await page.callJavaScript(
                "return window.stowerSpeech ? stowerSpeech.show(key, id, view, color, mustFollow) : null;",
                arguments: ["key": key, "id": passage.current, "view": view, "color": color, "mustFollow": mustFollow]
            )
            if let follows = follows as? Bool {
                return follows
            }
            await prepare(passage.passages, on: page)
        }
        return nil
    }

    /// The first passage that begins on screen, or nil to read from the start.
    @MainActor
    static func firstOnScreen(of passages: [SpeechBlock], insets: ReaderInsets, on page: WebPage) async -> Int? {
        await prepare(passages, on: page)
        let first = try? await page.callJavaScript(
            "return window.stowerSpeech ? stowerSpeech.firstOnScreen(view) : null;",
            arguments: ["view": view(insets)]
        )
        return first as? Int
    }

    @MainActor
    static func clear(on page: WebPage) async {
        _ = try? await page.callJavaScript("if (window.stowerSpeech) { stowerSpeech.clear(); }")
    }

    @MainActor
    private static func prepare(_ passages: [SpeechBlock], on page: WebPage) async {
        let list = passages.map { ["id": $0.sequence, "block": $0.index, "text": $0.text] as [String: Any] }
        _ = try? await page.callJavaScript(script)
        _ = try? await page.callJavaScript(
            "stowerSpeech.prepare(key, passages);",
            arguments: ["key": key(for: passages), "passages": list]
        )
    }

    private static func key(for passages: [SpeechBlock]) -> String {
        "\(passages.count)/\(passages.first?.text ?? "")/\(passages.last?.text ?? "")"
    }

    private static func view(_ insets: ReaderInsets) -> [String: Double] {
        ["top": Double(insets.top), "bottom": Double(insets.bottom)]
    }
}

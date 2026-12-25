import Foundation
import WebKit

/// Shows a capture's original page from what the capture saved, and from
/// nothing else.
///
/// WebKit answers a page's requests from its archive, and sends whatever the
/// archive lacks to the network. On a saved page that is mostly ads, loaded
/// again by the scripts that placed them. So the page's own scripts are off
/// (see `ReaderNavigationDecider.runsPageScripts`), and every address the
/// archive does not hold is blocked.
@MainActor
enum ReaderOriginalPage {
    /// Confines `page` to the addresses saved in `archive`. Call before
    /// loading it.
    static func keepOffline(_ page: WebPage, showing archive: Data) async {
        guard let controller = ReaderPagePool.shared.contentController(for: page) else { return }
        // Without its list of exceptions a page is blocked from everything:
        // it loses pictures, but nothing leaves the device.
        for rules in [await savedPageRules(for: archive), blockingRules] {
            if let list = await compiled(rules) {
                controller.add(list)
                return
            }
        }
    }

    /// Installs what the page needs for `jump`, and for the links to its own
    /// sections when it is a capture. An imported website serves its own.
    /// Players on a capture have no video to play, and become links.
    static func installRuntime(on page: WebPage, isCapture: Bool = true, runsPageScripts: Bool = false) async {
        _ = try? await page.callJavaScript(ReaderOriginalPageScript.runtime)
        if isCapture {
            _ = try? await page.callJavaScript(ReaderOriginalPageScript.placeLinks)
            _ = try? await page.callJavaScript("\(ReaderOriginalVideoScript.runtime)(\(runsPageScripts));")
        }
    }

    /// Brings the section at `blockIndex` of the document to the top.
    ///
    /// The page has none of the reader's block numbers, so its headings are
    /// matched with `contents` by their text and order.
    static func jump(to blockIndex: Int, in contents: [ReaderContentsEntry], on page: WebPage) async {
        guard let position = contents.firstIndex(where: { $0.blockIndex == blockIndex }) else { return }
        _ = try? await page.callJavaScript(
            "return await window.stowerShowSection(titles, position);",
            arguments: ["titles": contents.map(\.title), "position": position]
        )
    }

    /// How long a page may take before Reader View is shown instead.
    static let patience = Duration.seconds(20)

    /// Whether the first screen of `page` has neither a sentence nor a
    /// picture on it, as when a full-screen ad was saved without its ad.
    static func looksBlank(_ page: WebPage) async -> Bool {
        await (try? page.callJavaScript(ReaderOriginalPageScript.looksBlank)) as? Bool ?? false
    }

    // MARK: - Rules

    private static let blocked = ["^https?://", "^wss?://"].map {
        ContentRule(action: "block", addresses: $0)
    }

    private static var blockingRules: String? { encoded(blocked) }

    /// Blocks the network, except for the addresses `archive` answers.
    @concurrent
    private static func savedPageRules(for archive: Data) async -> String? {
        guard let archive = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any]
        else { return nil }
        let exceptions = savedAddresses(in: archive).sorted().map {
            ContentRule(action: "ignore-previous-rules", addresses: "^\(escaped($0))$")
        }
        return encoded(await blocked + exceptions)
    }

    /// The addresses of the files the page and its frames were saved with.
    ///
    /// The frames themselves are left out. WebKit puts them back without
    /// asking for them, and a script that adds the same frame again would
    /// get it from the network.
    nonisolated private static func savedAddresses(in archive: [String: Any]) -> Set<String> {
        let files = archive["WebSubresources"] as? [[String: Any]] ?? []
        let frames = archive["WebSubframeArchives"] as? [[String: Any]] ?? []
        let addresses = files
            .compactMap { $0["WebResourceURL"] as? String }
            .compactMap { $0.split(separator: "#", maxSplits: 1).first.map(String.init) }
            // A rule can only name addresses in ASCII, as WebKit writes them.
            .filter { $0.hasPrefix("http") && $0.allSatisfy(\.isASCII) }
        return frames.reduce(into: Set(addresses)) { $0.formUnion(savedAddresses(in: $1)) }
    }

    nonisolated private static func escaped(_ address: String) -> String {
        address.reduce(into: "") { result, character in
            if #"\^$.|?*+()[]{}"#.contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    nonisolated private static func encoded(_ rules: [ContentRule]) -> String? {
        guard let data = try? JSONEncoder().encode(rules) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The page keeps the compiled list; the store's copy is of no more use.
    private static func compiled(_ rules: String?) async -> WKContentRuleList? {
        guard let rules, let store = WKContentRuleListStore.default() else { return nil }
        let identifier = "stower-original-\(UUID().uuidString)"
        let list = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules)
        if list != nil {
            try? await store.removeContentRuleList(forIdentifier: identifier)
        }
        return list
    }
}

/// One rule of a WebKit content rule list.
private struct ContentRule: Encodable {
    private let trigger: Trigger
    private let action: Action

    /// - Parameter addresses: The regular expression of what it applies to.
    init(action: String, addresses: String) {
        self.trigger = Trigger(urlFilter: addresses)
        self.action = Action(type: action)
    }

    private struct Trigger: Encodable {
        let urlFilter: String
        let isCaseSensitive = true

        private enum CodingKeys: String, CodingKey {
            case urlFilter = "url-filter"
            case isCaseSensitive = "url-filter-is-case-sensitive"
        }
    }

    private struct Action: Encodable {
        let type: String
    }
}

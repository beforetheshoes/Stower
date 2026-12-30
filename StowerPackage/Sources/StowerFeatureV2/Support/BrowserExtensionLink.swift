import Foundation
import StowerData

/// The URL contract used by Stower's Chromium browser extension, and by
/// anything else that saves a page through a link:
/// `stower://save?url=<page>&tag=<tag>`, where the tag can be left out.
///
/// Keeping parsing in the feature module gives the app one strict boundary for
/// external input and makes malformed or non-web URLs easy to test without
/// launching the application.
public enum BrowserExtensionLink: Equatable, Sendable {
    case save(URL, tag: String? = nil)

    public init?(_ incomingURL: URL) {
        guard
            let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
            ["stower", "stower-dev"].contains(components.scheme?.lowercased() ?? ""),
            components.host?.lowercased() == "save",
            let rawTarget = components.queryItems?.first(where: { $0.name == "url" })?.value,
            let targetURL = URL(string: rawTarget),
            ["http", "https"].contains(targetURL.scheme?.lowercased() ?? "")
        else { return nil }

        self = .save(
            targetURL,
            tag: SaveTag.name(from: components.queryItems?.first { $0.name == "tag" }?.value)
        )
    }
}

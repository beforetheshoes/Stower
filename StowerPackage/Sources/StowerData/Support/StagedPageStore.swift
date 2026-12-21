import CryptoKit
import Foundation

/// Pages fetched at the moment they were shared, kept for the app to read.
///
/// The share extension can only queue a link; the app does the saving, and
/// not until it is next opened. If the extension also fetches the page while
/// it has the chance, the app has the article's text the instant it opens,
/// with no request to wait for and no need for a connection. Only raw bytes
/// are kept here: making an article out of them stays in the app, so the
/// extension links no parser and writes to no synced table.
public enum StagedPageStore {
    public struct Page: Equatable, Sendable {
        public var html: Data
        /// Where the request ended up after redirects.
        public var finalURL: URL
        /// The charset the response declared, if it did.
        public var textEncodingName: String?

        public init(html: Data, finalURL: URL, textEncodingName: String?) {
            self.html = html
            self.finalURL = finalURL
            self.textEncodingName = textEncodingName
        }
    }

    private struct Sidecar: Codable {
        var finalURL: URL
        var textEncodingName: String?
        var storedAt: Date
    }

    /// A page older than this is no longer the page that was shared.
    public static let maximumAge: TimeInterval = 24 * 60 * 60

    /// The App Group container, shared by the app and its extensions.
    public static var liveContainer: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: StowerDatabase.appGroupID)
    }

    static func directory(in container: URL) -> URL {
        container.appendingPathComponent("PendingPages", isDirectory: true)
    }

    private static func stem(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public static func store(_ page: Page, for url: URL, in container: URL, now: Date) throws {
        let directory = directory(in: container)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = stem(for: url)
        try page.html.write(to: directory.appendingPathComponent("\(stem).html"), options: .atomic)
        let sidecar = Sidecar(finalURL: page.finalURL, textEncodingName: page.textEncodingName, storedAt: now)
        // Written last: a page is only there to take once this exists.
        try JSONEncoder().encode(sidecar).write(to: directory.appendingPathComponent("\(stem).json"), options: .atomic)
    }

    /// The page staged for `url`, which is removed: it is used once, and the
    /// capture that follows fetches the page for itself.
    public static func take(for url: URL, in container: URL, now: Date) -> Page? {
        let directory = directory(in: container)
        let stem = stem(for: url)
        let htmlURL = directory.appendingPathComponent("\(stem).html")
        let sidecarURL = directory.appendingPathComponent("\(stem).json")
        defer {
            try? FileManager.default.removeItem(at: htmlURL)
            try? FileManager.default.removeItem(at: sidecarURL)
        }
        guard let sidecarData = try? Data(contentsOf: sidecarURL),
              let sidecar = try? JSONDecoder().decode(Sidecar.self, from: sidecarData),
              now.timeIntervalSince(sidecar.storedAt) <= maximumAge,
              let html = try? Data(contentsOf: htmlURL)
        else { return nil }
        return Page(html: html, finalURL: sidecar.finalURL, textEncodingName: sidecar.textEncodingName)
    }

    /// Removes pages nobody came for: their link was deleted from the queue,
    /// or saved some other way first.
    public static func removeExpired(in container: URL, now: Date) {
        let directory = directory(in: container)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) > maximumAge {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

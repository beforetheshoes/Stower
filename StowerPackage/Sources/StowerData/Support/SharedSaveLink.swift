import Foundation

/// The link the share extension opens Stower with, to show what was just
/// shared: `stower://open?job=<the queued save's ID>`.
///
/// Both ends of it live here: the extension writes the link and the app reads
/// it.
public struct SharedSaveLink: Equatable, Sendable {
    public let jobID: UUID

    /// Debug builds have a scheme of their own, so that they never open the
    /// installed release.
    private static let schemes = ["stower", "stower-dev"]

    public init(jobID: UUID) {
        self.jobID = jobID
    }

    public init?(_ incomingURL: URL) {
        guard
            let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
            Self.schemes.contains(components.scheme?.lowercased() ?? ""),
            components.host?.lowercased() == "open",
            let rawID = components.queryItems?.first(where: { $0.name == "job" })?.value,
            let jobID = UUID(uuidString: rawID)
        else { return nil }
        self.jobID = jobID
    }

    public func url(scheme: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "job", value: jobID.uuidString)]
        return components.url
    }
}

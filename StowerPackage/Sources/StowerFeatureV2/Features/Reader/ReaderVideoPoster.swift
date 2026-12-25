import Foundation
import StowerData

/// The pictures YouTube shows for its videos, kept on the device so an
/// article has them offline.
///
/// They are saved with the article. One that is missing, because the article
/// was saved by an older version or on another device, is fetched the first
/// time the article is read.
struct ReaderVideoPoster: Sendable {
    /// The host a page asks for posters at, under the scheme its capture's
    /// saved resources are served from.
    static let host = "video"

    static func address(for id: String) -> String {
        "\(ReaderCaptureArchive.scheme)://\(host)/\(id)"
    }

    /// The video whose poster `url` asks for.
    static func videoID(from url: URL) -> String? {
        guard url.host() == host else { return nil }
        let id = url.lastPathComponent
        return YouTubeURLDetector.isValidVideoID(id) ? id : nil
    }

    static var live: ReaderVideoPoster {
        ReaderVideoPoster(directory: MediaResolutionClient.imageStorageDirectory) { url in
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await networkSession().data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            return data
        }
    }

    var directory: URL
    var download: @Sendable (URL) async throws -> Data

    static func filename(for id: String) -> String { "yt-\(id).jpg" }

    /// The picture for a video, from the device if it is there.
    @concurrent
    func image(for id: String) async -> Data? {
        guard YouTubeURLDetector.isValidVideoID(id) else { return nil }
        let file = directory.appendingPathComponent(Self.filename(for: id))
        if let saved = try? Data(contentsOf: file), !saved.isEmpty {
            return saved
        }
        // Not every video has the large one.
        for address in [YouTubeURLDetector.largeThumbnailURL(forID: id), YouTubeURLDetector.fallbackThumbnailURL(forID: id)] {
            guard let data = try? await download(address), !data.isEmpty else { continue }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return data
        }
        return nil
    }

    /// Saves the pictures for every YouTube video in a page about to be saved.
    func save(forVideosIn html: String) async {
        let page = ReaderVideoCard.replacingLinks(in: html)
        let ids = Set(page.matches(of: /data-yt-id="([\w-]{11})"/).map { String($0.output.1) })
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { _ = await image(for: id) }
            }
        }
    }
}

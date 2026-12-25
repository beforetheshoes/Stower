import CryptoKit
import Foundation

/// Stores the large animations of a capture's web archives as video.
///
/// One value serves one capture. Its two archives hold the same animations,
/// and each is converted once.
///
/// The result is an ordinary web archive. The address of the image stays the
/// same and only its bytes and type change, so WebKit, the reader and older
/// versions of Stower open it without knowing.
actor CaptureArchiveMedia {
    private var videos = [SHA256Digest: Data?]()

    /// The archive with its large GIFs stored as video, or `archive` itself
    /// when it has none.
    @concurrent
    nonisolated func compacted(_ archive: Data) async -> Data {
        guard archive.count >= AnimatedImageTranscoder.minimumByteCount,
              archive.contains(Data("GIF8".utf8)),
              var tree = WebArchiveTree(archive)
        else { return archive }
        var isChanged = false
        for index in tree.resources.indices {
            let resource = tree.resources[index]
            guard resource.data.count >= AnimatedImageTranscoder.minimumByteCount,
                  resource.data.starts(with: Data("GIF8".utf8)),
                  let video = await video(for: resource.data)
            else { continue }
            tree.replace(index, with: video, mimeType: AnimatedImageTranscoder.videoMIMEType)
            isChanged = true
        }
        return isChanged ? tree.data() ?? archive : archive
    }

    /// The same bytes, read from a file as they are needed. The file is
    /// already unlinked, and is gone when the data is.
    @concurrent
    static func mapped(_ data: Data) async throws -> Data {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("StowerArchive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return try Data(contentsOf: file, options: .alwaysMapped)
    }

    /// `gif` as video, or nil if it has to stay as it is.
    func video(for gif: Data) async -> Data? {
        let digest = SHA256.hash(data: gif)
        if let known = videos[digest] {
            return known
        }
        let video = await AnimatedImageTranscoder.video(fromGIF: gif)
        videos[digest] = video
        return video
    }
}

import Foundation
import WebKit

/// Makes the web archives of a capture without having all of a page's large
/// animations in memory at once.
///
/// WebKit collects everything an archive holds in the page's process, and
/// hands it over in several copies. So each large GIF is archived by itself
/// first and turned into video, and the page is then archived without them.
/// Their videos are added to the result.
///
/// One value serves one capture, whose reader page shows the same images as
/// the original.
@MainActor
final class PageArchiver {
    private let webView: WKWebView
    private let media = CaptureArchiveMedia()
    /// What to store for an image, by address.
    private var saved = [String: WebArchiveTree.Resource]()
    /// Images that turned out to be small.
    private var small = Set<String>()

    /// The largest archive WebKit was asked for, and how many it made.
    private(set) var largestArchiveByteCount = 0
    private(set) var archiveCount = 0

    nonisolated private static let heldSourceAttribute = "data-stower-held-src"
    private static let largeArchiveByteCount = 32 * 1_048_576

    init(webView: WKWebView) {
        self.webView = webView
    }

    /// The page as it stands, with its large animations stored as video. The
    /// page itself is left as it was.
    func archive() async throws -> Data {
        let animations = await animations()
        guard !animations.isEmpty else { return try await media.compacted(createWebArchive()) }
        do {
            try await hold(animations)
            for address in animations where saved[address] == nil && !small.contains(address) {
                try Task.checkCancellation()
                try await release([address])
                let archive = try await createWebArchive()
                try await hold([address])
                saved[address] = await stored(address, from: archive)
                if saved[address] == nil {
                    small.insert(address)
                }
            }
            try await release(animations.filter { saved[$0] == nil })
            let archive = try await media.compacted(createWebArchive())
            try await release(animations)
            return await Self.adding(animations.compactMap { saved[$0] }, to: archive)
        } catch {
            try? await release(animations)
            throw error
        }
    }

    /// The page as it stands, which `holding` made, with `pictures`.
    func archive(with pictures: [DrawnFigures.Picture]) async throws -> Data {
        let archive = try await archive()
        return await Self.adding(
            pictures.map { WebArchiveTree.Resource(url: $0.address, data: $0.data, mimeType: $0.mimeType) },
            to: archive
        )
    }

    /// `html` without the addresses of `pictures`, which WebKit would look
    /// for on the network, until they are archived with it.
    nonisolated static func holding(_ pictures: [DrawnFigures.Picture], in html: String) -> String {
        pictures.reduce(html) { html, picture in
            html.replacing(" src=\"\(picture.address)\"", with: " \(heldSourceAttribute)=\"\(picture.address)\"")
        }
    }

    /// What to store for the image at `address`, or nil to let WebKit
    /// archive it with the page.
    private func stored(_ address: String, from archive: Data) async -> WebArchiveTree.Resource? {
        guard let gif = await Self.animation(at: address, in: archive) else { return nil }
        if let video = await media.video(for: gif) {
            return WebArchiveTree.Resource(url: address, data: video, mimeType: AnimatedImageTranscoder.videoMIMEType)
        }
        return WebArchiveTree.Resource(url: address, data: gif, mimeType: "image/gif")
    }

    @concurrent
    private static func animation(at address: String, in archive: Data) async -> Data? {
        guard let resource = WebArchiveTree(archive)?.resources.first(where: { $0.url == address }),
              resource.data.count >= AnimatedImageTranscoder.minimumByteCount,
              resource.data.starts(with: Data("GIF8".utf8))
        else { return nil }
        return try? await CaptureArchiveMedia.mapped(resource.data)
    }

    @concurrent
    private static func adding(_ resources: [WebArchiveTree.Resource], to archive: Data) async -> Data {
        guard !resources.isEmpty, var tree = WebArchiveTree(archive) else { return archive }
        for resource in resources {
            tree.add(resource)
        }
        tree.replaceText(" \(heldSourceAttribute)=", with: " src=")
        return tree.data() ?? archive
    }

    // MARK: - The page

    /// The addresses of images that may be large animations. A page is not
    /// told how large another site's image is, so some will not be.
    private func animations() async -> [String] {
        let script = """
            const found = new Set();
            for (const image of document.images) {
              const address = image.src;
              if (!image.complete || image.srcset || address.includes('#')) continue;
              if (address.startsWith('data:') || !/gif/i.test(address)) continue;
              if (image.naturalWidth * image.naturalHeight < 40000) continue;
              const size = performance.getEntriesByName(address)[0]?.encodedBodySize ?? 0;
              if (size > 0 && size < smallest) continue;
              found.add(address);
            }
            return [...found];
            """
        let addresses = try? await run(script, ["smallest": AnimatedImageTranscoder.minimumByteCount])
        return addresses as? [String] ?? []
    }

    /// Puts stand-ins with no image in the place of the images at
    /// `addresses`. The images are kept, so that nothing is loaded again.
    private func hold(_ addresses: [String]) async throws {
        let script = """
            globalThis.stowerHeld ??= [];
            for (const image of [...document.images]) {
              if (!addresses.includes(image.src)) continue;
              const standIn = document.createElement('img');
              for (const attribute of image.attributes) {
                if (attribute.name === 'src') {
                  standIn.setAttribute(held, attribute.value);
                } else {
                  standIn.setAttributeNode(attribute.cloneNode());
                }
              }
              image.replaceWith(standIn);
              globalThis.stowerHeld.push({ image, standIn });
            }
            return true;
            """
        _ = try await run(script, ["addresses": addresses, "held": Self.heldSourceAttribute])
    }

    private func release(_ addresses: [String]) async throws {
        let script = """
            globalThis.stowerHeld = (globalThis.stowerHeld ?? []).filter(({ image, standIn }) => {
              if (!addresses.includes(image.src)) return true;
              standIn.replaceWith(image);
              return false;
            });
            return true;
            """
        _ = try await run(script, ["addresses": addresses])
    }

    /// Runs apart from the page's own scripts, which see only the changes
    /// to the document.
    private func run(_ script: String, _ arguments: [String: Any]) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .defaultClient)
    }

    /// The page as a web archive, held in a file and not in memory.
    private func createWebArchive() async throws -> Data {
        let archive = try await CaptureArchiveMedia.mapped(createWebArchiveData())
        archiveCount += 1
        largestArchiveByteCount = max(largestArchiveByteCount, archive.count)
        if archive.count >= Self.largeArchiveByteCount {
            // WebKit lets go of its own copies a moment after handing the
            // archive over. Working on it before then would add to them.
            try await Task.sleep(for: .milliseconds(500))
        }
        return archive
    }

    private func createWebArchiveData() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            webView.createWebArchiveData { result in continuation.resume(with: result) }
        }
    }
}

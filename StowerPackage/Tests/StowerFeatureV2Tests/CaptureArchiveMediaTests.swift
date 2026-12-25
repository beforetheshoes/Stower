import AVFoundation
import Foundation
import ImageIO
@testable import StowerFeature
import Testing
import UniformTypeIdentifiers
import WebKit

/// A synthetic animation. Noise compresses badly, so a few small frames are
/// already as large as a real screen recording.
///
/// Drawing one takes a while, so it is done away from the main actor. Every
/// test that shows a window or a web page would have to wait for it there.
enum GIFFixture {
    @concurrent
    static func gif(
        width: Int = 320,
        height: Int = 240,
        frames: Int = 16,
        loopCount: Int = 0,
        isTransparent: Bool = false
    ) async throws -> Data {
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil)
        )
        var gif = [CFString: Any]()
        gif[kCGImagePropertyGIFLoopCount] = loopCount
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: gif] as CFDictionary)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let bands = try #require(CGGradient(
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            colorComponents: [0.15, 0.15, 0.15, 1, 0.85, 0.85, 0.85, 1, 0.15, 0.15, 0.15, 1],
            locations: nil,
            count: 3
        ))
        for frame in 0..<frames {
            // Light and dark bands that move, under a new grain every time.
            context.setAlpha(1)
            context.drawLinearGradient(
                bands,
                start: CGPoint(x: -frame * 4, y: 0),
                end: CGPoint(x: width, y: height),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            context.setAlpha(0.24)
            context.draw(try grain(width: width, height: height), in: canvas)
            if isTransparent {
                context.clear(CGRect(x: 0, y: height - 10, width: width, height: 10))
            }
            let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 0.05]]
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), frame as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func grain(width: Int, height: Int) throws -> CGImage {
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }
}

enum WebArchiveFixture {
    struct Resource {
        var url: String
        var mimeType: String
        var data: Data
    }

    static func archive(html: String, resources: [Resource] = [], frame: [Resource] = []) throws -> Data {
        var plist = tree(html: html, resources: resources)
        if !frame.isEmpty {
            plist["WebSubframeArchives"] = [tree(html: "<p>Frame</p>", resources: frame)]
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    static func resources(in archive: Data) throws -> [Resource] {
        let plist = try PropertyListSerialization.propertyList(from: archive, format: nil)
        return resources(in: try #require(plist as? [String: Any]))
    }

    static func html(in archive: Data) throws -> String? {
        let plist = try PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any]
        let main = plist?["WebMainResource"] as? [String: Any]
        return (main?["WebResourceData"] as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func resources(in tree: [String: Any]) -> [Resource] {
        let own = (tree["WebSubresources"] as? [[String: Any]] ?? []).map {
            Resource(
                url: $0["WebResourceURL"] as? String ?? "",
                mimeType: $0["WebResourceMIMEType"] as? String ?? "",
                data: $0["WebResourceData"] as? Data ?? Data()
            )
        }
        return own + (tree["WebSubframeArchives"] as? [[String: Any]] ?? []).flatMap(resources(in:))
    }

    private static func tree(html: String, resources: [Resource]) -> [String: Any] {
        var main = [String: Any]()
        main["WebResourceData"] = Data(html.utf8)
        main["WebResourceURL"] = "https://example.com/post"
        main["WebResourceMIMEType"] = "text/html"
        main["WebResourceTextEncodingName"] = "UTF-8"
        var tree = [String: Any]()
        tree["WebMainResource"] = main
        tree["WebSubresources"] = resources.map { resource in
            var saved = [String: Any]()
            saved["WebResourceURL"] = resource.url
            saved["WebResourceMIMEType"] = resource.mimeType
            saved["WebResourceData"] = resource.data
            // WebKit records the server's own answer too, which names the
            // type a second time.
            saved["WebResourceResponse"] = Data("response".utf8)
            return saved
        }
        return tree
    }
}

/// Animated GIFs can be fifty times the size of the same clip as video. An
/// article with a handful of them was too large to save at all.
@Suite(.serialized)
struct CaptureArchiveMediaTests {
    @Test
    func aLargeAnimationBecomesAVideoOfTheSameSizeAndLength() async throws {
        let gif = try await GIFFixture.gif()
        #expect(gif.count > AnimatedImageTranscoder.minimumByteCount)
        let video = try #require(await AnimatedImageTranscoder.video(fromGIF: gif))
        #expect(video.count < gif.count / 4)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try video.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let tracks = try await asset.load(.tracks)
        #expect(tracks.map(\.mediaType) == [.video])
        let size = try await tracks.first?.load(.naturalSize)
        #expect(size == CGSize(width: 320, height: 240))
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 0.8) < 0.05)
    }

    @Test
    func imagesAVideoCannotStandInForAreLeftAlone() async throws {
        let small = try await GIFFixture.gif(width: 20, height: 20, frames: 3)
        #expect(await AnimatedImageTranscoder.video(fromGIF: small) == nil)
        let transparent = try await GIFFixture.gif(isTransparent: true)
        #expect(transparent.count > AnimatedImageTranscoder.minimumByteCount)
        #expect(await AnimatedImageTranscoder.video(fromGIF: transparent) == nil)
        // It is meant to stop on its last frame.
        let playsTwice = try await GIFFixture.gif(loopCount: 2)
        #expect(await AnimatedImageTranscoder.video(fromGIF: playsTwice) == nil)
        let still = try await GIFFixture.gif(width: 1400, height: 1000, frames: 1)
        #expect(await AnimatedImageTranscoder.video(fromGIF: still) == nil)
        #expect(await AnimatedImageTranscoder.video(fromGIF: Data(repeating: 1, count: 2_000_000)) == nil)
    }

    @Test
    func onlyLargeAnimationsInAnArchiveAreReplaced() async throws {
        let large = try await GIFFixture.gif()
        let small = try await GIFFixture.gif(width: 20, height: 20, frames: 3)
        let archive = try WebArchiveFixture.archive(
            html: "<p>Text</p>",
            resources: [
                .init(url: "https://example.com/large.gif", mimeType: "image/gif", data: large),
                .init(url: "https://example.com/small.gif", mimeType: "image/gif", data: small),
                .init(url: "https://example.com/style.css", mimeType: "text/css", data: Data("a{}".utf8)),
            ],
            frame: [.init(url: "https://example.com/large.gif", mimeType: "image/gif", data: large)]
        )
        let compacted = await CaptureArchiveMedia().compacted(archive)
        #expect(compacted.count < archive.count / 4)

        let resources = try WebArchiveFixture.resources(in: compacted)
        #expect(resources.map(\.url).map { $0.split(separator: "/").last } == ["large.gif", "small.gif", "style.css", "large.gif"])
        #expect(resources.map(\.mimeType) == ["video/mp4", "image/gif", "text/css", "video/mp4"])
        #expect(resources.dropFirst().first?.data == small)
        #expect(resources.first?.data == resources.last?.data)
    }

    @Test
    func anArchiveWithNothingToReplaceIsUnchanged() async throws {
        let archive = try WebArchiveFixture.archive(
            html: "<p>Text</p>",
            resources: [.init(url: "https://example.com/a.jpg", mimeType: "image/jpeg", data: Data(repeating: 7, count: 2_000_000))]
        )
        #expect(await CaptureArchiveMedia().compacted(archive) == archive)
        let other = Data(repeating: 1, count: 2_000_000)
        #expect(await CaptureArchiveMedia().compacted(other) == other)
    }

    /// The page still says `<img src="….gif">`. Both ways Stower opens a
    /// capture have to draw the video there, with no network.
    @MainActor
    @Test(arguments: [true, false])
    func anImageElementShowsTheVideo(unpacked: Bool) async throws {
        let archive = try WebArchiveFixture.archive(
            html: #"<!doctype html><p>Text</p><img src="https://example.com/clip.gif">"#,
            resources: [.init(url: "https://example.com/clip.gif", mimeType: "image/gif", data: try await GIFFixture.gif())]
        )
        let compacted = await CaptureArchiveMedia().compacted(archive)
        #expect(try WebArchiveFixture.resources(in: compacted).map(\.mimeType) == ["video/mp4"])

        let handler = ReaderCaptureSchemeHandler()
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[try #require(URLScheme(ReaderCaptureArchive.scheme))] = handler
        let page = WebPage(configuration: configuration)
        var body = compacted
        if unpacked {
            let reader = try #require(ReaderCaptureArchive.unpackNow(compacted))
            handler.serve(reader.resources)
            body = Data(reader.html.utf8)
        }
        for try await event in page.load(
            body,
            mimeType: unpacked ? "text/html" : "application/x-webarchive",
            characterEncoding: .utf8,
            baseURL: try #require(URL(string: "https://example.com/post"))
        ) where event == .finished {
            break
        }
        let size = try await page.callJavaScript(
            "const i = document.images[0]; await i.decode().catch(() => {}); return `${i.naturalWidth}x${i.naturalHeight}`;"
        )
        #expect(size as? String == "320x240")
    }
}

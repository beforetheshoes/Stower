import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// Turns a large animated GIF into a short silent video.
///
/// GIF stores every frame almost whole: a five-second clip can take 50 MB,
/// and the same clip as video a twentieth of that. WebKit plays a video in
/// an `<img>` the way it plays a GIF, by itself and without end, so the page
/// that shows it needs no change.
enum AnimatedImageTranscoder {
    /// GIFs smaller than this are kept as they are.
    static let minimumByteCount = 1_048_576
    static let videoMIMEType = "video/mp4"

    private static let maximumDimension = 1920.0
    private static let bitsPerPixel = 0.25

    /// Returns nil when the image should stay as it is: it is small, does not
    /// move, stops after a few loops, or has transparent parts, which this
    /// kind of video cannot hold.
    @concurrent
    static func video(fromGIF data: Data) async -> Data? {
        guard data.count >= minimumByteCount,
              data.starts(with: Data("GIF8".utf8)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              loopsForever(source)
        else { return nil }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 1, let size = videoSize(source) else { return nil }

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("StowerAnimation-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        guard await write(source, frameCount: frameCount, size: size, to: output),
              let video = try? Data(contentsOf: output),
              video.count < data.count
        else { return nil }
        return video
    }

    private static func write(_ source: CGImageSource, frameCount: Int, size: CGSize, to output: URL) async -> Bool {
        let delays = (0..<frameCount).map { delay(source, frame: $0) }
        let framesPerSecond = Double(frameCount) / delays.reduce(0, +)
        guard let writer = try? AVAssetWriter(outputURL: output, fileType: .mp4) else { return false }
        writer.shouldOptimizeForNetworkUse = true
        var settings = [String: Any]()
        settings[AVVideoCodecKey] = AVVideoCodecType.h264
        settings[AVVideoWidthKey] = Int(size.width)
        settings[AVVideoHeightKey] = Int(size.height)
        settings[AVVideoCompressionPropertiesKey] = [
            AVVideoAverageBitRateKey: Int(size.width * size.height * framesPerSecond * bitsPerPixel)
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        guard writer.canAdd(input) else { return false }
        let receiver = writer.inputPixelBufferReceiver(
            for: input,
            pixelBufferAttributes: CVPixelBufferCreationAttributes(
                pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                size: CVImageSize(width: Int(size.width), height: Int(size.height))
            )
        )
        do {
            try writer.start()
            writer.startSession(atSourceTime: .zero)
            var elapsed = 0.0
            // One frame at a time: the encoder takes the next only once it
            // has room, so the whole animation is never in memory.
            for frame in 0..<frameCount {
                try Task.checkCancellation()
                guard let pool = receiver.pixelBufferPool,
                      let buffer = try opaqueBuffer(source, frame: frame, pool: pool)
                else {
                    writer.cancelWriting()
                    return false
                }
                try await receiver.append(buffer, with: CMTime(seconds: elapsed, preferredTimescale: 600))
                elapsed += delays[frame]
            }
            receiver.finish()
            writer.endSession(atSourceTime: CMTime(seconds: elapsed, preferredTimescale: 600))
            await writer.finishWriting()
            return writer.status == .completed
        } catch {
            writer.cancelWriting()
            return false
        }
    }

    /// Draws one frame. Returns nil if any of it is transparent.
    private static func opaqueBuffer(
        _ source: CGImageSource,
        frame: Int,
        pool: CVMutablePixelBuffer.Pool
    ) throws -> CVReadOnlyPixelBuffer? {
        var buffer = try pool.makeMutablePixelBuffer()
        let isOpaque = buffer.accessUnsafeMutableRawPlaneBytes { planes in
            autoreleasepool {
                guard let plane = planes.first else { return false }
                return draw(
                    source,
                    frame: frame,
                    into: plane.bytes,
                    size: plane.properties.size,
                    rowBytes: plane.properties.bytesPerRow
                )
            }
        }
        return isOpaque ? CVReadOnlyPixelBuffer(buffer) : nil
    }

    private static func draw(
        _ source: CGImageSource,
        frame: Int,
        into pixels: UnsafeMutableRawBufferPointer,
        size: CVImageSize,
        rowBytes: Int
    ) -> Bool {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, frame, options),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: pixels.baseAddress,
                  width: size.width,
                  height: size.height,
                  bitsPerComponent: 8,
                  bytesPerRow: rowBytes,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return false }
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        context.clear(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        for row in 0..<size.height {
            // Scaling can leave an edge a shade short of solid.
            for alpha in stride(from: row * rowBytes + 3, to: row * rowBytes + size.width * 4, by: 4)
            where pixels[alpha] < 250 {
                return false
            }
        }
        return true
    }

    private static func videoSize(_ source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width >= 16, height >= 16
        else { return nil }
        let scale = min(1, maximumDimension / max(width, height))
        // The encoder takes even sizes only.
        return CGSize(width: ((width * scale) / 2).rounded(.down) * 2, height: ((height * scale) / 2).rounded(.down) * 2)
    }

    private static func loopsForever(_ source: CGImageSource) -> Bool {
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        return gif?[kCGImagePropertyGIFLoopCount] as? Int == 0
    }

    private static func delay(_ source: CGImageSource, frame: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, frame, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
        // Browsers show a frame that asks for no time at all for a tenth
        // of a second.
        return delay > 0.01 ? delay : 0.1
    }
}

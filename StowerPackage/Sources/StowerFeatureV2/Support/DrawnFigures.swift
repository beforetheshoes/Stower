import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// Saves what a page draws itself as pictures.
///
/// Reader View shows an article without the page's scripts and styles. Text
/// and photos survive that. A chart drawn on a canvas, a map made of coloured
/// boxes, or a scene that changes as the text scrolls past it does not: it
/// was missing, and only its labels stayed, as stray lines of text. Nor does
/// what another site draws in a frame, of which only a link stayed. While the
/// page is still running in the capture view, each one is scrolled to as a
/// reader would, and photographed.
@MainActor
final class DrawnFigures {
    struct Picture: Equatable {
        var address: String
        var data: Data
        var mimeType: String
    }

    /// The page with pictures in the place of its drawings.
    struct Page {
        var html: String
        let pictures: [Picture]
        /// Whether time ran out before everything had been photographed.
        var isPartial: Bool
    }

    /// Where the pictures say they are from. The name can never belong to a
    /// site, so nothing is ever asked for there.
    nonisolated static let host = "figures.stower.invalid"

    nonisolated static func isDrawn(_ address: String) -> Bool {
        address.hasPrefix("https://\(host)/")
    }

    /// The picture at `address`, from the saved copy of the item it is in.
    @concurrent
    nonisolated static func savedPicture(at address: URL, for itemID: UUID) async throws -> Data? {
        guard isDrawn(address.absoluteString),
              let archive = ArticleCapturePackage.archiveURL(for: itemID, original: false)
        else { return nil }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        return WebArchiveTree(data)?.resources.first { $0.url == address.absoluteString }?.data
    }

    /// The width drawings are laid out at. At the width of the capture view a
    /// chart's labels would be too small to read on a phone.
    private static let narrow = CGSize(width: 480, height: 900)
    private static let wide = CGSize(width: 1024, height: 1366)
    private static let tallest = 3000.0
    private static let mostPictures = 100

    /// The script that lets a page draw while it is not on a screen.
    static func framesScript() -> WKUserScript? {
        script(named: "PageFrames").map {
            WKUserScript(source: $0, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        }
    }

    private static func script(named name: String) -> String? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private let webView: WKWebView
    private var size = CGSize.zero
    /// How many drawings never stood still.
    private var restless = 0
    /// Whether any of the drawings is in a frame.
    private var hasFrames = false
    /// Points of the view to a point of the page, so that pictures are sharp
    /// on a Mac whose own screen is not.
    private var zoom = 1.0

    init(webView: WKWebView) {
        self.webView = webView
    }

    /// Shows the story when the page hides it until a button is pressed. Returns
    /// whether it did.
    func revealStory() async -> Bool {
        guard let source = Self.script(named: "DrawnFigures") else { return false }
        _ = try? await webView.evaluateJavaScript(source, in: nil, contentWorld: .defaultClient)
        return await call("reveal()") as? Bool ?? false
    }

    /// Photographs the page's drawings. Returns nil when it has none.
    func photograph(within limit: Duration = .seconds(25)) async -> Page? {
        let deadline = ContinuousClock.now.advanced(by: limit)
        guard let places = await call("look()") as? Int, places > 0 else { return nil }
        for place in 0..<places where ContinuousClock.now < deadline {
            _ = await call("visit(place)", ["place": place])
            await advance(for: .milliseconds(40), rounds: 1)
        }
        await advance(for: .milliseconds(200))
        let patience = min(deadline, ContinuousClock.now.advanced(by: .seconds(5)))
        while await call("isLoading()") as? Bool == true, ContinuousClock.now < patience {
            await advance(for: .milliseconds(200))
        }
        guard let steps = await call("find()") as? [Int], !steps.isEmpty else { return nil }
        hasFrames = await call("hasFrames()") as? Bool ?? false
        let frame = webView.frame
        defer {
            webView.pageZoom = 1
            webView.frame = frame
        }
        let captureID = UUID().uuidString.lowercased()
        var pictures = [Picture]()
        var placed = [[String: Any]]()
        var isPartial = false
        drawings: for (drawing, count) in steps.enumerated() {
            var previous: Thumbnail?
            for step in 0..<max(count, 1) {
                guard ContinuousClock.now < deadline, pictures.count < Self.mostPictures, !Task.isCancelled else {
                    isPartial = true
                    break drawings
                }
                guard let shot = await shot(of: drawing, step: step), !shot.thumbnail.isBlank else { continue }
                // The scene did not change with this step.
                if let previous, previous.matches(shot.thumbnail) { continue }
                previous = shot.thumbnail
                guard let encoded = await Self.encoded(shot.image) else { continue }
                let address = "https://\(Self.host)/\(captureID)/\(pictures.count).\(encoded.fileExtension)"
                pictures.append(Picture(address: address, data: encoded.data, mimeType: encoded.mimeType))
                let place: [String: Any] = ["address": address, "drawing": drawing, "step": step]
                placed.append(place.merging(["width": shot.size.width, "height": shot.size.height]) { $1 })
            }
        }
        guard !pictures.isEmpty,
              let html = await call("place(pictures)", ["pictures": placed]) as? String
        else { return nil }
        return Page(html: html, pictures: pictures, isPartial: isPartial)
    }

    /// Lays the page out in a view of `size`, in points of the page.
    private func lay(out size: CGSize) async {
        guard size != self.size || webView.pageZoom != zoom else { return }
        let isRedrawn = size.width != self.size.width || webView.pageZoom != zoom
        self.size = size
        webView.pageZoom = zoom
        webView.frame.size = CGSize(width: size.width * zoom, height: size.height * zoom)
        if hasFrames, isRedrawn {
            // A chart in a frame draws itself again for the new width, says
            // how tall it is now, and fits itself to the height it is given.
            await advance(for: .milliseconds(1500), rounds: 50)
        } else {
            await advance(for: .milliseconds(100))
        }
    }

    // MARK: - Pictures

    private struct Shot {
        var image: CGImage
        var thumbnail: Thumbnail
        /// In points of the page.
        var size: CGSize
    }

    /// Photographs a drawing once it has stopped changing.
    private func shot(of drawing: Int, step: Int) async -> Shot? {
        guard var box = await fittingBox(of: drawing, step: step) else { return nil }
        var latest: Shot?
        // Some never do: one look is enough on a page of running machines.
        for _ in 0..<(restless < 3 ? 6 : 1) {
            guard let image = await snapshot(of: box) else { return latest }
            if zoom == 1, Double(image.width) < box.width * 1.9 {
                zoom = 2
                guard let sharper = await fittingBox(of: drawing, step: step) else { return nil }
                box = sharper
                continue
            }
            guard let thumbnail = Thumbnail(image) else { return latest }
            let isStill = latest?.thumbnail.matches(thumbnail) == true && !(hasFrames && thumbnail.isBlank)
            latest = Shot(image: image, thumbnail: thumbnail, size: box.size)
            if isStill {
                return latest
            }
            await advance(for: .milliseconds(120))
        }
        restless += 1
        return latest
    }

    /// Where a drawing is, in a view that all of it fits in.
    private func fittingBox(of drawing: Int, step: Int) async -> CGRect? {
        var size = Self.narrow
        for _ in 0..<3 {
            await lay(out: size)
            guard let box = await box(of: drawing, step: step) else { return nil }
            if box.isCutOff, size.width < Self.wide.width {
                size = Self.wide
            } else if box.frame.minY < 0 || box.frame.maxY > size.height, size.height < Self.tallest {
                // Not always for being too tall: a page can keep room for a
                // header that stays in place, and what it scrolls to is
                // lower by half of that.
                let needed = box.frame.height > size.height
                    ? box.frame.height + 2 * max(box.frame.minY, 0)
                    : size.height + 2 * max(-box.frame.minY, box.frame.maxY - size.height)
                size.height = min(needed + 80, Self.tallest)
            } else {
                return box.frame
            }
        }
        return await box(of: drawing, step: step)?.frame
    }

    private func box(of drawing: Int, step: Int) async -> (frame: CGRect, isCutOff: Bool)? {
        guard await call("approach(drawing, step)", ["drawing": drawing, "step": step]) as? Bool == true else { return nil }
        await advance(for: .milliseconds(120))
        guard let numbers = await call("uncover(drawing)", ["drawing": drawing]) as? [Double], numbers.count == 5 else { return nil }
        return (CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), numbers[4] == 1)
    }

    /// Lets the page draw for at least `duration`, and until its animations
    /// have ended. The waiting is done here since WebKit slows the timers
    /// of a page that is not on a screen to one tick a second.
    ///
    /// A chart can need several frames before there is anything to see. On a
    /// busy device each takes longer, so the page gets as many as it would
    /// have had otherwise, and not only the time.
    private func advance(for duration: Duration, rounds: Int = 12) async {
        let pause = Duration.milliseconds(30)
        let end = ContinuousClock.now.advanced(by: duration)
        for round in 1...rounds {
            try? await Task.sleep(for: pause)
            let isMoving = await call("advance()") as? Bool ?? false
            if !isMoving, pause * round >= duration, ContinuousClock.now >= end {
                return
            }
        }
    }

    /// WebKit does not answer when the app is not allowed to draw, as in the
    /// background, so it is given only so long.
    private func snapshot(of box: CGRect) async -> CGImage? {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = box.applying(CGAffineTransform(scaleX: zoom, y: zoom))
        // There is no screen to wait for.
        configuration.afterScreenUpdates = false
        return await withCheckedContinuation { continuation in
            let answer = SnapshotAnswer(continuation)
            let timeout = Task {
                try? await Task.sleep(for: .seconds(4))
                answer.give(nil)
            }
            webView.takeSnapshot(with: configuration) { image, _ in
                timeout.cancel()
                #if canImport(UIKit)
                answer.give(image?.cgImage)
                #else
                answer.give(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #endif
            }
        }
    }

    /// Calls a function of `DrawnFigures.js`.
    private func call(_ function: String, _ arguments: [String: Any] = [:]) async -> Any? {
        try? await webView.callAsyncJavaScript(
            "return stowerFigures.\(function)",
            arguments: arguments,
            contentWorld: .defaultClient
        )
    }

    private struct Encoded {
        var data: Data
        var mimeType: String
        var fileExtension: String
    }

    /// A chart is smallest, and sharpest, as a PNG. A scene with textures in
    /// it is many times larger that way.
    @concurrent
    private static func encoded(_ image: CGImage) async -> Encoded? {
        func data(as type: UTType, _ options: [CFString: Any] = [:]) -> Data? {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            return CGImageDestinationFinalize(destination) ? output as Data : nil
        }
        guard let png = data(as: .png) else { return nil }
        if png.count > 250_000,
           let jpeg = data(as: .jpeg, [kCGImageDestinationLossyCompressionQuality: 0.85]), jpeg.count < png.count {
            return Encoded(data: jpeg, mimeType: "image/jpeg", fileExtension: "jpg")
        }
        return Encoded(data: png, mimeType: "image/png", fileExtension: "png")
    }
}

/// Takes the first answer to a request for a snapshot, and no other.
@MainActor
private final class SnapshotAnswer {
    private var continuation: CheckedContinuation<CGImage?, Never>?

    init(_ continuation: CheckedContinuation<CGImage?, Never>) {
        self.continuation = continuation
    }

    func give(_ image: CGImage?) {
        continuation?.resume(returning: image)
        continuation = nil
    }
}

extension DrawnFigures {
    /// A picture made small, to tell whether it shows anything, and whether
    /// it shows something else than another does.
    struct Thumbnail {
        private static let side = 200
        private let pixels: [UInt8]

        init?(_ image: CGImage) {
            var pixels = [UInt8](repeating: 255, count: Self.side * Self.side * 4)
            guard let context = CGContext(
                data: &pixels,
                width: Self.side,
                height: Self.side,
                bitsPerComponent: 8,
                bytesPerRow: Self.side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
            self.pixels = pixels
        }

        /// Whether nearly all of it is one colour.
        var isBlank: Bool {
            var counts = [Int: Int]()
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let color = (Int(pixels[index]) / 12) << 16 | (Int(pixels[index + 1]) / 12) << 8 | Int(pixels[index + 2]) / 12
                counts[color, default: 0] += 1
            }
            let most = counts.values.max() ?? 0
            return Double(most) >= Double(Self.side * Self.side) * 0.997
        }

        func matches(_ other: Self) -> Bool {
            var different = 0
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let isDifferent = (0..<3).contains { abs(Int(pixels[index + $0]) - Int(other.pixels[index + $0])) > 16 }
                if isDifferent { different += 1 }
            }
            return different < Self.side * Self.side / 1000
        }
    }
}

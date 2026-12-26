import CoreGraphics
import Foundation
import ImageIO
import Testing

/// Reads the colours of a saved picture.
struct PictureColors {
    enum Name: CaseIterable {
        case red, green, blue, white, black

        var components: [Int] {
            switch self {
            case .red:
                [255, 0, 0]
            case .green:
                [0, 128, 0]
            case .blue:
                [0, 0, 255]
            case .white:
                [255, 255, 255]
            case .black:
                [0, 0, 0]
            }
        }
    }

    private let image: CGImage

    init(_ data: Data) throws {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// The colour nearest to the one at a place given as a part of the
    /// width, and of the height from the top.
    func at(x: Double, y: Double) -> Name? {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        let (width, height) = (Double(image.width), Double(image.height))
        context?.draw(image, in: CGRect(x: -(width * x).rounded(.down), y: -(height * (1 - y)).rounded(.down), width: width, height: height))
        func distance(_ name: Name) -> Int { zip(name.components, pixel).reduce(0) { $0 + abs($1.0 - Int($1.1)) } }
        return Name.allCases.min { distance($0) < distance($1) }
    }
}

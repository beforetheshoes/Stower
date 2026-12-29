import Foundation

/// Rewrites a captured page so that what it loads comes from its archive.
///
/// The page is walked tag by tag, because only a tag can say whether an
/// address is loaded, linked to, or simply written about: the text of an
/// article may well spell out the address of one of its own pictures.
struct ReaderCaptureMarkup {
    /// Where each saved resource is served, by the address it was saved from.
    let served: [String: String]

    private var input = [UInt8]()
    private var output = [UInt8]()
    private var position = 0
    /// Whether the tag being rewritten has a `src` the archive does not hold.
    private var loadsFromNetwork = false
    /// The size and `viewBox` of the tag being rewritten, for a drawing.
    private var hasWidth = false
    private var viewBox = ""
    /// Where the outermost drawing being walked ends.
    private var drawingEnd = 0
    private var line = ReaderLonePicture()
    private(set) var used = Set<String>()

    init(served: [String: String]) {
        self.served = served
    }

    /// The page with every reference to a saved resource pointing at the
    /// place it is served, and its content policy allowing `scheme`.
    mutating func rewrite(_ html: String, allowing scheme: String) -> String {
        input = Array(html.utf8)
        output = []
        output.reserveCapacity(input.count)
        position = 0
        used = []
        drawingEnd = 0
        line = ReaderLonePicture()

        while position < input.count {
            guard input[position] == Self.lessThan else {
                let end = input[position...].firstIndex(of: Self.lessThan) ?? input.count
                line.passed(text: string(position, end))
                copy(upTo: end)
                continue
            }
            if matches("<!--") {
                copy(through: "-->")
            } else if position + 1 < input.count, Self.isLetter(input[position + 1]) {
                rewriteTag(allowing: scheme)
            } else if matches("</") {
                copyClosingTag()
            } else {
                copy(upTo: position + 1)
            }
        }
        // swiftlint:disable:next optional_data_string_conversion
        return String(decoding: output, as: UTF8.self)
    }

    // MARK: - Tags

    /// Marks the picture that was alone on the line a tag ends, if any.
    private mutating func passLine(tag name: String, isClosing: Bool = false) {
        guard let place = line.passed(tag: name, isClosing: isClosing) else { return }
        output.insert(contentsOf: Array(" \(ReaderLonePicture.attribute)".utf8), at: place)
    }

    private func nameEnd(from start: Int) -> Int {
        input[start...].firstIndex { Self.isSpace($0) || $0 == Self.slash || $0 == Self.greaterThan } ?? input.count
    }

    private mutating func copyClosingTag() {
        let start = position + 2
        passLine(tag: string(start, nameEnd(from: start)).lowercased(), isClosing: true)
        copy(through: ">")
    }

    private mutating func rewriteTag(allowing scheme: String) {
        let nameEnd = nameEnd(from: position + 1)
        let name = string(position + 1, nameEnd).lowercased()
        passLine(tag: name)
        copy(upTo: nameEnd)
        loadsFromNetwork = false
        hasWidth = false
        viewBox = ""
        while position < input.count, input[position] != Self.greaterThan {
            if Self.isSpace(input[position]) || input[position] == Self.slash {
                copy(upTo: position + 1)
            } else {
                rewriteAttribute(ofTag: name, allowing: scheme)
            }
        }
        guard position < input.count else { return }
        // The page is shown once it has loaded, and a picture the capture
        // could not save is still out on the network, perhaps on a server
        // that never answers. One that loads lazily is not waited for.
        if name == "img", loadsFromNetwork {
            output += Array(" loading=\"lazy\"".utf8)
        }
        if name == "img" {
            line.passed(pictureMarkedAt: output.count)
        }
        if name == "svg", position >= drawingEnd {
            drawingEnd = closingTag(name)
            if isUnsizedIcon(endingAt: drawingEnd) {
                output += Array(" width=\"1.25em\"".utf8)
            }
        }
        copy(upTo: position + 1)

        // What these hold is not markup.
        switch name {
        case "style":
            let end = closingTag(name)
            let css = string(position, end)
            output += Array(rewritingStyle(css).utf8)
            position = end
        case "script", "textarea", "title":
            copy(upTo: closingTag(name))
        default:
            break
        }
    }

    /// Whether the drawing here is one of the site's icons, saved without the
    /// style sheet that kept it small. Articles captured before icons were
    /// measured have them, each drawn as wide as the page.
    private func isUnsizedIcon(endingAt end: Int) -> Bool {
        guard !hasWidth else { return false }
        let sides = viewBox.split { $0 == "," || $0.isWhitespace }.compactMap { Double($0) }
        guard sides.count == 4, max(sides[2], sides[3]) <= RenderedArticleExtractor.largestIconSide else { return false }
        // Charts are labelled; an icon is only shapes.
        let drawing = string(position, end)
        return !drawing.contains("<text") && !drawing.contains("<image")
    }

    private mutating func rewriteAttribute(ofTag tag: String, allowing scheme: String) {
        let start = position
        let nameEnd = input[(start + 1)...].firstIndex {
            Self.isSpace($0) || $0 == Self.slash || $0 == Self.greaterThan || $0 == Self.equals
        } ?? input.count
        let name = string(start, nameEnd).lowercased()

        var valueStart = nameEnd
        while valueStart < input.count, Self.isSpace(input[valueStart]) { valueStart += 1 }
        guard valueStart < input.count, input[valueStart] == Self.equals else {
            if name == "crossorigin" {
                position = nameEnd
            } else {
                copy(upTo: nameEnd)
            }
            return
        }
        valueStart += 1
        while valueStart < input.count, Self.isSpace(input[valueStart]) { valueStart += 1 }

        var valueEnd: Int
        var end: Int
        if valueStart < input.count, input[valueStart] == Self.quote || input[valueStart] == Self.apostrophe {
            let mark = input[valueStart]
            valueStart += 1
            valueEnd = input[valueStart...].firstIndex(of: mark) ?? input.count
            end = min(valueEnd + 1, input.count)
        } else {
            valueEnd = input[min(valueStart, input.count)...]
                .firstIndex { Self.isSpace($0) || $0 == Self.greaterThan } ?? input.count
            end = valueEnd
        }

        // Decided for the whole tag once its attributes are known.
        if name == "loading", tag == "img" {
            position = end
            return
        }
        // A saved resource is not on the page's origin, so an image that
        // asks for a cross-origin check would fail it.
        if name == "crossorigin" {
            position = end
            return
        }
        copy(upTo: valueStart)
        let value = string(valueStart, valueEnd)
        if name == "width" {
            hasWidth = true
        } else if name == "viewbox" {
            viewBox = value
        }
        if let rewritten = rewriting(value, of: name, in: tag, allowing: scheme) {
            output += Array(rewritten.utf8)
            position = valueEnd
        } else if name == "src", value.lowercased().hasPrefix("http") {
            loadsFromNetwork = true
        }
        copy(upTo: end)
    }

    /// The new value of an attribute, or nil when it stays as it is.
    private mutating func rewriting(
        _ value: String,
        of name: String,
        in tag: String,
        allowing scheme: String
    ) -> String? {
        switch name {
        case "src", "poster", "background":
            return servedAddress(for: value)
        case "href", "xlink:href":
            // Everywhere else an `href` is a link, which should still lead
            // to where the image lives.
            return tag == "image" || tag == "feimage" ? servedAddress(for: value) : nil
        case "srcset":
            return rewritingSourceSet(value)
        case "style":
            return rewritingStyle(value)
        case "content" where tag == "meta":
            return Self.policy(value, allowing: scheme)
        default:
            return nil
        }
    }

    /// The page's own content policy names the schemes its media may come
    /// from; the saved resources' scheme has to be one of them.
    private static func policy(_ value: String, allowing scheme: String) -> String {
        ["img-src", "media-src", "font-src"].reduce(value) { policy, directive in
            policy.replacingOccurrences(of: "\(directive) https:", with: "\(directive) \(scheme): https:")
        }
    }

    // MARK: - Addresses

    /// Where the resource at `address` is served. A fragment picks out part
    /// of a resource and is not part of what it was saved as.
    private mutating func servedAddress(for address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let resource = parts.first, !resource.isEmpty else { return nil }
        // Serialized HTML writes `&` as `&amp;`; a style can have it either way.
        let written = String(resource)
        guard let place = served[written] ?? served[written.replacingOccurrences(of: "&amp;", with: "&")] else {
            return nil
        }
        used.insert(place)
        return parts.count > 1 ? "\(place)#\(parts[1])" : place
    }

    /// `srcset` is a list of addresses, each with an optional size. A comma
    /// can be part of an address, so only one that ends it separates.
    private mutating func rewritingSourceSet(_ value: String) -> String {
        var result = ""
        var rest = value[...]
        while !rest.isEmpty {
            let gap = rest.prefix { $0.isWhitespace || $0 == "," }
            result += gap
            rest = rest.dropFirst(gap.count)
            var address = rest.prefix { !$0.isWhitespace }
            rest = rest.dropFirst(address.count)
            let endsCandidate = address.last == ","
            while address.last == "," { address = address.dropLast() }
            result += servedAddress(for: String(address)) ?? String(address)
            if endsCandidate {
                result += ","
            } else {
                let descriptor = rest.prefix { $0 != "," }
                result += descriptor
                rest = rest.dropFirst(descriptor.count)
            }
        }
        return result
    }

    /// Points each `url(…)` in a style sheet or `style` attribute.
    private mutating func rewritingStyle(_ css: String) -> String {
        var result = ""
        var rest = css[...]
        while let opening = rest.range(of: "url(", options: .caseInsensitive) {
            result += rest[..<opening.upperBound]
            rest = rest[opening.upperBound...]
            let gap = rest.prefix(while: \.isWhitespace)
            result += gap
            rest = rest.dropFirst(gap.count)
            let mark = ["\"", "'", "&quot;", "&#39;"].first { rest.hasPrefix($0) }
            if let mark {
                result += mark
                rest = rest.dropFirst(mark.count)
            }
            guard let closing = rest.range(of: mark ?? ")") else { break }
            let address = String(rest[..<closing.lowerBound])
            result += servedAddress(for: address) ?? address
            rest = rest[closing.lowerBound...]
        }
        return result + rest
    }

    // MARK: - Bytes

    private static let lessThan = UInt8(ascii: "<")
    private static let greaterThan = UInt8(ascii: ">")
    private static let slash = UInt8(ascii: "/")
    private static let equals = UInt8(ascii: "=")
    private static let quote = UInt8(ascii: "\"")
    private static let apostrophe = UInt8(ascii: "'")

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (0x09...0x0D).contains(byte)
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (0x61...0x7A).contains(byte | 0x20)
    }

    private func string(_ start: Int, _ end: Int) -> String {
        // swiftlint:disable:next optional_data_string_conversion
        String(decoding: input[start..<end], as: UTF8.self)
    }

    /// Whether `text`, in lowercase, is next at `index`, in any case.
    private func matches(_ text: StaticString, at index: Int? = nil) -> Bool {
        matches(Array("\(text)".utf8), at: index ?? position)
    }

    private func matches(_ bytes: [UInt8], at index: Int) -> Bool {
        guard index + bytes.count <= input.count else { return false }
        return bytes.indices.allSatisfy { offset in
            let byte = input[index + offset]
            return (0x41...0x5A).contains(byte) ? byte | 0x20 == bytes[offset] : byte == bytes[offset]
        }
    }

    private func closingTag(_ name: String) -> Int {
        let bytes = Array("</\(name)".utf8)
        var index = position
        while let next = input[index...].firstIndex(of: Self.lessThan) {
            if matches(bytes, at: next) {
                return next
            }
            index = next + 1
        }
        return input.count
    }

    private mutating func copy(upTo end: Int) {
        output += input[position..<end]
        position = end
    }

    private mutating func copy(through ending: String) {
        let bytes = Array(ending.utf8)
        var index = position
        while index < input.count {
            if matches(bytes, at: index) {
                copy(upTo: index + bytes.count)
                return
            }
            index += 1
        }
        copy(upTo: input.count)
    }
}

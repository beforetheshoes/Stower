import Foundation

/// A web archive taken apart so its saved resources can be changed.
struct WebArchiveTree {
    struct Resource {
        let url: String
        let data: Data
        let mimeType: String

        var isMedia: Bool {
            ["image/", "video/", "audio/"].contains { mimeType.hasPrefix($0) }
        }
    }

    private enum Key {
        static let main = "WebMainResource"
        static let subresources = "WebSubresources"
        static let frames = "WebSubframeArchives"
        static let url = "WebResourceURL"
        static let data = "WebResourceData"
        static let mimeType = "WebResourceMIMEType"
        static let response = "WebResourceResponse"
    }

    private struct Page {
        /// The archive's own entries, without the resources and frames.
        var entries: [String: Any]
        var resources: [[String: Any]]
        var frames: [Self]

        init(_ plist: [String: Any]) {
            entries = plist
            resources = entries.removeValue(forKey: Key.subresources) as? [[String: Any]] ?? []
            frames = (entries.removeValue(forKey: Key.frames) as? [[String: Any]] ?? []).map(Self.init)
        }

        /// The bytes of a property list value, where they are. Both a cast
        /// and `Data(referencing:)` copy them, and there can be hundreds of
        /// megabytes.
        static func bytes(_ value: Any?) -> Data? {
            guard let data = value as? NSData else { return nil }
            guard !data.isEmpty else { return Data() }
            return Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: data.bytes),
                count: data.count,
                // Holds on to the value for as long as its bytes are used.
                deallocator: .custom { _, _ in withExtendedLifetime(data) {} }
            )
        }

        /// Calls `body` with every saved resource, keeping what it returns.
        mutating func update(_ body: ([String: Any]) -> [String: Any]?) {
            resources = resources.compactMap(body)
            for index in frames.indices {
                frames[index].update(body)
            }
        }

        /// Calls `body` with the text of the page and of every frame in it.
        mutating func updateText(_ body: (Data) -> Data) {
            if var main = entries[Key.main] as? [String: Any], let data = Self.bytes(main[Key.data]) {
                main[Key.data] = body(data)
                entries[Key.main] = main
            }
            for index in frames.indices {
                frames[index].updateText(body)
            }
        }

        var plist: [String: Any] {
            var plist = entries
            if !resources.isEmpty { plist[Key.subresources] = resources }
            if !frames.isEmpty { plist[Key.frames] = frames.map(\.plist) }
            return plist
        }
    }

    private var page: Page
    /// Every saved resource, in frames too.
    private(set) var resources: [Resource]

    /// Returns nil when `archive` is not a web archive.
    init?(_ archive: Data) {
        guard let plist = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? [String: Any],
              plist[Key.main] is [String: Any]
        else { return nil }
        page = Page(plist)
        resources = []
        readResources()
    }

    func data() -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: page.plist, format: .binary, options: 0)
    }

    mutating func replace(_ index: Int, with data: Data, mimeType: String) {
        resources[index] = Resource(url: resources[index].url, data: data, mimeType: mimeType)
        var position = 0
        page.update { resource in
            defer { position += 1 }
            guard position == index else { return resource }
            var resource = resource
            resource[Key.data] = data
            resource[Key.mimeType] = mimeType
            // The server's answer describes the bytes that were replaced.
            resource[Key.response] = nil
            return resource
        }
    }

    /// Adds a resource to the page itself.
    mutating func add(_ resource: Resource) {
        var entry = [String: Any]()
        entry[Key.url] = resource.url
        entry[Key.data] = resource.data
        entry[Key.mimeType] = resource.mimeType
        page.resources.append(entry)
        readResources()
    }

    /// Replaces `text` wherever the markup of the page has it.
    mutating func replaceText(_ text: String, with replacement: String) {
        page.updateText { data in
            var data = data
            while let found = data.range(of: Data(text.utf8)) {
                data.replaceSubrange(found, with: Data(replacement.utf8))
            }
            return data
        }
    }

    /// Removes resources, largest first, until the archive takes up no more
    /// than `limit`. Pictures and other media go first, then what else the
    /// page loaded, then pictures written into the page itself. The text of
    /// the page always stays. Returns nil if even that is too much.
    static func trimmed(_ archive: Data, to limit: Int) -> Data? {
        guard archive.count > limit else { return archive }
        guard var tree = WebArchiveTree(archive) else { return nil }
        var excess = archive.count - limit
        var dropped = Set<Int>()
        let largestFirst = tree.resources.indices.sorted {
            let (first, second) = (tree.resources[$0], tree.resources[$1])
            return first.isMedia == second.isMedia ? first.data.count > second.data.count : first.isMedia
        }
        for index in largestFirst where excess > 0 {
            dropped.insert(index)
            excess -= tree.resources[index].data.count
        }
        tree.remove(dropped)
        if excess > 0 {
            tree.page.updateText(withoutInlineData)
        }
        guard let data = tree.data(), data.count <= limit else { return nil }
        return data
    }

    /// How much of `archive` is the text of its pages, which trimming keeps.
    static func textByteCount(_ archive: Data) -> Int {
        guard var tree = WebArchiveTree(archive) else { return archive.count }
        var count = 0
        tree.page.updateText { text in
            count += withoutInlineData(text).count
            return text
        }
        return count
    }

    /// Empties the long `data:` addresses in markup or JSON.
    static func withoutInlineData(_ text: Data) -> Data {
        let marker = Data("data:".utf8)
        let ends = Set("\"'<>) \n\t".utf8)
        let shortest = 4096
        var output = Data()
        var position = text.startIndex
        while let found = text.range(of: marker, in: position..<text.endIndex) {
            let end = text[found.upperBound...].firstIndex(where: ends.contains) ?? text.endIndex
            output.append(text[position..<found.upperBound])
            // An empty one is a valid address, of nothing.
            output.append(end - found.upperBound >= shortest ? Data(",".utf8) : text[found.upperBound..<end])
            position = end
        }
        output.append(text[position...])
        return output
    }

    private mutating func remove(_ dropped: Set<Int>) {
        var position = 0
        page.update { resource in
            defer { position += 1 }
            return dropped.contains(position) ? nil : resource
        }
        readResources()
    }

    private mutating func readResources() {
        var found = [Resource]()
        page.update { resource in
            found.append(
                Resource(
                    url: resource[Key.url] as? String ?? "",
                    data: Page.bytes(resource[Key.data]) ?? Data(),
                    mimeType: resource[Key.mimeType] as? String ?? ""
                )
            )
            return resource
        }
        resources = found
    }
}

import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The one thing Stower saves from a share.
///
/// Files are scratch copies, each in a directory of its own, because what the
/// sharing app hands over can disappear as soon as it has been read.
/// `ShareIngestionClient.enqueue` removes that directory.
public enum SharedContent: Equatable, Sendable {
    case link(URL)
    case text(String, titleHint: String?, mode: TextImportMode)
    case pdf(URL)
    case epub(URL)
    case webPage(URL)
}

/// Reads what another app put in the share sheet.
///
/// Apps describe the same thing in many ways: a headline can arrive as plain
/// text, as rich text, or as `public.text`, which says only that it is some
/// kind of text and which `NSString` refuses to load. This asks for the item
/// itself, whatever it is, and works out what it was given.
public enum SharedItemLoader {
    public enum Failure: Error, Equatable, LocalizedError {
        case unsupported([String])
        case unreadable([String])

        public var errorDescription: String? {
            switch self {
            case .unsupported(let types):
                "Stower can't save this kind of item (\(types.joined(separator: ", ")))."
            case .unreadable(let types):
                "Stower couldn't read what was shared (\(types.joined(separator: ", ")))."
            }
        }
    }

    /// The attachments of `items`, best source first.
    ///
    /// On the Mac a shared piece of text arrives as the item's own text, with
    /// no attachment at all.
    public static func providers(in items: [NSExtensionItem]) -> [NSItemProvider] {
        let attachments = items.flatMap { $0.attachments ?? [] }
        guard attachments.isEmpty else { return attachments }
        return items
            .compactMap { $0.attributedContentText?.string }
            .map { NSItemProvider(object: $0 as NSString) }
    }

    /// The best thing to save from `providers`. If that can't be read, the
    /// next best is used.
    nonisolated(nonsending) public static func load(_ providers: [NSItemProvider]) async throws -> SharedContent {
        let candidates = providers
            .flatMap(Self.candidates)
            .enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element)
        let types = providers.flatMap(\.registeredTypeIdentifiers)
        guard !candidates.isEmpty else { throw Failure.unsupported(types) }
        for candidate in candidates {
            if let content = try? await candidate.load() {
                return content
            }
        }
        throw Failure.unreadable(types)
    }

    // MARK: - Choosing

    /// Best first. A document wins over the page it was found on, and a link
    /// wins over the headline or excerpt sent along with it.
    private enum Rank: Comparable {
        case document
        case file
        case link
        case plainText
        case text
        case html
    }

    private struct Candidate {
        var rank: Rank
        var provider: NSItemProvider
        var type: UTType

        nonisolated(nonsending) func load() async throws -> SharedContent {
            switch rank {
            case .document:
                try await SharedItemLoader.copyDocument(from: provider, as: type)
            case .file, .link, .plainText, .text, .html:
                try await SharedItemLoader.loadItem(from: provider, as: type)
            }
        }
    }

    private static func candidates(in provider: NSItemProvider) -> [Candidate] {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let isFile = types.contains { $0.conforms(to: .fileURL) }
        return types.compactMap { type in
            let rank: Rank
            if type.conforms(to: .pdf) || type.conforms(to: .epub) {
                rank = .document
            } else if type.conforms(to: .text) {
                rank = if isFile {
                    .file
                } else if type.conforms(to: .plainText) {
                    .plainText
                } else if type.conforms(to: .html) {
                    .html
                } else {
                    .text
                }
            } else if type.conforms(to: .fileURL) {
                rank = .file
            } else if type.conforms(to: .url), !isFile {
                rank = .link
            } else {
                return nil
            }
            return Candidate(rank: rank, provider: provider, type: type)
        }
    }

    // MARK: - Loading

    /// Documents are copied file to file and never held in memory, because an
    /// extension has little of it.
    nonisolated(nonsending) private static func copyDocument(
        from provider: NSItemProvider,
        as type: UTType
    ) async throws -> SharedContent {
        // The copy macOS hands over can be called just "PDF document.pdf".
        let isFile = provider.registeredTypeIdentifiers.contains(UTType.fileURL.identifier)
        let name = isFile ? await name(of: provider) : nil
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                // The file is gone once this returns, so copy it here.
                continuation.resume(with: Result {
                    guard let url else { throw error ?? Failure.unreadable([type.identifier]) }
                    return try document(at: url, type: type, name: name)
                })
            }
        }
    }

    nonisolated(nonsending) private static func loadItem(
        from provider: NSItemProvider,
        as type: UTType
    ) async throws -> SharedContent {
        let name = await name(of: provider)
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier) { item, error in
                // As above, a file has to be read before this returns.
                continuation.resume(with: Result {
                    guard let item else { throw error ?? Failure.unreadable([type.identifier]) }
                    return try content(of: item, type: type, name: name)
                })
            }
        }
    }

    /// The shared file's name. Not every app suggests one, but a file on disk
    /// always has one.
    nonisolated(nonsending) private static func name(of provider: NSItemProvider) async -> String? {
        if let name = provider.suggestedName {
            return name
        }
        guard provider.registeredTypeIdentifiers.contains(UTType.fileURL.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                let url = item as? URL ?? (item as? Data).flatMap(url(in:))
                continuation.resume(returning: url?.lastPathComponent)
            }
        }
    }

    // MARK: - Reading

    private static func content(
        of item: any NSSecureCoding,
        type: UTType,
        name: String?
    ) throws -> SharedContent {
        switch item {
        case let url as URL where url.isFileURL:
            return try contentOfFile(at: url, type: type)
        case let url as URL where url.scheme != nil:
            return .link(url)
        case let data as Data where type.conforms(to: .url):
            guard let url = url(in: data) else { throw Failure.unreadable([type.identifier]) }
            return try content(of: url as NSURL, type: type, name: name)
        case let data as Data:
            guard let value = unpacked(data) else { return try text(in: data, type: type, name: name) }
            return try content(of: value, type: type, name: name)
        case let string as String where type.conforms(to: .html):
            return try text(in: Data(string.utf8), type: type, name: name)
        case let string as String:
            return try classified(string, type: type, name: name)
        case let rich as NSAttributedString:
            return try classified(rich.string, type: type, name: name)
        default:
            throw Failure.unreadable([type.identifier])
        }
    }

    private static func url(in data: Data) -> URL? {
        guard isPacked(data) else { return URL(dataRepresentation: data, relativeTo: nil) }
        // A packed URL is a list of its string, the string of its base, and
        // its properties.
        let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
        let strings = (list ?? []).compactMap { $0 as? String }
        guard let string = strings.first else { return unpacked(data) as? URL }
        let base = strings.dropFirst().first.flatMap { URL(string: $0) }
        return URL(string: string, relativeTo: base)?.absoluteURL
    }

    /// A string or rich text that crossed over from the sharing app as an
    /// archive instead of as its characters.
    private static func unpacked(_ data: Data) -> (any NSSecureCoding)? {
        guard isPacked(data) else { return nil }
        let classes: [AnyClass] = [NSString.self, NSAttributedString.self, NSURL.self]
        return try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data) as? any NSSecureCoding
    }

    private static func isPacked(_ data: Data) -> Bool {
        data.starts(with: Data("bplist00".utf8))
    }

    private static func contentOfFile(at url: URL, type: UTType) throws -> SharedContent {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        // `public.file-url` says nothing about the file, but its name does.
        let fileType = type.conforms(to: .text) ? type : UTType(filenameExtension: url.pathExtension)
        guard let fileType else { throw Failure.unsupported([url.lastPathComponent]) }
        if fileType.conforms(to: .pdf) || fileType.conforms(to: .epub) {
            return try document(at: url, type: fileType, name: nil)
        }
        guard fileType.conforms(to: .text) else { throw Failure.unsupported([fileType.identifier]) }
        return try text(in: Data(contentsOf: url), type: fileType, name: url.lastPathComponent)
    }

    private static func document(at url: URL, type: UTType, name: String?) throws -> SharedContent {
        let isPDF = type.conforms(to: .pdf)
        let pathExtension = isPDF ? "pdf" : "epub"
        var filename = (name ?? url.lastPathComponent).replacingOccurrences(of: "/", with: "-")
        if !filename.lowercased().hasSuffix(".\(pathExtension)") {
            filename += ".\(pathExtension)"
        }
        let copy = try makeScratchDirectory().appendingPathComponent(filename)
        try FileManager.default.copyItem(at: url, to: copy)
        return isPDF ? .pdf(copy) : .epub(copy)
    }

    private static func text(in data: Data, type: UTType, name: String?) throws -> SharedContent {
        if type.conforms(to: .html) {
            // A suggested name can be a whole headline, slashes and all.
            let filename = (title(from: name) ?? "Shared Page")
                .replacingOccurrences(of: "/", with: "-")
                .prefix(60)
            let copy = try makeScratchDirectory()
                .appendingPathComponent(String(filename))
                .appendingPathExtension("html")
            try data.write(to: copy)
            return .webPage(copy)
        }
        if type.conforms(to: .rtf) {
            let rich = try NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            )
            return try classified(rich.string, type: type, name: name)
        }
        let encodings: [String.Encoding] = [.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian]
        guard let string = encodings.lazy.compactMap({ String(data: data, encoding: $0) }).first else {
            throw Failure.unreadable([type.identifier])
        }
        return try classified(string, type: type, name: name)
    }

    private static func classified(_ string: String, type: UTType, name: String?) throws -> SharedContent {
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.unreadable([type.identifier])
        }
        switch SharedTextClassifier.classify(string) {
        case .singleURL(let url):
            return .link(url)
        case .text(let payload):
            let isMarkdown = UTType("net.daringfireball.markdown").map(type.conforms) ?? false
            return .text(
                payload.content,
                titleHint: title(from: name),
                mode: isMarkdown ? .markdown : payload.mode
            )
        }
    }

    /// `name` without its extension. A suggested name often has none, so only
    /// one that belongs to a known file type is removed.
    private static func title(from name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        let url = URL(fileURLWithPath: name)
        let hasKnownExtension = UTType(filenameExtension: url.pathExtension)?.isDeclared ?? false
        return hasKnownExtension ? TextImportDetector.normalizedTitleHint(from: url) : name
    }

    private static func makeScratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

import Foundation
@testable import StowerData
import Testing
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The share extension's reading half: apps describe the same thing in very
/// different ways, and Stower offers itself for all of them.
@Suite
struct SharedItemLoaderTests {
    private let article = URL(string: "https://example.com/article")!

    private func provider(_ type: UTType, _ data: Data) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    private func provider(_ type: UTType, _ text: String) -> NSItemProvider {
        provider(type, Data(text.utf8))
    }

    private func makeFile(_ name: String, _ data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("shared-item-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeFile(_ name: String, _ text: String) throws -> URL {
        try makeFile(name, Data(text.utf8))
    }

    private func rtf(_ text: String) throws -> Data {
        let rich = NSAttributedString(string: text)
        return try rich.data(
            from: NSRange(location: 0, length: rich.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
    }

    // MARK: - One attachment

    @Test
    func aLinkIsALink() async throws {
        let content = try await SharedItemLoader.load([NSItemProvider(object: article as NSURL)])
        #expect(content == .link(article))
    }

    @Test
    func plainTextIsText() async throws {
        let content = try await SharedItemLoader.load([NSItemProvider(object: "Some words" as NSString)])
        #expect(content == .text("Some words", titleHint: nil, mode: .auto))
    }

    @Test
    func textThatIsOnlyALinkIsALink() async throws {
        let content = try await SharedItemLoader.load([NSItemProvider(object: article.absoluteString as NSString)])
        #expect(content == .link(article))
    }

    /// `NSString` can't be loaded from a type this general, which is what
    /// "Could not coerce an item to class NSString" means.
    @Test
    func textSharedWithoutSayingWhichKindIsText() async throws {
        let string = NSItemProvider(item: "Some words" as NSString, typeIdentifier: UTType.text.identifier)
        #expect(try await SharedItemLoader.load([string]) == .text("Some words", titleHint: nil, mode: .auto))

        let data = provider(.text, "Some words")
        #expect(try await SharedItemLoader.load([data]) == .text("Some words", titleHint: nil, mode: .auto))
    }

    @Test
    func aLinkSharedAsGeneralTextIsALink() async throws {
        let string = NSItemProvider(item: article.absoluteString as NSString, typeIdentifier: UTType.text.identifier)
        #expect(try await SharedItemLoader.load([string]) == .link(article))
    }

    @Test
    func richTextIsReadAsItsWords() async throws {
        let data = provider(.rtf, try rtf("Rich words"))
        #expect(try await SharedItemLoader.load([data]) == .text("Rich words", titleHint: nil, mode: .auto))

        let object = NSItemProvider(
            item: NSAttributedString(string: "Rich words"),
            typeIdentifier: UTType.plainText.identifier
        )
        #expect(try await SharedItemLoader.load([object]) == .text("Rich words", titleHint: nil, mode: .auto))
    }

    @Test
    func htmlIsAWebPage() async throws {
        let html = "<title>Report</title><p>Hello</p>"
        let string = NSItemProvider(item: html as NSString, typeIdentifier: UTType.html.identifier)
        for shared in [provider(.html, html), string] {
            guard case .webPage(let url) = try await SharedItemLoader.load([shared]) else {
                Issue.record("Expected a web page")
                continue
            }
            #expect(try String(contentsOf: url, encoding: .utf8) == html)
            #expect(url.pathExtension == "html")
        }
    }

    /// Values that cross from the sharing app to the extension can arrive
    /// still packed for the trip.
    @Test
    func packedValuesAreUnpacked() async throws {
        let packedLink = try PropertyListSerialization.data(
            fromPropertyList: [article.absoluteString, "", [String: String]()] as [Any],
            format: .binary,
            options: 0
        )
        #expect(try await SharedItemLoader.load([provider(.url, packedLink)]) == .link(article))

        let packedString = try NSKeyedArchiver.archivedData(
            withRootObject: "Some words" as NSString,
            requiringSecureCoding: true
        )
        #expect(
            try await SharedItemLoader.load([provider(.text, packedString)])
                == .text("Some words", titleHint: nil, mode: .auto)
        )

        let packedRichText = try NSKeyedArchiver.archivedData(
            withRootObject: NSAttributedString(string: "Rich words"),
            requiringSecureCoding: true
        )
        #expect(
            try await SharedItemLoader.load([provider(.plainText, packedRichText)])
                == .text("Rich words", titleHint: nil, mode: .auto)
        )
    }

    // MARK: - Files

    @Test
    func aTextFileKeepsItsNameAndKind() async throws {
        let markdown = try makeFile("Trip notes.md", "# Trip")
        let plain = try makeFile("Packing.txt", "Socks")
        for shared in [
            try #require(NSItemProvider(contentsOf: markdown)),
            NSItemProvider(object: markdown as NSURL),
        ] {
            #expect(try await SharedItemLoader.load([shared]) == .text("# Trip", titleHint: "Trip notes", mode: .markdown))
        }
        #expect(
            try await SharedItemLoader.load([try #require(NSItemProvider(contentsOf: plain))])
                == .text("Socks", titleHint: "Packing", mode: .auto)
        )
    }

    @Test
    func anHTMLFileKeepsItsName() async throws {
        let file = try makeFile("Report.html", "<p>Hello</p>")
        guard case .webPage(let url) = try await SharedItemLoader.load([
            try #require(NSItemProvider(contentsOf: file)),
        ]) else {
            Issue.record("Expected a web page")
            return
        }
        #expect(url.lastPathComponent == "Report.html")
        #expect(url != file, "The original can disappear once it has been handed over.")
    }

    /// The name an app suggests is often a headline, not a filename.
    @Test
    func anHTMLNameThatCannotBeAFilenameIsStillSaved() async throws {
        for name in ["News / Sport", String(repeating: "Long ", count: 100)] {
            let shared = provider(.html, "<p>Hello</p>")
            shared.suggestedName = name
            guard case .webPage(let url) = try await SharedItemLoader.load([shared]) else {
                Issue.record("Expected a web page")
                continue
            }
            #expect(url.lastPathComponent.hasPrefix(name.prefix(4)))
        }
    }

    @Test(arguments: ["Paper.pdf", "Book.epub"])
    func aDocumentIsCopiedUnderItsOwnName(name: String) async throws {
        let file = try makeFile(name, "contents")
        for shared in [
            try #require(NSItemProvider(contentsOf: file)),
            NSItemProvider(object: file as NSURL),
        ] {
            let content = try await SharedItemLoader.load([shared])
            let copy: URL
            switch content {
            case .pdf(let url) where name.hasSuffix("pdf"), .epub(let url) where name.hasSuffix("epub"):
                copy = url
            default:
                Issue.record("Unexpected content: \(content)")
                continue
            }
            #expect(copy.pathExtension == file.pathExtension)
            #expect(copy != file)
            #expect(try Data(contentsOf: copy) == Data("contents".utf8))
        }
    }

    // MARK: - Several attachments

    /// Apps often put the headline first and the link second.
    @Test
    func aLinkWinsOverTheTextBesideIt() async throws {
        let title = NSItemProvider(item: "A headline" as NSString, typeIdentifier: UTType.text.identifier)
        let link = NSItemProvider(object: article as NSURL)
        #expect(try await SharedItemLoader.load([title, link]) == .link(article))
        #expect(try await SharedItemLoader.load([link, title]) == .link(article))
    }

    @Test
    func aPDFWinsOverThePageItCameFrom() async throws {
        let file = try makeFile("Paper.pdf", "contents")
        let content = try await SharedItemLoader.load([
            NSItemProvider(object: article as NSURL),
            try #require(NSItemProvider(contentsOf: file)),
        ])
        guard case .pdf = content else {
            Issue.record("Unexpected content: \(content)")
            return
        }
    }

    /// As Finder shares a PDF: the copy macOS makes has a name of its own.
    @Test
    func aDocumentIsNamedAfterTheFileItCameFrom() async throws {
        let original = try makeFile("Test Paper.pdf", "contents")
        let copy = try makeFile("PDF document.pdf", "contents")
        let shared = NSItemProvider()
        shared.registerFileRepresentation(
            forTypeIdentifier: UTType.pdf.identifier,
            visibility: .all
        ) { completion in
            completion(copy, false, nil)
            return nil
        }
        shared.registerDataRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            visibility: .all
        ) { completion in
            completion(original.dataRepresentation, nil)
            return nil
        }
        guard case .pdf(let url) = try await SharedItemLoader.load([shared]) else {
            Issue.record("The PDF was not read as one")
            return
        }
        #expect(url.lastPathComponent == "Test Paper.pdf")
    }

    /// As the Mac shares selected text.
    @Test
    func textWithoutAnAttachmentIsText() async throws {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "Some words")
        let providers = SharedItemLoader.providers(in: [item])
        #expect(try await SharedItemLoader.load(providers) == .text("Some words", titleHint: nil, mode: .auto))
    }

    @Test
    func plainTextWinsOverTheSameThingAsHTML() async throws {
        let html = provider(.html, "<p>Some words</p>")
        let plain = NSItemProvider(object: "Some words" as NSString)
        #expect(try await SharedItemLoader.load([html, plain]) == .text("Some words", titleHint: nil, mode: .auto))
    }

    @Test
    func anAttachmentThatFailsDoesNotLoseTheOthers() async throws {
        struct Unavailable: Error {}
        let broken = NSItemProvider()
        broken.registerDataRepresentation(forTypeIdentifier: UTType.url.identifier, visibility: .all) { completion in
            completion(nil, Unavailable())
            return nil
        }
        let text = NSItemProvider(object: "Some words" as NSString)
        #expect(try await SharedItemLoader.load([broken, text]) == .text("Some words", titleHint: nil, mode: .auto))
    }

    // MARK: - Nothing to save

    @Test
    func aShareStowerCannotReadSaysWhatItWas() async throws {
        await #expect(throws: SharedItemLoader.Failure.unsupported(["public.png"])) {
            try await SharedItemLoader.load([provider(.png, "not really")])
        }
        let binary = provider(.text, Data([0xFF]))
        let error = await #expect(throws: SharedItemLoader.Failure.self) {
            try await SharedItemLoader.load([binary])
        }
        #expect(error?.localizedDescription.contains("public.text") == true)
    }
}

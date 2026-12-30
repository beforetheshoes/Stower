import CustomDump
import Foundation
@testable import StowerFeature
import Testing

/// The copy of an article that can be read while the page is still being
/// saved has its text in blocks, without the ids that the page's own links
/// lead to.
@Suite
struct QuickCopyLinkTests {
    private static let address = URL(string: "https://example.com/wiki/Selvage")!
    private static let prose = String(repeating: "A selvage is the finished edge of a piece of fabric. ", count: 8)

    private func blocks(_ article: String) async throws -> [ReaderBlock] {
        let html = "<html><head><title>Selvage</title></head><body><article>\(article)</article></body></html>"
        return try await ExtractionPipelineClient.live.extract(html, Self.address).document.blocks
    }

    private func links(in blocks: [ReaderBlock]) -> [String] {
        blocks.flatMap { block -> [ReaderInline] in
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                inlines
            case .list(_, let items):
                items.flatMap { $0 }
            default:
                []
            }
        }
        .compactMap { inline in
            guard case .link(_, let url) = inline else { return nil }
            return url
        }
    }

    @Test("A footnote leads to its note, and not to the website")
    func footnote() async throws {
        let blocks = try await blocks("""
        <h1>Selvage</h1>
        <p id="top">\(Self.prose)<sup id="cite_ref-1"><a href="#cite_note-1">[1]</a></sup></p>
        <h2 id="In_textiles">In textiles</h2>
        <p>\(Self.prose) See <a href="/wiki/Selvage#In_textiles">the start of this part</a>.</p>
        <h2>References</h2>
        <ol><li id="cite_note-1"><b><a href="#cite_ref-1">^</a></b> Laura Ehrlich, The complete guide to quilting.</li></ol>
        """)

        let heading = try #require(blocks.firstIndex(of: .heading(level: 2, inlines: [.text("In textiles")])))
        let notes = try #require(blocks.firstIndex { if case .list = $0 { true } else { false } })
        expectNoDifference(links(in: blocks), ["#stower-block-\(notes)", "#stower-block-\(heading)"])
        expectNoDifference(blocks[notes], .list(ordered: true, items: [
            [.strong("^"), .text(" Laura Ehrlich, The complete guide to quilting.")],
        ]))
    }

    @Test("A link to a part that was not kept, or to another page, leads to the website")
    func linksElsewhere() async throws {
        let blocks = try await blocks("""
        <p>\(Self.prose) <a href="#gone">The talk page</a> and
        <a href="/wiki/Hem#cite_note-1">hems</a>.</p>
        <p id="cite_note-1">\(Self.prose)</p>
        """)
        expectNoDifference(links(in: blocks), [
            "https://example.com/wiki/Selvage#gone",
            "https://example.com/wiki/Hem#cite_note-1",
        ])
    }

    @Test("Finding where links lead leaves the words as they were")
    func wordsStay() async throws {
        let article = """
        <h2><a id="Origin" href="#Origin">Origin</a></h2>
        <p>\(Self.prose) <a href="#Origin">Its origin</a>, <a href="#Use">its use</a>, <a href="#sign">a sign</a>, <a href="#code">the code</a>.</p>
        <h2 id="Use"><a href="#Use">#</a> Use</h2>
        <p id="sign"><a href="#sign">¶</a> \(Self.prose)</p>
        <pre id="code">let edge = 1</pre>
        """
        // Without ids there is nothing for a link to lead to.
        let without = try await blocks(article.replacing(" id=", with: " data-id="))
        let with = try await blocks(article)
        expectNoDifference(with.map(blockText), without.map(blockText))
        expectNoDifference(links(in: with).filter { $0.hasPrefix("#stower-block-") }.count, 4)
    }
}

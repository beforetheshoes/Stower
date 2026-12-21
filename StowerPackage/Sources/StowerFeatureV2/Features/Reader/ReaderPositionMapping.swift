import Foundation

/// Finds the reader's place again when an article's document is replaced by
/// a fuller one of the same article.
///
/// The text saved ahead of a capture and the capture itself are extracted
/// from different HTML, so a picture or a caption can put the same paragraph
/// at a different index in each.
enum ReaderPositionMapping {
    static func index(of index: Int, in old: ReaderDocument?, movedTo new: ReaderDocument?) -> Int {
        guard index > 0, let old, let new, !new.blocks.isEmpty else { return index }
        let last = new.blocks.count - 1
        guard old.blocks.indices.contains(index) else { return min(index, last) }

        let newTexts = new.blocks.map(text)
        // Go by the passage at the top of the screen, or by the nearest one
        // before it that says something.
        for candidate in stride(from: index, through: 0, by: -1) {
            let sought = text(old.blocks[candidate])
            guard !sought.isEmpty else { continue }
            let nearest = newTexts.indices
                .filter { newTexts[$0] == sought }
                .min { abs($0 - candidate) < abs($1 - candidate) }
            if let nearest {
                return min(nearest + index - candidate, last)
            }
        }
        return min(index, last)
    }

    private static func text(_ block: ReaderBlock) -> String {
        plainTextFromBlocks([block])
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

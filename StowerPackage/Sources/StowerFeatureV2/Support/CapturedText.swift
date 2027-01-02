import Foundation
import StowerData

/// An article saved on another device arrives as a package holding both its
/// pages and its text. The reader shows the pages from disk; Listen, search,
/// summaries and export read the text from the database.
enum CapturedText {
    /// Copies an installed article's text from its package to the database.
    /// Text that is already there is kept. Returns nil when there is no
    /// package on this device, or no text in it that can be read.
    @concurrent
    @discardableResult
    static func record(for itemID: UUID, in repository: StowerRepository) async throws -> ReaderDocument? {
        let directory = ArticleCapturePackage.captureDirectory(for: itemID)
        let documentURL = directory.appendingPathComponent(ArticleCapturePackage.documentFilename)
        guard let data = try? Data(contentsOf: documentURL),
              let document = try? JSONDecoder().decode(ReaderDocument.self, from: data)
        else { return nil }
        let plainText = try? String(
            contentsOf: directory.appendingPathComponent(ArticleCapturePackage.plainTextFilename),
            encoding: .utf8
        )
        try await repository.saveCapturedText(itemID, document, plainText ?? "")
        return document
    }

    /// Earlier versions installed the package and left its text there. Reads
    /// and writes one article at a time, so the database is never held long.
    static func recordMissing(in repository: StowerRepository) async throws {
        for itemID in try await repository.fetchItemsMissingCapturedText() {
            try Task.checkCancellation()
            try await record(for: itemID, in: repository)
        }
    }
}

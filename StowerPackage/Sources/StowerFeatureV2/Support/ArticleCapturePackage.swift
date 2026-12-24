import CryptoKit
import Foundation
import StowerData
import ZIPFoundation

struct ArticleCaptureMetadata: Codable, Equatable, Sendable {
    let captureID: UUID
    let version: Int
    let sourceURL: URL
    let capturedAt: Date
    let completeness: WebCaptureCompleteness
    let warnings: [String]
}

enum ArticleCapturePackage {
    struct Content: Sendable {
        let readerArchive: Data
        let originalArchive: Data
        let document: ReaderDocument
        let plainText: String
    }

    static let captureVersion = 1
    static let chunkByteLimit = 20 * 1_048_576
    static let packageByteLimit = 200 * 1_048_576

    static let metadataFilename = "manifest.json"
    static let readerArchiveFilename = "reader.webarchive"
    static let originalArchiveFilename = "original.webarchive"
    static let documentFilename = "document.json"
    static let plainTextFilename = "plain.txt"
    static let installedPackageFilename = "capture.zip"
    static let captureDirectoryName = "web-capture-v1"

    static let originalTrimmedWarning = "This page was too large to save whole. Some large images are missing from Original View; Reader View has them all."
    static let readerTrimmedWarning = "This article was too large to save whole. Its text is here, but some of its largest images are missing offline."

    static func stage(
        captureID: UUID,
        sourceURL: URL,
        content: Content,
        completeness: WebCaptureCompleteness,
        warnings: [String],
        byteLimit: Int = packageByteLimit
    ) throws -> WebCaptureArtifact {
        let fileManager = FileManager.default
        let stagingRoot = fileManager.temporaryDirectory
            .appendingPathComponent("StowerCapture-\(captureID.uuidString)", isDirectory: true)
        let packageDirectory = stagingRoot.appendingPathComponent("capture", isDirectory: true)
        let zipURL = stagingRoot.appendingPathComponent("capture.zip")
        var isStaged = false
        defer {
            // Once zipped, the loose files are only a second copy. A package
            // that failed leaves nothing at all.
            try? fileManager.removeItem(at: isStaged ? packageDirectory : stagingRoot)
        }
        try fileManager.createDirectory(at: packageDirectory, withIntermediateDirectories: true)

        let metadata = ArticleCaptureMetadata(
            captureID: captureID,
            version: captureVersion,
            sourceURL: sourceURL,
            capturedAt: .now,
            completeness: completeness,
            warnings: warnings
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metadata).write(
            to: packageDirectory.appendingPathComponent(metadataFilename),
            options: .atomic
        )
        try content.readerArchive.write(
            to: packageDirectory.appendingPathComponent(readerArchiveFilename),
            options: .atomic
        )
        try content.originalArchive.write(
            to: packageDirectory.appendingPathComponent(originalArchiveFilename),
            options: .atomic
        )
        try encoder.encode(content.document).write(
            to: packageDirectory.appendingPathComponent(documentFilename),
            options: .atomic
        )
        try Data(content.plainText.utf8).write(
            to: packageDirectory.appendingPathComponent(plainTextFilename),
            options: .atomic
        )
        // Images barely shrink, but a page's text and scripts do.
        try fileManager.zipItem(
            at: packageDirectory,
            to: zipURL,
            shouldKeepParent: false,
            compressionMethod: .deflate
        )

        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        guard data.count <= byteLimit else {
            throw ArticleCapturePackageError.packageTooLarge(data.count)
        }
        isStaged = true
        return WebCaptureArtifact(
            captureID: captureID,
            stagedPackageURL: zipURL,
            sha256: sha256(data),
            byteCount: data.count,
            completeness: completeness,
            version: captureVersion,
            warnings: warnings
        )
    }

    /// Stages a capture, giving up its largest images if it is over
    /// `byteLimit` rather than failing and losing an article whose text is
    /// already in hand.
    @concurrent
    static func stageFitting(
        captureID: UUID,
        sourceURL: URL,
        content: Content,
        completeness: WebCaptureCompleteness,
        warnings: [String],
        byteLimit: Int = packageByteLimit
    ) async throws -> WebCaptureArtifact {
        do {
            return try stage(
                captureID: captureID,
                sourceURL: sourceURL,
                content: content,
                completeness: completeness,
                warnings: warnings,
                byteLimit: byteLimit
            )
        } catch let error as ArticleCapturePackageError {
            guard case .packageTooLarge = error,
                  let trimmed = try trimmed(content, to: byteLimit)
            else { throw error }
            return try stage(
                captureID: captureID,
                sourceURL: sourceURL,
                content: trimmed.content,
                completeness: .partial,
                warnings: warnings + [trimmed.warning],
                byteLimit: byteLimit
            )
        }
    }

    /// The reader's archive is the one that gets read, so it is trimmed only
    /// as far as it must be, and the original page takes what room is left.
    private static func trimmed(_ content: Content, to byteLimit: Int) throws -> (content: Content, warning: String)? {
        let encodedDocument = WebArchiveTree.withoutInlineData(try JSONEncoder().encode(content.document))
        let document = (try? JSONDecoder().decode(ReaderDocument.self, from: encodedDocument)) ?? content.document
        // The package's own headers and manifest, and what a property list
        // adds to its contents.
        let overhead = 65_536
        let room = byteLimit - overhead - encodedDocument.count * 2 - content.plainText.utf8.count
        let originalText = WebArchiveTree.textByteCount(content.originalArchive)
        guard let reader = WebArchiveTree.trimmed(content.readerArchive, to: room - originalText - overhead),
              let original = WebArchiveTree.trimmed(content.originalArchive, to: room - reader.count)
        else { return nil }
        return (
            Content(readerArchive: reader, originalArchive: original, document: document, plainText: content.plainText),
            reader.count == content.readerArchive.count ? originalTrimmedWarning : readerTrimmedWarning
        )
    }

    static func install(_ artifact: WebCaptureArtifact, for itemID: UUID) throws {
        let data = try Data(contentsOf: artifact.stagedPackageURL, options: .mappedIfSafe)
        try install(
            packageData: data,
            expectedHash: artifact.sha256,
            expectedCaptureID: artifact.captureID,
            for: itemID
        )
    }

    static func install(
        packageData: Data,
        expectedHash: String,
        expectedCaptureID: UUID,
        for itemID: UUID
    ) throws {
        guard packageData.count <= packageByteLimit else {
            throw ArticleCapturePackageError.packageTooLarge(packageData.count)
        }
        guard sha256(packageData) == expectedHash else {
            throw ArticleCapturePackageError.aggregateHashMismatch
        }

        let fileManager = FileManager.default
        let itemDirectory = AssetArchiver.archiveDirectory(for: itemID)
        let temporaryDirectory = itemDirectory
            .deletingLastPathComponent()
            .appendingPathComponent(".capture-install-\(UUID().uuidString)", isDirectory: true)
        let zipURL = temporaryDirectory.appendingPathComponent(installedPackageFilename)
        let extractedDirectory = temporaryDirectory.appendingPathComponent("extracted", isDirectory: true)
        let destination = captureDirectory(for: itemID)
        let backup = itemDirectory.appendingPathComponent(".capture-backup-\(UUID().uuidString)")

        try fileManager.createDirectory(at: extractedDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }
        try packageData.write(to: zipURL, options: .atomic)
        try fileManager.unzipItem(at: zipURL, to: extractedDirectory)

        let required = [metadataFilename, readerArchiveFilename, originalArchiveFilename, documentFilename, plainTextFilename]
        guard required.allSatisfy({ fileManager.fileExists(atPath: extractedDirectory.appendingPathComponent($0).path) }) else {
            throw ArticleCapturePackageError.missingRequiredFile
        }
        let metadataData = try Data(contentsOf: extractedDirectory.appendingPathComponent(metadataFilename))
        let metadata = try JSONDecoder().decode(ArticleCaptureMetadata.self, from: metadataData)
        guard metadata.captureID == expectedCaptureID, metadata.version == captureVersion else {
            throw ArticleCapturePackageError.wrongCapture
        }
        // The package zip is deliberately NOT copied into the installed
        // directory: its bytes already live in the synced capture chunk rows,
        // so an on-disk copy would store every article a third time.

        try fileManager.createDirectory(at: itemDirectory, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.moveItem(at: destination, to: backup)
        }
        do {
            try fileManager.moveItem(at: extractedDirectory, to: destination)
            try? fileManager.removeItem(at: backup)
        } catch {
            if fileManager.fileExists(atPath: backup.path) {
                try? fileManager.moveItem(at: backup, to: destination)
            }
            throw error
        }
    }

    static func makeChunks(from artifact: WebCaptureArtifact, itemID: UUID) throws -> (WebCaptureManifest, [WebCaptureChunk]) {
        let packageData = try Data(contentsOf: artifact.stagedPackageURL, options: .mappedIfSafe)
        guard packageData.count == artifact.byteCount, sha256(packageData) == artifact.sha256 else {
            throw ArticleCapturePackageError.aggregateHashMismatch
        }
        let chunks = stride(from: 0, to: packageData.count, by: chunkByteLimit).enumerated().map { sequence, offset in
            let end = min(offset + chunkByteLimit, packageData.count)
            let data = packageData.subdata(in: offset..<end)
            return WebCaptureChunk(sequence: sequence, data: data, sha256: sha256(data))
        }
        return (
            WebCaptureManifest(
                itemID: itemID,
                captureID: artifact.captureID,
                sha256: artifact.sha256,
                byteCount: artifact.byteCount,
                chunkCount: chunks.count,
                version: artifact.version
            ),
            chunks
        )
    }

    /// A `chunkCount == 0` manifest for a capture whose bytes live in the
    /// CloudKit asset store rather than the chunk sync table.
    static func makeManifest(from artifact: WebCaptureArtifact, itemID: UUID) throws -> WebCaptureManifest {
        let packageData = try Data(contentsOf: artifact.stagedPackageURL, options: .mappedIfSafe)
        guard packageData.count == artifact.byteCount, sha256(packageData) == artifact.sha256 else {
            throw ArticleCapturePackageError.aggregateHashMismatch
        }
        return WebCaptureManifest(
            itemID: itemID,
            captureID: artifact.captureID,
            sha256: artifact.sha256,
            byteCount: artifact.byteCount,
            chunkCount: 0,
            version: artifact.version
        )
    }

    static func reconstruct(_ capture: SyncedWebCapture) throws -> Data {
        let ordered = capture.chunks.sorted { $0.sequence < $1.sequence }
        guard ordered.count == capture.manifest.chunkCount,
              ordered.map(\.sequence) == Array(0..<capture.manifest.chunkCount)
        else { throw ArticleCapturePackageError.incompleteChunkSet }
        for chunk in ordered {
            guard chunk.data.count <= chunkByteLimit, sha256(chunk.data) == chunk.sha256 else {
                throw ArticleCapturePackageError.chunkHashMismatch(chunk.sequence)
            }
        }
        let packageData = ordered.reduce(into: Data()) { $0.append($1.data) }
        guard packageData.count == capture.manifest.byteCount,
              sha256(packageData) == capture.manifest.sha256
        else { throw ArticleCapturePackageError.aggregateHashMismatch }
        return packageData
    }

    static func captureDirectory(for itemID: UUID) -> URL {
        AssetArchiver.archiveDirectory(for: itemID)
            .appendingPathComponent(captureDirectoryName, isDirectory: true)
    }

    static func archiveURL(for itemID: UUID, original: Bool) -> URL? {
        let url = captureDirectory(for: itemID).appendingPathComponent(
            original ? originalArchiveFilename : readerArchiveFilename
        )
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func metadata(for itemID: UUID) -> ArticleCaptureMetadata? {
        let url = captureDirectory(for: itemID).appendingPathComponent(metadataFilename)
        return try? JSONDecoder().decode(ArticleCaptureMetadata.self, from: Data(contentsOf: url))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum ArticleCapturePackageError: Error, LocalizedError, Equatable {
    case packageTooLarge(Int)
    case incompleteChunkSet
    case chunkHashMismatch(Int)
    case aggregateHashMismatch
    case missingRequiredFile
    case wrongCapture

    var errorDescription: String? {
        switch self {
        case .packageTooLarge:
            return "The compressed article capture exceeds the 200 MiB limit."
        case .incompleteChunkSet:
            return "The synced article capture is still missing one or more chunks."
        case .chunkHashMismatch(let sequence):
            return "Article capture chunk \(sequence) failed its integrity check."
        case .aggregateHashMismatch:
            return "The article capture failed its integrity check."
        case .missingRequiredFile:
            return "The article capture package is missing a required file."
        case .wrongCapture:
            return "The article capture package does not match its manifest."
        }
    }
}

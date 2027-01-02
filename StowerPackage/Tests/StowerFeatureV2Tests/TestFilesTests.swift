import Dependencies
import Foundation
@testable import StowerData
import Testing

/// Every test that saves something makes a database of its own. Tens of
/// thousands of them had piled up in the temporary folder.
struct TestFilesTests {
    #if os(macOS)
    @Test(.timeLimit(.minutes(1)))
    func aTestProcessThatFailsLeavesNothingInTheTemporaryFolder() async throws {
        let result = await #expect(processExitsWith: .exitCode(1), observing: [\.standardOutputContent]) {
            let database = try StowerDatabase.makeDatabase()
            let folder = stowerDocumentsDirectory()
            try Data("picture".utf8).write(to: folder.appending(path: "picture.jpg"))
            let files = TestFiles.files(ofDatabaseAt: database.path) + [folder]
            for file in files where FileManager.default.fileExists(atPath: file.path) {
                print("made \(file.path)")
            }
            fflush(stdout)
            exit(1)
        }
        let output = String(bytes: try #require(result).standardOutputContent, encoding: .utf8) ?? ""
        let made = output.components(separatedBy: "\n").filter { $0.hasPrefix("made ") }.map { String($0.dropFirst(5)) }
        #expect(made.count == 7, "a database and its sync records, three files each, and a folder")
        #expect(!made.contains { FileManager.default.fileExists(atPath: $0) })
    }
    #endif
}

import Foundation
import Synchronization

/// The databases and folders that a test process made for itself. They are
/// deleted as the process ends, whether its tests passed or not, but not when
/// it crashes or is killed.
///
/// Only what was named here is deleted: other test runs keep theirs in the
/// same temporary folder.
enum TestFiles {
    private static let made = Mutex<[URL]>([])

    private static let deletesAtExit: Void = {
        atexit {
            for file in TestFiles.made.withLock({ $0 }) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }()

    static func deleteAtExit(_ files: [URL]) {
        _ = deletesAtExit
        made.withLock { $0 += files }
    }

    /// The database, the one SQLiteData keeps its sync records in, and the two
    /// files SQLite puts beside each.
    static func files(ofDatabaseAt path: String) -> [URL] {
        let database = URL(filePath: path)
        let name = database.deletingPathExtension().lastPathComponent
        let records = ".\(name).metadata-\(StowerDatabase.cloudKitContainerID).sqlite"
        let folder = database.deletingLastPathComponent()
        return [database.lastPathComponent, records].flatMap { file in
            ["", "-wal", "-shm"].map { folder.appending(path: file + $0) }
        }
    }
}

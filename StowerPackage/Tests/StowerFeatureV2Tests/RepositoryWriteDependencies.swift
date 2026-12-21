import ConcurrencyExtras
import Dependencies
import Foundation

extension DateGenerator {
    /// A clock that moves forward one second each time it is read, so writes
    /// made one after another carry different, ordered times the way they do
    /// under a real clock, and carry the same ones on every run.
    static func ticking(from start: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> Self {
        let reads = LockIsolated(0)
        return DateGenerator {
            reads.withValue { count in
                defer { count += 1 }
                return start.addingTimeInterval(TimeInterval(count))
            }
        }
    }
}

extension DependencyValues {
    /// Gives the repository's writes a clock and row IDs a test can predict.
    /// A test that asserts on a particular time or ID still sets its own.
    mutating func controlRepositoryWrites() {
        date = .ticking()
        uuid = .incrementing
    }
}

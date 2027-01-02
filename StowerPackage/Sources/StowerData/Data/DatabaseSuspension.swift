import Foundation
import GRDB
import Synchronization

#if canImport(UIKit)
import UIKit
#endif

/// Drives GRDB's database suspension around the app lifecycle.
///
/// The database lives in an App Group container shared with the share
/// extension. iOS terminates a process with `0xDEAD10CC` if it is still
/// holding a lock on a file in a shared container when it gets suspended.
/// Setting `Configuration.observesSuspensionNotifications` is only half the
/// technique — something has to actually post the notifications.
///
/// Suspending on background means an in-flight write fails with
/// `SQLITE_INTERRUPT` or `SQLITE_ABORT` instead of taking the process down.
/// Callers treat those as "try again once we're back", not as real failures —
/// see `DatabaseError.isSuspended`.
///
/// macOS has no equivalent suspension, so this is a no-op there.
public enum DatabaseSuspensionObserver {
    /// Whether this platform suspends processes in a way that triggers
    /// `0xDEAD10CC`.
    ///
    /// iOS and iPadOS do. macOS does not — and suspending there would be
    /// actively harmful: a Mac app in the background is still expected to run
    /// its periodic CloudKit sync, and a suspended database would interrupt
    /// every one of those writes for no benefit.
    public static var isSupported: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    private static let access = DatabaseAccess { isAllowed in
        guard isSupported else { return }
        NotificationCenter.default.post(
            name: isAllowed ? Database.resumeNotification : Database.suspendNotification,
            object: nil
        )
    }

    /// Tells the database to stop acquiring locks. Call before the process is
    /// suspended — i.e. as the app enters the background, or when it finds
    /// that it was started there.
    ///
    /// The last stage of a write cannot be interrupted, and a large one takes
    /// a second or more, so iOS is asked to wait for `database` to let go.
    public static func suspend(_ database: any DatabaseWriter) {
        access.didEnterBackground()
        #if os(iOS)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Let go of the library") { expired in
            guard !expired else { return }
            try? database.barrierWriteWithoutTransaction { _ in }
        }
        #endif
    }

    /// Lets the database acquire locks again. Call when the app returns to the
    /// foreground.
    public static func resume() {
        access.didEnterForeground()
    }

    /// Runs work that iOS keeps the app awake for, such as a shortcut, with
    /// the database available even if the app is in the background.
    public static func withDatabaseAvailable<Value: Sendable>(
        _ work: @Sendable () async throws -> Value
    ) async rethrows -> Value {
        try await access.withDatabaseAvailable(work)
    }
}

/// Decides when the database may be locked: while the app is in the
/// foreground, and during work iOS waits for.
final class DatabaseAccess: Sendable {
    private struct State {
        var isInBackground = false
        var workCount = 0
    }

    private let state = Mutex(State())
    private let setAllowed: @Sendable (Bool) -> Void

    init(setAllowed: @escaping @Sendable (Bool) -> Void) {
        self.setAllowed = setAllowed
    }

    // `setAllowed` is called with the state locked, so that the last change
    // to the state is also the last one the database hears about.

    func didEnterBackground() {
        state.withLock {
            $0.isInBackground = true
            if $0.workCount == 0 { setAllowed(false) }
        }
    }

    func didEnterForeground() {
        state.withLock {
            $0.isInBackground = false
            setAllowed(true)
        }
    }

    func withDatabaseAvailable<Value: Sendable>(
        _ work: @Sendable () async throws -> Value
    ) async rethrows -> Value {
        state.withLock {
            $0.workCount += 1
            if $0.isInBackground { setAllowed(true) }
        }
        defer {
            state.withLock {
                $0.workCount -= 1
                if $0.isInBackground, $0.workCount == 0 { setAllowed(false) }
            }
        }
        return try await work()
    }
}

extension DatabaseError {
    /// Whether this error is the database refusing to work because it has been
    /// suspended, rather than anything being wrong with the data.
    ///
    /// GRDB surfaces suspension as `SQLITE_INTERRUPT` or `SQLITE_ABORT`. Work
    /// that hits one of these should be left alone to run again after the app
    /// resumes — retrying immediately would just fail the same way, and
    /// recording it as a failure would blame the user's data for the app
    /// being backgrounded.
    public var isSuspended: Bool {
        resultCode == .SQLITE_INTERRUPT || resultCode == .SQLITE_ABORT
    }
}

extension Error {
    /// Whether this error was caused by database suspension, at any depth.
    public var isDatabaseSuspension: Bool {
        (self as? DatabaseError)?.isSuspended ?? false
    }
}

import Foundation

#if canImport(os)
import os

/// Platform lock alias: `OSAllocatedUnfairLock` on Apple platforms.
typealias MailLock<State: Sendable> = OSAllocatedUnfairLock<State>
#else

/// Linux fallback for `OSAllocatedUnfairLock` so package tests can run off-macOS.
/// Behavior is identical for the `withLock` usage in this package.
final class MailLock<State: Sendable>: @unchecked Sendable {
    private let nsLock = NSLock()
    private var value: State

    init(initialState: State) {
        self.value = initialState
    }

    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        nsLock.lock()
        defer { nsLock.unlock() }
        return try body(&value)
    }
}
#endif

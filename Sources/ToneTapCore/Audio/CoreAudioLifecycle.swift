import Foundation

/// Records cleanup closures for resources acquired during staged tap, aggregate,
/// and IOProc setup. On any failure the engine calls `rollback()` to release
/// everything acquired so far in reverse order; once setup succeeds, `commit()`
/// transfers ownership to the active handle and disables rollback.
public struct StagedTeardown {
    private var cleanups: [() -> Void] = []

    public init() {}

    public var isEmpty: Bool { cleanups.isEmpty }
    public var resourceCount: Int { cleanups.count }

    public mutating func add(_ cleanup: @escaping () -> Void) {
        cleanups.append(cleanup)
    }

    /// Runs each cleanup exactly once in reverse acquisition order. Clears the
    /// list before invoking so a repeated or reentrant rollback is a no-op.
    public mutating func rollback() {
        let pending = cleanups
        cleanups.removeAll()
        for cleanup in pending.reversed() {
            cleanup()
        }
    }

    public mutating func commit() {
        cleanups.removeAll()
    }
}

import Foundation

/// Coalesces high-frequency UI mutations (slider drags) into a trailing write
/// while allowing an immediate flush before quit so the latest value is never lost.
@MainActor
public final class DebouncedPersister {
    private let delay: Duration
    private let persist: @MainActor () -> Void
    private var task: Task<Void, Never>?
    private var pending = false

    public var hasPendingWrite: Bool { pending }

    public init(delay: Duration = .milliseconds(250), persist: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.persist = persist
    }

    public func schedule() {
        pending = true
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: self.delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.fireIfPending()
        }
    }

    /// Flushes only when a debounced write is actually pending. A bare flush
    /// (for example at quit with no edits) performs no persistence work.
    public func flush() {
        guard pending else { return }
        task?.cancel()
        task = nil
        fireIfPending()
    }

    public func cancel() {
        pending = false
        task?.cancel()
        task = nil
    }

    private func fireIfPending() {
        guard pending else { return }
        pending = false
        task = nil
        persist()
    }
}

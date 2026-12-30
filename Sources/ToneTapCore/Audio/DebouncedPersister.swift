import Foundation

/// Coalesces high-frequency UI mutations (slider drags) into a trailing write
/// while allowing an immediate flush before quit so the latest value is never lost.
@MainActor
public final class DebouncedPersister {
    private let delay: Duration
    private let persist: @MainActor () -> Void
    private var task: Task<Void, Never>?

    public init(delay: Duration = .milliseconds(250), persist: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.persist = persist
    }

    public func schedule() {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: self.delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.persist()
        }
    }

    public func flush() {
        task?.cancel()
        task = nil
        persist()
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }
}

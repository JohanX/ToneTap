import Foundation

/// Per-source error state for the engine. Keeping sources independent prevents a
/// success/clear on one path (for example software master output) from erasing
/// an unrelated device or app-tap error, while still exposing one published
/// `current` message for the UI.
public struct EngineErrorStore: Equatable, Sendable {
    public enum Source: Hashable, Sendable {
        case masterOutput
        case deviceQuery
        case outputSwitch
        case inputSwitch
        case appTap(String)
    }

    private var messages: [Source: String] = [:]

    public init() {}

    public mutating func set(_ message: String?, for source: Source) {
        if let message, !message.isEmpty {
            messages[source] = message
        } else {
            messages.removeValue(forKey: source)
        }
    }

    public func message(for source: Source) -> String? {
        messages[source]
    }

    public var isEmpty: Bool {
        messages.isEmpty
    }

    /// Highest-priority non-empty message, deterministic for multiple app taps.
    public var current: String? {
        if let master = messages[.masterOutput] { return master }
        let appErrors = messages.compactMap { key, value -> (String, String)? in
            guard case .appTap(let bundleID) = key else { return nil }
            return (bundleID, value)
        }.sorted { $0.0 < $1.0 }
        if let firstAppError = appErrors.first { return firstAppError.1 }
        if let query = messages[.deviceQuery] { return query }
        if let output = messages[.outputSwitch] { return output }
        if let input = messages[.inputSwitch] { return input }
        return nil
    }
}

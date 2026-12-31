import Combine
import Foundation

/// Converts raw peak levels into the same eight discrete segments used by
/// `SegmentedLevelMeter`. Publishing only changes to this quantized state keeps
/// the meter task from invalidating SwiftUI when the visual meter is unchanged.
public enum MeterLevelQuantizer {
    public static let segments = 8
    public static let activationFactor: Float = 0.85

    public static func activeSegments(for rawLevel: Float) -> Int {
        guard rawLevel.isFinite, rawLevel > 0 else { return 0 }
        let clamped = min(1.0, rawLevel)
        var active = 0
        for index in 0..<segments {
            let threshold = Float(index + 1) / Float(segments) * activationFactor
            if clamped >= threshold {
                active = index + 1
            } else {
                break
            }
        }
        return active
    }

    public static func activeSegments(for levels: [String: Float]) -> [String: Int] {
        var result: [String: Int] = [:]
        result.reserveCapacity(levels.count)
        for (bundleID, level) in levels {
            let active = activeSegments(for: level)
            if active > 0 {
                result[bundleID] = active
            }
        }
        return result
    }
}

/// Row-scoped observable meter state. Deliberately separate from
/// `AudioTapEngine` so meter updates never invalidate unrelated engine views.
@MainActor
public final class MeterLevelsModel: ObservableObject {
    @Published public private(set) var levels: [String: Int] = [:]

    public init() {}

    public func activeSegments(for bundleID: String) -> Int {
        levels[bundleID] ?? 0
    }

    public func update(rawLevels: [String: Float]) {
        let next = MeterLevelQuantizer.activeSegments(for: rawLevels)
        guard next != levels else { return }
        levels = next
    }

    public func setLevel(_ rawLevel: Float, for bundleID: String) {
        let active = MeterLevelQuantizer.activeSegments(for: rawLevel)
        if active == 0 {
            guard levels[bundleID] != nil else { return }
            var next = levels
            next.removeValue(forKey: bundleID)
            levels = next
        } else if levels[bundleID] != active {
            var next = levels
            next[bundleID] = active
            levels = next
        }
    }

    public func clear() {
        guard !levels.isEmpty else { return }
        levels = [:]
    }
}

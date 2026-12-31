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

/// Observes one app row's quantized meter. Only this row is invalidated when
/// its own visible segments change; other rows and parent views stay idle.
@MainActor
public final class MeterRowModel: ObservableObject {
    @Published public private(set) var activeSegments: Int

    public init(activeSegments: Int = 0) {
        self.activeSegments = activeSegments
    }

    func update(activeSegments newValue: Int) {
        guard activeSegments != newValue else { return }
        activeSegments = newValue
    }
}

/// Stores per-bundle row models. Each row publishes independently so 11 Hz
/// updates for one app do not invalidate every other app's meter view.
@MainActor
public final class MeterLevelsModel {
    private var rows: [String: MeterRowModel] = [:]

    public init() {}

    public func row(for bundleID: String) -> MeterRowModel {
        if let existing = rows[bundleID] {
            return existing
        }
        let row = MeterRowModel()
        rows[bundleID] = row
        return row
    }

    public func activeSegments(for bundleID: String) -> Int {
        rows[bundleID]?.activeSegments ?? 0
    }

    /// Snapshot of non-zero quantized levels, retained for diagnostics/tests.
    public var levels: [String: Int] {
        var result: [String: Int] = [:]
        for (bundleID, row) in rows where row.activeSegments > 0 {
            result[bundleID] = row.activeSegments
        }
        return result
    }

    public func update(rawLevels: [String: Float]) {
        let next = MeterLevelQuantizer.activeSegments(for: rawLevels)
        for (bundleID, row) in rows {
            row.update(activeSegments: next[bundleID] ?? 0)
        }
        for (bundleID, value) in next where rows[bundleID] == nil {
            rows[bundleID] = MeterRowModel(activeSegments: value)
        }
    }

    public func setLevel(_ rawLevel: Float, for bundleID: String) {
        let active = MeterLevelQuantizer.activeSegments(for: rawLevel)
        if let row = rows[bundleID] {
            row.update(activeSegments: active)
        } else if active > 0 {
            rows[bundleID] = MeterRowModel(activeSegments: active)
        }
    }

    public func clear() {
        for row in rows.values {
            row.update(activeSegments: 0)
        }
    }
}

import CoreGraphics
import Foundation

/// Which native macOS volume HUD design ToneTap should mirror.
public enum VolumeHUDAppearance: Equatable, Sendable {
    /// macOS 26 (Tahoe): labelled capsule with a ticked slider.
    case labelledTahoe
    /// macOS 27.0-27.1: labelled capsule with brighter ticks and updated glass/inset.
    case labelledGoldenGate
    /// macOS 27.2+: unlabelled full capsule with one glyph and a 16-segment bar.
    case segmented

    public static func forOperatingSystem(_ version: OperatingSystemVersion) -> VolumeHUDAppearance {
        if version.majorVersion > 27
            || (version.majorVersion == 27 && version.minorVersion >= 2) {
            return .segmented
        }
        if version.majorVersion == 27 {
            return .labelledGoldenGate
        }
        return .labelledTahoe
    }

    public static var current: VolumeHUDAppearance {
        forOperatingSystem(ProcessInfo.processInfo.operatingSystemVersion)
    }

    public var capsuleSize: CGSize {
        switch self {
        case .labelledTahoe:
            return CGSize(width: 292, height: 64)
        case .labelledGoldenGate:
            return CGSize(width: 294, height: 64)
        case .segmented:
            return CGSize(width: 308, height: 66)
        }
    }

    public var cornerRadius: CGFloat {
        switch self {
        case .labelledTahoe:
            return 24
        case .labelledGoldenGate:
            return 20
        case .segmented:
            return capsuleSize.height / 2
        }
    }

    /// Minimum distance from the screen's trailing edge when clamped.
    public var trailingInset: CGFloat {
        switch self {
        case .labelledTahoe:
            return 10
        case .labelledGoldenGate:
            return 17
        case .segmented:
            return 9.5
        }
    }

    /// Gap below the menu bar.
    public var topInset: CGFloat {
        10
    }

    public var hasTextLabel: Bool {
        self != .segmented
    }

    /// Tick-dot brightness over the glass. macOS 27 draws them brighter.
    public var tickOpacity: Double {
        self == .labelledTahoe ? 0.105 : 0.14
    }

    /// macOS 27 moves the label up by one row.
    public var titleTopOffset: CGFloat {
        self == .labelledGoldenGate ? 10.0 : 10.5
    }
}

/// Geometry for the macOS 26 / 27.0-27.1 labelled capsule.
public enum VolumeHUDLabelledMetrics {
    public static let titleLeading: CGFloat = 15.5
    public static let titleFontSize: CGFloat = 12.25
    public static let titleLineHeight: CGFloat = 15
    public static let titleOpacity: Double = 0.875

    public static let trackLeading: CGFloat = 30
    public static let trackWidth: CGFloat = 222
    public static let trackHeight: CGFloat = 4
    public static let trackTop: CGFloat = 38.6
    public static let trackOpacity: Double = 0.073

    public static let tickCount = 17
    public static let tickDiameter: CGFloat = 2
    public static let tickCenterY: CGFloat = 46.5
    /// Tick dots start and end this far inside the track's ends.
    public static let tickInset: CGFloat = 5

    public static let speakerPointSize: CGFloat = 12.5
    public static let leftIconCenter = CGPoint(x: 20.0, y: 41.25)
    public static let rightIconCenter = CGPoint(x: 266.25, y: 41.75)

    public static func tickCenterX(_ index: Int) -> CGFloat {
        let clamped = max(0, min(tickCount - 1, index))
        let span = trackWidth - 2 * tickInset
        return trackLeading + tickInset
            + CGFloat(clamped) * (span / CGFloat(tickCount - 1))
    }

    /// The fill ends on the tick for the level, except that 100% fills the
    /// whole track. Muted is passed as a level of 0.
    public static func fillEndX(level: Double) -> CGFloat {
        let clamped = min(max(level, 0), 1)
        if clamped <= 0 {
            return trackLeading
        }
        if clamped >= 1 {
            return trackLeading + trackWidth
        }
        let span = trackWidth - 2 * tickInset
        return trackLeading + tickInset + CGFloat(clamped) * span
    }

    public static func fillWidth(level: Double) -> CGFloat {
        max(0, fillEndX(level: level) - trackLeading)
    }
}

/// Geometry, glyphs, and motion policy for the macOS 27.2+ segmented capsule.
public enum VolumeHUDSegmentedMetrics {
    public static let glyphLeading: CGFloat = 16.25
    public static let glyphPointSize: CGFloat = 25.5
    public static let barLeading: CGFloat = 62.5
    public static let barLength: CGFloat = 214
    public static let barHeight: CGFloat = 4
    /// Glyph and bar sit a quarter point above the capsule's middle row.
    public static let rowOffset: CGFloat = -0.25

    public static let segmentCount = 16
    public static let segmentGap: CGFloat = 1
    public static let segmentWidth: CGFloat =
        (barLength - segmentGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount)

    /// Empty segments are an additive white lift of 28 levels over the glass.
    public static let emptyLiftOpacity: Double = 28.0 / 255.0

    public static func segmentStart(_ index: Int) -> CGFloat {
        CGFloat(index) * (segmentWidth + segmentGap)
    }

    /// Fill covers this much of the whole bar before the gaps cut it.
    public static func fillLength(level: Double) -> CGFloat {
        let clamped = min(max(level, 0), 1)
        return barLength * CGFloat(clamped)
    }

    public enum DeviceGlyph: Equatable, Sendable {
        case speakers
        case headphones
        case airpods
        case airpodsPro
        case airpodsMax
    }

    public static func deviceGlyph(forDeviceName name: String) -> DeviceGlyph {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return .airpodsMax }
        if lower.contains("airpods pro") { return .airpodsPro }
        if lower.contains("airpods") { return .airpods }
        if lower.contains("headphone") || lower.contains("headset") {
            return .headphones
        }
        return .speakers
    }

    public static func symbolName(
        level: Double,
        muted: Bool,
        deviceName: String = ""
    ) -> String {
        if muted || level <= 0 {
            return "speaker.slash.fill"
        }

        switch deviceGlyph(forDeviceName: deviceName) {
        case .headphones:
            return "headphones"
        case .airpods:
            return "airpods"
        case .airpodsPro:
            return "airpodspro"
        case .airpodsMax:
            return "airpodsmax"
        case .speakers:
            break
        }

        if level < 1.0 / 3 {
            return "speaker.wave.1.fill"
        }
        if level < 2.0 / 3 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }
}

/// Appearance-independent timing and per-press motion decisions for the HUD.
public enum VolumeHUDMotion {
    public static let entryDuration: TimeInterval = 0.25
    public static let holdDuration: TimeInterval = 1.5
    public static let exitDuration: TimeInterval = 0.45
    public static let fillSlideDuration: TimeInterval = 0.13

    /// The fill slides only when the capsule was already up for the same control.
    public static func shouldSlideFill(wasVisible: Bool) -> Bool {
        wasVisible
    }

    /// A segmented glyph bounces when a press takes the level to either end of
    /// its range, or mutes, while the capsule is already visible. The press that
    /// brings the capsule in, repeated presses at an end, and unmuting do not.
    public static func shouldBounce(
        wasVisible: Bool,
        previousVolume: Float,
        previousMuted: Bool,
        newVolume: Float,
        newMuted: Bool
    ) -> Bool {
        guard wasVisible else { return false }
        if newMuted {
            return !previousMuted
        }
        if previousMuted {
            return false
        }
        let old = min(max(Double(previousVolume), 0), 1)
        let new = min(max(Double(newVolume), 0), 1)
        return (new >= 1 && old < 1) || (new <= 0 && old > 0)
    }
}

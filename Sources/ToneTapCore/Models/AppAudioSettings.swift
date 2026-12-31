import Foundation

public struct AppAudioSettings: Codable, Equatable, Sendable {
    public var volume: Float
    public var muted: Bool
    public var preferredOutputUID: String // "default" follows System Default
    public var eqPresetID: String
    public var eqEnabled: Bool
    public var preampDB: Float
    public var bandsDB: [Float]
    public var highPassHz: Float
    public var stereoPan: Float
    public var overdriveEnabled: Bool
    public var magicBoost: Bool
    public var pinned: Bool

    public static let standard = AppAudioSettings(
        volume: 1.0,
        muted: false,
        preferredOutputUID: "default",
        eqPresetID: "flat",
        eqEnabled: true,
        preampDB: 0.0,
        bandsDB: Array(repeating: 0.0, count: 10),
        highPassHz: 20.0,
        stereoPan: 0.0,
        overdriveEnabled: false,
        magicBoost: false,
        pinned: false
    )

    public static func maximumVolume(overdriveEnabled: Bool) -> Float {
        overdriveEnabled ? 4.0 : 2.0
    }

    /// Enforces the gain ceiling implied by `overdriveEnabled` (2× normally,
    /// 4× with overdrive). Engine-level mutations and persisted loads both use
    /// this so the limit cannot be bypassed outside the UI slider.
    public mutating func enforceVolumeRange() {
        let maxGain = Self.maximumVolume(overdriveEnabled: overdriveEnabled)
        guard volume.isFinite else {
            volume = 1.0
            return
        }
        volume = max(0, min(maxGain, volume))
    }

    public mutating func apply(preset: EQPreset) {
        eqPresetID = preset.id
        eqEnabled = true
        preampDB = preset.preampDB
        bandsDB = preset.bandsDB
        highPassHz = preset.highPassHz
    }

    public mutating func resetEQ() {
        eqPresetID = "flat"
        eqEnabled = true
        preampDB = 0
        bandsDB = Array(repeating: 0, count: 10)
        highPassHz = EQPreset.defaultHighPassHz
    }

    public var isUnityPassThrough: Bool {
        let eqFlat = !eqEnabled || (
            abs(preampDB) < 0.05 &&
            highPassHz <= 20.5 &&
            bandsDB.allSatisfy { abs($0) < 0.05 }
        )
        return !muted &&
            !magicBoost &&
            abs(volume - 1.0) < 0.01 &&
            preferredOutputUID == "default" &&
            eqFlat &&
            abs(stereoPan) < 0.01
    }
}

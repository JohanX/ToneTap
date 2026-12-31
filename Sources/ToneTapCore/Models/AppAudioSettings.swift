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

    private enum CodingKeys: String, CodingKey {
        case volume, muted, preferredOutputUID, eqPresetID, eqEnabled
        case preampDB, bandsDB, highPassHz, stereoPan
        case overdriveEnabled, magicBoost, pinned
    }

    public init(
        volume: Float,
        muted: Bool,
        preferredOutputUID: String,
        eqPresetID: String,
        eqEnabled: Bool,
        preampDB: Float,
        bandsDB: [Float],
        highPassHz: Float,
        stereoPan: Float,
        overdriveEnabled: Bool,
        magicBoost: Bool,
        pinned: Bool
    ) {
        self.volume = volume
        self.muted = muted
        self.preferredOutputUID = preferredOutputUID
        self.eqPresetID = eqPresetID
        self.eqEnabled = eqEnabled
        self.preampDB = preampDB
        self.bandsDB = bandsDB
        self.highPassHz = highPassHz
        self.stereoPan = stereoPan
        self.overdriveEnabled = overdriveEnabled
        self.magicBoost = magicBoost
        self.pinned = pinned
    }

    /// Backward-compatible decoding: fields introduced after earlier payloads
    /// use the same defaults as `AppAudioSettings.standard` when absent.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volume = try container.decodeIfPresent(Float.self, forKey: .volume) ?? 1.0
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        preferredOutputUID = try container.decodeIfPresent(String.self, forKey: .preferredOutputUID) ?? "default"
        eqPresetID = try container.decodeIfPresent(String.self, forKey: .eqPresetID) ?? "flat"
        eqEnabled = try container.decodeIfPresent(Bool.self, forKey: .eqEnabled) ?? true
        preampDB = try container.decodeIfPresent(Float.self, forKey: .preampDB) ?? 0.0
        bandsDB = try container.decodeIfPresent([Float].self, forKey: .bandsDB)
            ?? Array(repeating: 0.0, count: 10)
        highPassHz = try container.decodeIfPresent(Float.self, forKey: .highPassHz)
            ?? EQPreset.defaultHighPassHz
        stereoPan = try container.decodeIfPresent(Float.self, forKey: .stereoPan) ?? 0.0
        overdriveEnabled = try container.decodeIfPresent(Bool.self, forKey: .overdriveEnabled) ?? false
        magicBoost = try container.decodeIfPresent(Bool.self, forKey: .magicBoost) ?? false
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }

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

    /// Validates and clamps a persisted record. Returns nil for structurally
    /// invalid records (non-finite values or a band array that is not 10 bands)
    /// so persistence can drop the entry without discarding other valid apps.
    public func validatedForPersistence() -> AppAudioSettings? {
        guard volume.isFinite,
              preampDB.isFinite,
              highPassHz.isFinite,
              stereoPan.isFinite,
              bandsDB.count == 10,
              bandsDB.allSatisfy(\.isFinite) else {
            return nil
        }
        var copy = self
        let maxVolume = Self.maximumVolume(overdriveEnabled: overdriveEnabled)
        copy.volume = max(0, min(maxVolume, volume))
        copy.preampDB = max(-12, min(12, preampDB))
        copy.bandsDB = bandsDB.map { max(-12, min(12, $0)) }
        copy.highPassHz = max(EQPreset.minimumHighPassHz, min(EQPreset.maximumHighPassHz, highPassHz))
        copy.stereoPan = max(-1, min(1, stereoPan))
        if copy.preferredOutputUID.isEmpty {
            copy.preferredOutputUID = "default"
        }
        if copy.eqPresetID.isEmpty {
            copy.eqPresetID = "flat"
        }
        return copy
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

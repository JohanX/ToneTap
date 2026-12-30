import Foundation

/// Classifies which parts of the audio pipeline an `AppAudioSettings` change affects.
/// This lets the engine update only gain, balance, DSP coefficients, or routing
/// instead of rebuilding/reconciling everything for unrelated edits.
public struct AppSettingsDelta: Equatable, Sendable {
    public let routingChanged: Bool
    public let dspChanged: Bool
    public let gainChanged: Bool
    public let balanceChanged: Bool
    public let metadataChanged: Bool

    public var isEmpty: Bool {
        !routingChanged && !dspChanged && !gainChanged && !balanceChanged && !metadataChanged
    }

    public var affectsAudioProcessing: Bool {
        routingChanged || dspChanged || gainChanged || balanceChanged
    }

    public init(old: AppAudioSettings, new: AppAudioSettings) {
        routingChanged = old.preferredOutputUID != new.preferredOutputUID
        dspChanged = old.eqEnabled != new.eqEnabled
            || old.preampDB != new.preampDB
            || old.bandsDB != new.bandsDB
            || old.highPassHz != new.highPassHz
            || old.magicBoost != new.magicBoost
        gainChanged = old.volume != new.volume || old.muted != new.muted
        balanceChanged = old.stereoPan != new.stereoPan
        // Overdrive changes the UI gain ceiling; preset ID and pinning are metadata.
        metadataChanged = old.eqPresetID != new.eqPresetID
            || old.overdriveEnabled != new.overdriveEnabled
            || old.pinned != new.pinned
    }
}

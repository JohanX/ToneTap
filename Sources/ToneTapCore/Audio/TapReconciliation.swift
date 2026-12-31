import CoreAudio
import Foundation

public enum TapReconciliationAction: Equatable, Sendable {
    case stop
    case keep
    case restart
}

/// DSP parameters last applied to an active tap's processor. Comparing this
/// before calling `EQProcessor.configure` keeps periodic reconciliation cheap.
public struct TapDSPConfiguration: Equatable, Sendable {
    public let bandsDB: [Float]
    public let preampDB: Float
    public let highPassHz: Float
    public let enabled: Bool
    public let magicBoost: Bool

    public init(settings: AppAudioSettings) {
        bandsDB = settings.bandsDB
        preampDB = settings.preampDB
        highPassHz = settings.highPassHz
        enabled = settings.eqEnabled
        magicBoost = settings.magicBoost
    }
}

/// Identity of a device whose nominal sample rate affects an active tap.
/// `deviceUID` is part of the identity so CoreAudio object-ID reuse forces a
/// fresh listener registration instead of observing the wrong device.
public struct SampleRateObserverKey: Hashable, Sendable {
    public let deviceObjectID: AudioObjectID
    public let deviceUID: String

    public init(deviceObjectID: AudioObjectID, deviceUID: String) {
        self.deviceObjectID = deviceObjectID
        self.deviceUID = deviceUID
    }
}

/// Pure diff planner for nominal-sample-rate listeners on active tap targets.
public struct SampleRateObservationPlanner: Equatable, Sendable {
    public private(set) var activeKeys: Set<SampleRateObserverKey> = []

    public init() {}

    @discardableResult
    public mutating func update(targets: Set<SampleRateObserverKey>) -> (added: Set<SampleRateObserverKey>, removed: Set<SampleRateObserverKey>) {
        let added = targets.subtracting(activeKeys)
        let removed = activeKeys.subtracting(targets)
        activeKeys = targets
        return (added, removed)
    }
}

/// Resolves an app's effective output device and decides whether an existing tap
/// can be kept, must be restarted, or must be stopped.
public enum TapTargetResolver {
    /// Rates within this tolerance are treated as the same nominal sample rate.
    public static let sampleRateTolerance: Double = 0.5

    /// Falls back to the same 48 kHz default used by `EQProcessor` when the
    /// device does not report a usable sample rate.
    public static func effectiveSampleRate(_ sampleRate: Double) -> Double {
        sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
    }

    /// Explicit routes stay on their selected device while available; if that
    /// device disappears, the app falls back to the system default until it returns.
    public static func targetDeviceUID(
        preferredOutputUID: String,
        availableDeviceUIDs: [String],
        defaultOutputUID: String?
    ) -> String? {
        if preferredOutputUID == "default" {
            return defaultOutputUID
        }
        if availableDeviceUIDs.contains(preferredOutputUID) {
            return preferredOutputUID
        }
        return defaultOutputUID
    }

    public static func action(
        isAppPresent: Bool,
        isUnityPassThrough: Bool,
        existingTargetUID: String?,
        existingProcessObjectIDs: [AudioObjectID],
        desiredTargetUID: String?,
        desiredProcessObjectIDs: [AudioObjectID],
        existingSampleRate: Double? = nil,
        desiredSampleRate: Double? = nil
    ) -> TapReconciliationAction {
        guard isAppPresent, !isUnityPassThrough else { return .stop }
        guard let desiredTargetUID, !desiredProcessObjectIDs.isEmpty else { return .stop }
        guard let existingTargetUID else { return .restart }
        if existingTargetUID == desiredTargetUID,
           existingProcessObjectIDs == desiredProcessObjectIDs {
            if let existingSampleRate, let desiredSampleRate,
               abs(existingSampleRate - desiredSampleRate) > sampleRateTolerance {
                // A tap's aggregate and EQ filter coefficients are tied to the
                // device sample rate, so the active tap must be recreated.
                return .restart
            }
            return .keep
        }
        return .restart
    }
}

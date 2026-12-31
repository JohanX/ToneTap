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

/// Resolves an app's effective output device and decides whether an existing tap
/// can be kept, must be restarted, or must be stopped.
public enum TapTargetResolver {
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
        desiredProcessObjectIDs: [AudioObjectID]
    ) -> TapReconciliationAction {
        guard isAppPresent, !isUnityPassThrough else { return .stop }
        guard let desiredTargetUID, !desiredProcessObjectIDs.isEmpty else { return .stop }
        guard let existingTargetUID else { return .restart }
        if existingTargetUID == desiredTargetUID,
           existingProcessObjectIDs == desiredProcessObjectIDs {
            return .keep
        }
        return .restart
    }
}

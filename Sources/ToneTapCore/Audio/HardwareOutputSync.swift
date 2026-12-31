import CoreAudio
import Foundation

/// The complete output state ToneTap wants written to a hardware-powered device.
/// Devices without a usable hardware mute control encode mute as volume zero;
/// devices with one keep the pre-mute volume and toggle the mute property.
public struct HardwareOutputWriteState: Equatable, Sendable {
    public let volume: Float
    public let muted: Bool
    public let usesHardwareMute: Bool

    public init(volume: Float, muted: Bool, usesHardwareMute: Bool) {
        self.volume = volume
        self.muted = muted
        self.usesHardwareMute = usesHardwareMute
    }

    public var effectiveHardwareVolume: Float {
        let clamped = max(0.0, min(1.0, volume))
        return muted && !usesHardwareMute ? 0.0 : clamped
    }
}

public enum HardwareOutputPropertyKind: Hashable, Sendable {
    case volume
    case mute
}

/// The CoreAudio property listener identity for one output-device property.
/// `deviceUID` is part of the identity so CoreAudio reusing an object ID for a
/// different device forces teardown and re-registration instead of being
/// mistaken for the already-observed property.
public struct HardwareOutputListenerKey: Hashable, Sendable {
    public let deviceObjectID: AudioObjectID
    public let deviceUID: String
    public let kind: HardwareOutputPropertyKind
    public let selector: AudioObjectPropertySelector
    public let scope: AudioObjectPropertyScope
    public let element: UInt32

    public init(
        deviceObjectID: AudioObjectID,
        deviceUID: String,
        kind: HardwareOutputPropertyKind,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: UInt32
    ) {
        self.deviceObjectID = deviceObjectID
        self.deviceUID = deviceUID
        self.kind = kind
        self.selector = selector
        self.scope = scope
        self.element = element
    }
}

/// The hardware output property set that should currently be observed.
public struct HardwareOutputObservationTarget: Equatable, Sendable {
    public let deviceObjectID: AudioObjectID
    public let deviceUID: String
    public let volumeMechanism: HardwareVolumeMechanism
    public let muteElement: UInt32?

    public init(
        deviceObjectID: AudioObjectID,
        deviceUID: String,
        volumeMechanism: HardwareVolumeMechanism,
        muteElement: UInt32?
    ) {
        self.deviceObjectID = deviceObjectID
        self.deviceUID = deviceUID
        self.volumeMechanism = volumeMechanism
        self.muteElement = muteElement
    }

    public var listenerKeys: Set<HardwareOutputListenerKey> {
        var keys: Set<HardwareOutputListenerKey> = [
            HardwareOutputListenerKey(
                deviceObjectID: deviceObjectID,
                deviceUID: deviceUID,
                kind: .volume,
                selector: volumeMechanism.selector,
                scope: kAudioDevicePropertyScopeOutput,
                element: volumeMechanism.element
            )
        ]
        if let muteElement {
            keys.insert(HardwareOutputListenerKey(
                deviceObjectID: deviceObjectID,
                deviceUID: deviceUID,
                kind: .mute,
                selector: kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeOutput,
                element: muteElement
            ))
        }
        return keys
    }
}

public struct HardwareOutputObservationDelta: Equatable, Sendable {
    public let added: Set<HardwareOutputListenerKey>
    public let removed: Set<HardwareOutputListenerKey>

    public var isEmpty: Bool {
        added.isEmpty && removed.isEmpty
    }
}

/// Pure diff planner for output-device property listeners. `activeKeys` tracks
/// only successfully installed listeners: the engine calls `markInstalled` after
/// `AudioObjectAddPropertyListenerBlock` succeeds. Failed installations remain in
/// the next delta's `added` set so the next reconciliation pass retries them.
public struct HardwareOutputObservationPlanner: Equatable, Sendable {
    public private(set) var currentTarget: HardwareOutputObservationTarget?
    public private(set) var activeKeys: Set<HardwareOutputListenerKey> = []
    public private(set) var desiredKeys: Set<HardwareOutputListenerKey> = []

    public init() {}

    @discardableResult
    public mutating func update(target: HardwareOutputObservationTarget?) -> HardwareOutputObservationDelta {
        let desired = target?.listenerKeys ?? []
        let added = desired.subtracting(activeKeys)
        let removed = activeKeys.subtracting(desired)
        desiredKeys = desired
        currentTarget = target
        return HardwareOutputObservationDelta(added: added, removed: removed)
    }

    /// Commits a listener as active only after CoreAudio accepted registration.
    public mutating func markInstalled(_ key: HardwareOutputListenerKey) {
        guard desiredKeys.contains(key) else { return }
        activeKeys.insert(key)
    }

    /// Commits a listener removal after CoreAudio accepted unregistration. If a
    /// removal fails and this is not called, the key remains active and is
    /// included in the next `removed` delta for retry.
    public mutating func markRemoved(_ key: HardwareOutputListenerKey) {
        activeKeys.remove(key)
    }
}

/// Suppresses listener notifications caused by ToneTap's own writes. A matching
/// read is ignored (including repeated notifications for one write); a differing
/// read is treated as an external change and clears the pending expectation.
public struct HardwareOutputEchoSuppressor: Equatable, Sendable {
    public static let defaultVolumeTolerance: Float = 0.002

    public let volumeTolerance: Float
    private var pendingVolume: Float?
    private var pendingMute: Bool?

    public init(volumeTolerance: Float = defaultVolumeTolerance) {
        self.volumeTolerance = volumeTolerance
    }

    public var hasPendingWrites: Bool {
        pendingVolume != nil || pendingMute != nil
    }

    public mutating func recordOwnVolumeWrite(_ volume: Float) {
        pendingVolume = max(0.0, min(1.0, volume))
    }

    public mutating func recordOwnMuteWrite(_ muted: Bool) {
        pendingMute = muted
    }

    public mutating func isVolumeEcho(_ volume: Float) -> Bool {
        guard let expected = pendingVolume else { return false }
        let value = max(0.0, min(1.0, volume))
        if abs(value - expected) <= volumeTolerance {
            return true
        }
        pendingVolume = nil
        return false
    }

    public mutating func isMuteEcho(_ muted: Bool) -> Bool {
        guard let expected = pendingMute else { return false }
        if muted == expected {
            return true
        }
        pendingMute = nil
        return false
    }

    public mutating func reset() {
        pendingVolume = nil
        pendingMute = nil
    }
}

public struct HardwareOutputStateUpdate: Equatable, Sendable {
    public let volume: Float?
    public let muted: Bool?

    public init(volume: Float? = nil, muted: Bool? = nil) {
        self.volume = volume
        self.muted = muted
    }
}

/// Pure state transitions for external macOS hardware property changes.
public enum HardwareOutputSyncPolicy {
    public static let stateVolumeTolerance: Float = 0.0005

    public static func volumeChange(
        hardwareVolume: Float,
        currentVolume: Float,
        currentMuted: Bool,
        hardwareMuteSupported: Bool
    ) -> HardwareOutputStateUpdate? {
        let value = max(0.0, min(1.0, hardwareVolume))
        let volumeUpdate: Float? = abs(value - currentVolume) > stateVolumeTolerance ? value : nil

        // Without a hardware mute property, mute was represented by volume zero.
        // Any non-zero external volume therefore means the output is unmuted.
        let mutedUpdate: Bool? = !hardwareMuteSupported && value > 0 && currentMuted ? false : nil

        guard volumeUpdate != nil || mutedUpdate != nil else { return nil }
        return HardwareOutputStateUpdate(volume: volumeUpdate, muted: mutedUpdate)
    }

    public static func muteChange(
        hardwareMuted: Bool,
        currentMuted: Bool
    ) -> Bool? {
        hardwareMuted == currentMuted ? nil : hardwareMuted
    }
}

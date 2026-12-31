import AudioToolbox
import CoreAudio
import Foundation

/// The CoreAudio volume property actually used to read/write a device's hardware volume.
public enum HardwareVolumeMechanism: Equatable, Sendable {
    /// `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` on the main output element.
    case virtualMain
    /// `kAudioDevicePropertyVolumeScalar` on an output channel element.
    case scalar(element: UInt32)

    public var selector: AudioObjectPropertySelector {
        switch self {
        case .virtualMain:
            return kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        case .scalar:
            return kAudioDevicePropertyVolumeScalar
        }
    }

    public var element: UInt32 {
        switch self {
        case .virtualMain:
            return kAudioObjectPropertyElementMain
        case .scalar(let element):
            return element
        }
    }
}

/// Pure capability selection from probed property support. The same ordered
/// mechanism list is used for reads and writes, so support for one property is
/// never mistaken for support for a different property.
public struct HardwareVolumeCapability: Equatable, Sendable {
    public let virtualMainWritable: Bool
    public let scalarWritable: Bool

    public init(virtualMainWritable: Bool, scalarWritable: Bool) {
        self.virtualMainWritable = virtualMainWritable
        self.scalarWritable = scalarWritable
    }

    public var mechanisms: [HardwareVolumeMechanism] {
        var result: [HardwareVolumeMechanism] = []
        if virtualMainWritable {
            result.append(.virtualMain)
        }
        if scalarWritable {
            result.append(.scalar(element: 1))
        }
        return result
    }

    public var hasHardwareVolume: Bool {
        !mechanisms.isEmpty
    }
}

public enum HardwareVolumeWriteOutcome: Equatable, Sendable {
    case written(HardwareVolumeMechanism)
    case failed
}

public struct HardwareVolumeReadResult: Equatable, Sendable {
    public let volume: Float
    public let mechanism: HardwareVolumeMechanism
}

public enum HardwareVolumeControl {
    /// Tries each supported mechanism in preference order. Returns the mechanism
    /// that accepted the write, or `.failed` when no usable hardware write path exists.
    public static func attemptWrite(
        mechanisms: [HardwareVolumeMechanism],
        write: (HardwareVolumeMechanism) -> Bool
    ) -> HardwareVolumeWriteOutcome {
        for mechanism in mechanisms {
            if write(mechanism) {
                return .written(mechanism)
            }
        }
        return .failed
    }

    /// Reads using the same ordered mechanism list as writes.
    public static func attemptRead(
        mechanisms: [HardwareVolumeMechanism],
        read: (HardwareVolumeMechanism) -> Float?
    ) -> HardwareVolumeReadResult? {
        for mechanism in mechanisms {
            if let volume = read(mechanism) {
                return HardwareVolumeReadResult(volume: volume, mechanism: mechanism)
            }
        }
        return nil
    }

    /// Output elements to probe for a writable `kAudioDevicePropertyMute`.
    /// Main element is preferred (matching built-in/Control Center behavior),
    /// followed by any active volume element and channel 1 as a last fallback.
    public static func muteElementCandidates(
        mechanisms: [HardwareVolumeMechanism]
    ) -> [UInt32] {
        guard !mechanisms.isEmpty else { return [] }
        var candidates: [UInt32] = [kAudioObjectPropertyElementMain]
        for mechanism in mechanisms where !candidates.contains(mechanism.element) {
            candidates.append(mechanism.element)
        }
        if !candidates.contains(1) {
            candidates.append(1)
        }
        return candidates
    }
}

public struct OutputAudioDevice: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public let objectID: AudioObjectID
    public let uid: String
    public let name: String
    public let transport: String
    public let sampleRate: Double
    public let outputChannels: Int
    public let hardwareVolumeMechanisms: [HardwareVolumeMechanism]
    /// Output element supporting read/writable `kAudioDevicePropertyMute`, or
    /// nil when mute must be encoded as hardware volume zero.
    public let hardwareMuteElement: UInt32?
    public let isDefault: Bool

    public var hasHardwareVolume: Bool {
        !hardwareVolumeMechanisms.isEmpty
    }

    public var hardwareMuteSupported: Bool {
        hardwareMuteElement != nil
    }
}

public struct InputAudioDevice: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public let objectID: AudioObjectID
    public let uid: String
    public let name: String
    public let transport: String
    public let sampleRate: Double
    public let inputChannels: Int
    /// Writable input volume scalar elements in fallback order (main, then 1).
    public let inputVolumeElements: [UInt32]
    /// Writable input element supporting `kAudioDevicePropertyMute`, if any.
    public let hardwareMuteElement: UInt32?
    public let isDefault: Bool
}

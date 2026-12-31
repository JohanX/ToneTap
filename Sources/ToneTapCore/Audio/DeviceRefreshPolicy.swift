import CoreAudio
import Foundation

public enum DeviceQuerySizeOutcome: Equatable, Sendable {
    case fetch(count: Int)
    case empty
    case failed(OSStatus)
}

public enum DeviceQueryOutcome: Equatable, Sendable {
    case devices([AudioObjectID])
    case empty
    case failed(OSStatus)
}

/// Pure handling of CoreAudio device-list queries. An empty device list is a
/// valid result (for example after the last output device is removed), not an
/// early return that would leave stale published devices and taps behind.
public enum DeviceRefreshPolicy {
    public static func sizeOutcome(status: OSStatus, dataSize: UInt32) -> DeviceQuerySizeOutcome {
        guard status == noErr else { return .failed(status) }
        guard dataSize > 0 else { return .empty }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.stride
        return count > 0 ? .fetch(count: count) : .empty
    }

    public static func fetchOutcome(status: OSStatus, deviceIDs: [AudioObjectID]) -> DeviceQueryOutcome {
        guard status == noErr else { return .failed(status) }
        return deviceIDs.isEmpty ? .empty : .devices(deviceIDs)
    }
}

/// Updates default-device flags from the cached device list when only the
/// system default changed, avoiding full capability re-probing. Returns nil
/// when the new default is not present in the cache (caller falls back to a
/// full device refresh).
public enum DefaultDeviceRefreshPolicy {
    public static func updateOutputDevices(
        _ devices: [OutputAudioDevice],
        defaultObjectID: AudioObjectID
    ) -> [OutputAudioDevice]? {
        guard devices.contains(where: { $0.objectID == defaultObjectID }) else { return nil }
        let updated = devices.map { device in
            OutputAudioDevice(
                objectID: device.objectID,
                uid: device.uid,
                name: device.name,
                transport: device.transport,
                sampleRate: device.sampleRate,
                outputChannels: device.outputChannels,
                hardwareVolumeMechanisms: device.hardwareVolumeMechanisms,
                hardwareMuteElement: device.hardwareMuteElement,
                isDefault: device.objectID == defaultObjectID
            )
        }
        return updated.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func updateInputDevices(
        _ devices: [InputAudioDevice],
        defaultObjectID: AudioObjectID
    ) -> [InputAudioDevice]? {
        guard devices.contains(where: { $0.objectID == defaultObjectID }) else { return nil }
        let updated = devices.map { device in
            InputAudioDevice(
                objectID: device.objectID,
                uid: device.uid,
                name: device.name,
                transport: device.transport,
                sampleRate: device.sampleRate,
                inputChannels: device.inputChannels,
                inputVolumeElements: device.inputVolumeElements,
                hardwareMuteElement: device.hardwareMuteElement,
                isDefault: device.objectID == defaultObjectID
            )
        }
        return updated.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

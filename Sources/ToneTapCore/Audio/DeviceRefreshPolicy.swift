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

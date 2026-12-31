import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

@Suite("Device refresh empty and failure handling")
struct DeviceRefreshPolicyTests {
    @Test("Zero-size device query is treated as a valid empty list")
    func zeroSizeIsEmptyList() {
        #expect(DeviceRefreshPolicy.sizeOutcome(status: noErr, dataSize: 0) == .empty)
        #expect(DeviceRefreshPolicy.sizeOutcome(status: kAudioHardwareBadObjectError, dataSize: 0)
            == .failed(kAudioHardwareBadObjectError))

        let twoDevices = UInt32(MemoryLayout<AudioObjectID>.stride * 2)
        #expect(DeviceRefreshPolicy.sizeOutcome(status: noErr, dataSize: twoDevices) == .fetch(count: 2))
        // A partial trailing record is not a whole device ID.
        #expect(DeviceRefreshPolicy.sizeOutcome(status: noErr, dataSize: 1) == .empty)
    }

    @Test("Fetch failure and empty fetched list stay distinct from valid devices")
    func fetchOutcomes() {
        let ids: [AudioObjectID] = [10, 20]
        #expect(DeviceRefreshPolicy.fetchOutcome(status: noErr, deviceIDs: ids) == .devices(ids))
        #expect(DeviceRefreshPolicy.fetchOutcome(status: noErr, deviceIDs: []) == .empty)
        #expect(DeviceRefreshPolicy.fetchOutcome(status: kAudioHardwareNotRunningError, deviceIDs: ids)
            == .failed(kAudioHardwareNotRunningError))
    }
}

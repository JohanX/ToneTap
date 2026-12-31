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

    @Test("Default change updates cached flags without re-probing capabilities")
    func defaultDeviceCacheUpdate() {
        let outputs = [
            OutputAudioDevice(
                objectID: 10,
                uid: "builtin",
                name: "Built-in",
                transport: "Built-in",
                sampleRate: 48_000,
                outputChannels: 2,
                hardwareVolumeMechanisms: [.scalar(element: 1)],
                hardwareMuteElement: 0,
                isDefault: true
            ),
            OutputAudioDevice(
                objectID: 20,
                uid: "usb",
                name: "USB",
                transport: "USB",
                sampleRate: 96_000,
                outputChannels: 2,
                hardwareVolumeMechanisms: [.virtualMain],
                hardwareMuteElement: nil,
                isDefault: false
            )
        ]
        let updatedOutputs = DefaultDeviceRefreshPolicy.updateOutputDevices(outputs, defaultObjectID: 20)
        #expect(updatedOutputs?.first?.uid == "usb")
        #expect(updatedOutputs?.first?.isDefault == true)
        #expect(updatedOutputs?.first?.hardwareVolumeMechanisms == [.virtualMain])
        #expect(updatedOutputs?.last?.uid == "builtin")
        #expect(updatedOutputs?.last?.isDefault == false)
        #expect(updatedOutputs?.last?.hardwareVolumeMechanisms == [.scalar(element: 1)])
        #expect(updatedOutputs?.last?.hardwareMuteElement == 0)
        #expect(DefaultDeviceRefreshPolicy.updateOutputDevices(outputs, defaultObjectID: 999) == nil)

        let inputs = [
            InputAudioDevice(
                objectID: 10,
                uid: "builtin-mic",
                name: "Built-in Mic",
                transport: "Built-in",
                sampleRate: 48_000,
                inputChannels: 1,
                inputVolumeElements: [0, 1],
                hardwareMuteElement: 0,
                isDefault: false
            ),
            InputAudioDevice(
                objectID: 20,
                uid: "usb-mic",
                name: "USB Mic",
                transport: "USB",
                sampleRate: 96_000,
                inputChannels: 2,
                inputVolumeElements: [1],
                hardwareMuteElement: nil,
                isDefault: true
            )
        ]
        let updatedInputs = DefaultDeviceRefreshPolicy.updateInputDevices(inputs, defaultObjectID: 10)
        #expect(updatedInputs?.first?.uid == "builtin-mic")
        #expect(updatedInputs?.first?.isDefault == true)
        #expect(updatedInputs?.first?.inputVolumeElements == [0, 1])
        #expect(updatedInputs?.last?.uid == "usb-mic")
        #expect(updatedInputs?.last?.isDefault == false)
        #expect(DefaultDeviceRefreshPolicy.updateInputDevices(inputs, defaultObjectID: 999) == nil)
    }
}

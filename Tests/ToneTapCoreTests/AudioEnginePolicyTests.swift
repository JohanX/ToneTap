import AudioToolbox
import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

private func makeOutputDevice(
    uid: String,
    mechanisms: [HardwareVolumeMechanism],
    muteElement: UInt32? = nil
) -> OutputAudioDevice {
    OutputAudioDevice(
        objectID: 1,
        uid: uid,
        name: uid,
        transport: "Test",
        sampleRate: 48_000,
        outputChannels: 2,
        hardwareVolumeMechanisms: mechanisms,
        hardwareMuteElement: muteElement,
        isDefault: true
    )
}

@Suite("Master output & hardware volume policy")
struct MasterOutputPolicyTests {
    @Test("Hardware volume capability selects mechanisms consistently")
    func hardwareCapabilityMatrix() {
        let neither = HardwareVolumeCapability(virtualMainWritable: false, scalarWritable: false)
        #expect(neither.mechanisms.isEmpty)
        #expect(!neither.hasHardwareVolume)

        let virtualOnly = HardwareVolumeCapability(virtualMainWritable: true, scalarWritable: false)
        #expect(virtualOnly.mechanisms == [.virtualMain])
        #expect(virtualOnly.hasHardwareVolume)

        let scalarOnly = HardwareVolumeCapability(virtualMainWritable: false, scalarWritable: true)
        #expect(scalarOnly.mechanisms == [.scalar(element: 1)])
        #expect(scalarOnly.hasHardwareVolume)

        let both = HardwareVolumeCapability(virtualMainWritable: true, scalarWritable: true)
        #expect(both.mechanisms == [.virtualMain, .scalar(element: 1)])

        #expect(HardwareVolumeMechanism.virtualMain.selector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(HardwareVolumeMechanism.virtualMain.element == kAudioObjectPropertyElementMain)
        #expect(HardwareVolumeMechanism.scalar(element: 1).selector == kAudioDevicePropertyVolumeScalar)
        #expect(HardwareVolumeMechanism.scalar(element: 1).element == 1)

        #expect(HardwareVolumeControl.muteElementCandidates(mechanisms: []).isEmpty)
        #expect(HardwareVolumeControl.muteElementCandidates(mechanisms: [.virtualMain]) == [kAudioObjectPropertyElementMain, 1])
        #expect(HardwareVolumeControl.muteElementCandidates(mechanisms: [.scalar(element: 1)]) == [kAudioObjectPropertyElementMain, 1])
        #expect(HardwareVolumeControl.muteElementCandidates(mechanisms: [.scalar(element: 3)]) == [kAudioObjectPropertyElementMain, 3, 1])
    }

    @Test("Hardware read/write use the same mechanism and handle failures")
    func hardwareMechanismReadWriteConsistency() {
        let mechanisms = HardwareVolumeCapability(virtualMainWritable: true, scalarWritable: true).mechanisms

        var attempted: [HardwareVolumeMechanism] = []
        let outcome = HardwareVolumeControl.attemptWrite(mechanisms: mechanisms) { mechanism in
            attempted.append(mechanism)
            return mechanism == .scalar(element: 1)
        }
        #expect(outcome == .written(.scalar(element: 1)))
        #expect(attempted == [.virtualMain, .scalar(element: 1)])

        let failure = HardwareVolumeControl.attemptWrite(mechanisms: mechanisms) { _ in false }
        #expect(failure == .failed)

        var readAttempted: [HardwareVolumeMechanism] = []
        let readResult = HardwareVolumeControl.attemptRead(mechanisms: mechanisms) { mechanism in
            readAttempted.append(mechanism)
            return mechanism == .scalar(element: 1) ? 0.42 : nil
        }
        #expect(readResult == HardwareVolumeReadResult(volume: 0.42, mechanism: .scalar(element: 1)))
        #expect(readAttempted == [.virtualMain, .scalar(element: 1)])

        let noRead = HardwareVolumeControl.attemptRead(mechanisms: mechanisms) { _ in nil }
        #expect(noRead == nil)
    }

    @Test("Software volume decision matrix")
    func softwareVolumeDecisionMatrix() {
        #expect(SoftwareVolumePolicy.action(deviceAvailable: false, hasHardwareVolume: false, forced: false, balance: 0) == .noDevice)
        #expect(SoftwareVolumePolicy.action(deviceAvailable: true, hasHardwareVolume: true, forced: false, balance: 0) == .hardwareVolume)
        #expect(SoftwareVolumePolicy.action(deviceAvailable: true, hasHardwareVolume: false, forced: false, balance: 0) == .softwareVolume)
        #expect(SoftwareVolumePolicy.action(deviceAvailable: true, hasHardwareVolume: true, forced: true, balance: 0) == .softwareVolume)
        #expect(SoftwareVolumePolicy.action(deviceAvailable: true, hasHardwareVolume: true, forced: false, balance: 0.5) == .softwareVolume)
        #expect(SoftwareVolumePolicy.action(deviceAvailable: true, hasHardwareVolume: true, forced: false, balance: -0.01) == .softwareVolume)
    }

    @Test("Startup with a device without hardware volume starts the software tap once")
    @MainActor
    func startupStartsSoftwareTapIdempotently() {
        let fake = MasterOutputFake()
        let device = makeOutputDevice(uid: "usb-dac", mechanisms: [])

        fake.controller.apply(
            device: device,
            masterVolume: 0.6,
            masterMuted: false,
            masterBalance: 0,
            forced: false
        )

        #expect(fake.startCalls == ["usb-dac"])
        #expect(fake.runningUID == "usb-dac")
        #expect(fake.controller.softwareVolumeActive)
        #expect(fake.controller.lastError == nil)
        #expect(fake.tapUpdates.last?.gain == 0.6)
        #expect(fake.hardwareWrites.isEmpty)

        // Repeated application (e.g. another volume event) must update the running
        // tap rather than create another tap.
        fake.controller.apply(
            device: device,
            masterVolume: 0.25,
            masterMuted: false,
            masterBalance: 0,
            forced: false
        )
        #expect(fake.startCalls == ["usb-dac"])
        #expect(fake.stopCalls == 0)
        #expect(fake.tapUpdates.last?.gain == 0.25)
        #expect(fake.controller.softwareVolumeActive)
    }

    @Test("Startup with hardware volume writes hardware and does not start software tap")
    @MainActor
    func startupUsesHardwareVolumeWhenAvailable() {
        let fake = MasterOutputFake()
        let device = makeOutputDevice(uid: "built-in", mechanisms: [.virtualMain])

        fake.controller.apply(
            device: device,
            masterVolume: 0.7,
            masterMuted: false,
            masterBalance: 0,
            forced: false
        )

        #expect(fake.startCalls.isEmpty)
        #expect(fake.runningUID == nil)
        #expect(fake.hardwareWrites.count == 1)
        #expect(fake.hardwareWrites.first?.uid == "built-in")
        #expect(fake.hardwareWrites.first?.state.volume == 0.7)
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.controller.lastError == nil)
    }

    @Test("Master mute falls back to volume zero when no hardware mute property exists")
    @MainActor
    func masterMuteWithoutHardwareMuteUsesVolumeZero() {
        let fake = MasterOutputFake()
        let device = makeOutputDevice(uid: "built-in", mechanisms: [.virtualMain])

        fake.controller.apply(
            device: device,
            masterVolume: 0.8,
            masterMuted: true,
            masterBalance: 0,
            forced: false
        )
        #expect(fake.startCalls.isEmpty)
        #expect(fake.hardwareWrites.count == 1)
        #expect(fake.hardwareWrites.first?.state.volume == 0.8)
        #expect(fake.hardwareWrites.first?.state.muted == true)
        #expect(fake.hardwareWrites.first?.state.usesHardwareMute == false)
        #expect(fake.hardwareWrites.first?.state.effectiveHardwareVolume == 0.0)
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.controller.activeAction == .hardwareVolume)
    }

    @Test("Hardware mute property is used where supported; balance selects the software path")
    @MainActor
    func hardwareMuteAndBalanceUseCorrectPath() {
        let fake = MasterOutputFake()
        let device = makeOutputDevice(
            uid: "built-in",
            mechanisms: [.virtualMain],
            muteElement: kAudioObjectPropertyElementMain
        )

        fake.controller.apply(
            device: device,
            masterVolume: 0.8,
            masterMuted: true,
            masterBalance: 0,
            forced: false
        )
        #expect(fake.startCalls.isEmpty)
        #expect(fake.hardwareWrites.count == 1)
        #expect(fake.hardwareWrites.first?.state.volume == 0.8)
        #expect(fake.hardwareWrites.first?.state.muted == true)
        #expect(fake.hardwareWrites.first?.state.usesHardwareMute == true)
        #expect(fake.hardwareWrites.first?.state.effectiveHardwareVolume == 0.8)
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.controller.activeAction == .hardwareVolume)

        fake.controller.apply(
            device: device,
            masterVolume: 0.8,
            masterMuted: false,
            masterBalance: 0.4,
            forced: false
        )
        #expect(fake.startCalls == ["built-in"])
        #expect(fake.tapUpdates.last?.gain == 0.8)
        #expect(fake.tapUpdates.last?.balance == 0.4)
        #expect(fake.controller.softwareVolumeActive)
        #expect(fake.controller.activeAction == .softwareVolume)
        // Hardware attenuation left at 0.8 from hardware mode must be reset to
        // unity/unmuted now that the software tap supplies the attenuation.
        #expect(fake.hardwareWrites.count == 2)
        #expect(fake.hardwareWrites.last?.state.volume == 1.0)
        #expect(fake.hardwareWrites.last?.state.muted == false)
        #expect(fake.hardwareWrites.last?.state.usesHardwareMute == true)
    }

    @Test("Entering software mode once resets hardware volume and mute to unity")
    @MainActor
    func softwareModeNeutralizesHardwareOnce() {
        let fake = MasterOutputFake()
        let device = makeOutputDevice(
            uid: "built-in",
            mechanisms: [.virtualMain],
            muteElement: kAudioObjectPropertyElementMain
        )

        // Hardware mode writes the requested muted state.
        fake.controller.apply(
            device: device,
            masterVolume: 0.5,
            masterMuted: true,
            masterBalance: 0,
            forced: false
        )
        #expect(fake.hardwareWrites.count == 1)

        // Forcing software volume starts the tap and neutralizes hardware once.
        fake.controller.apply(
            device: device,
            masterVolume: 0.5,
            masterMuted: true,
            masterBalance: 0,
            forced: true
        )
        #expect(fake.startCalls == ["built-in"])
        #expect(fake.controller.softwareVolumeActive)
        #expect(fake.hardwareWrites.count == 2)
        #expect(fake.hardwareWrites.last?.state.volume == 1.0)
        #expect(fake.hardwareWrites.last?.state.muted == false)

        // Further software updates do not rewrite hardware every tick.
        fake.controller.apply(
            device: device,
            masterVolume: 0.2,
            masterMuted: false,
            masterBalance: 0,
            forced: true
        )
        #expect(fake.hardwareWrites.count == 2)
        #expect(fake.tapUpdates.last?.gain == 0.2)
    }

    @Test("Software tap failure does not neutralize hardware state")
    @MainActor
    func softwareTapFailureLeavesHardwareUntouched() {
        let fake = MasterOutputFake()
        fake.startError = AudioTapFailure("permission required")
        let device = makeOutputDevice(uid: "built-in", mechanisms: [.virtualMain])

        fake.controller.apply(
            device: device,
            masterVolume: 0.5,
            masterMuted: false,
            masterBalance: 0.5,
            forced: false
        )
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.hardwareWrites.isEmpty)
        #expect(fake.startCalls == ["built-in"])
    }

    @Test("App tap gain and master software volume/balance compose without duplicate audio")
    func appTapGainComposition() {
        // Unity app and master gain at 40%: global tap would have produced 0.4,
        // an app tap must now produce the same 0.4 with no second copy.
        let plain = TapOutputComposer.compose(
            appGain: 1.0,
            appPan: 0,
            masterGain: 0.4,
            masterBalance: 0
        )
        #expect(abs(plain.gain - 0.4) < 0.0001)
        #expect(abs(plain.balance) < 0.0001)

        // App muted or master muted/slider at zero => complete silence, not merely lower.
        let appMuted = TapOutputComposer.compose(appGain: 0, appPan: 0, masterGain: 0.4, masterBalance: 0)
        #expect(appMuted.gain == 0)
        let masterMuted = TapOutputComposer.compose(appGain: 1, appPan: 0, masterGain: 0, masterBalance: 0)
        #expect(masterMuted.gain == 0)

        // App pan right attenuates left; master balance left attenuates right:
        // both channels become equally attenuated (gain 0.5, centered).
        let opposing = TapOutputComposer.compose(appGain: 1, appPan: 0.5, masterGain: 1, masterBalance: -0.5)
        #expect(abs(opposing.gain - 0.5) < 0.0001)
        #expect(abs(opposing.balance) < 0.0001)

        // Verify the composed processor parameters reproduce the intended L/R gains.
        let processed = TapOutputComposer.compose(appGain: 2, appPan: -0.25, masterGain: 0.5, masterBalance: 0.4)
        let left = processed.gain * (processed.balance > 0 ? 1 - processed.balance : 1)
        let right = processed.gain * (processed.balance < 0 ? 1 + processed.balance : 1)
        #expect(abs(left - (2 * 1 * 0.5 * 0.6)) < 0.0001)
        #expect(abs(right - (2 * 0.75 * 0.5 * 1)) < 0.0001)
    }

    @Test("Global software tap excludes ToneTap and every process handled by app taps")
    func globalTapExclusions() {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        let excluded = GlobalTapExclusionPolicy.exclusions(
            ownProcessID: 9,
            tapProcessIDs: [[12, 10], [10, 11], [unknown]]
        )
        #expect(excluded == [9, 10, 11, 12])

        #expect(GlobalTapExclusionPolicy.exclusions(
            ownProcessID: unknown,
            tapProcessIDs: []
        ).isEmpty)
    }

    @Test("Software tap start failure is reported truthfully and can be retried")
    @MainActor
    func softwareTapFailureState() {
        let fake = MasterOutputFake()
        fake.startError = AudioTapFailure("System Audio Recording permission is required.")
        let device = makeOutputDevice(uid: "usb-dac", mechanisms: [])

        fake.controller.apply(
            device: device,
            masterVolume: 0.5,
            masterMuted: false,
            masterBalance: 0,
            forced: false
        )
        #expect(fake.startCalls.count == 1)
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.controller.lastError == "System Audio Recording permission is required.")
        #expect(fake.runningUID == nil)

        fake.startError = nil
        fake.controller.apply(
            device: device,
            masterVolume: 0.5,
            masterMuted: false,
            masterBalance: 0,
            forced: false
        )
        #expect(fake.startCalls.count == 2)
        #expect(fake.controller.softwareVolumeActive)
        #expect(fake.controller.lastError == nil)
        #expect(fake.runningUID == "usb-dac")
    }

    @Test("Changing output device stops the old software tap and starts one for the new device")
    @MainActor
    func softwareTapFollowsDeviceChange() {
        let fake = MasterOutputFake()
        let first = makeOutputDevice(uid: "usb-a", mechanisms: [])
        let second = makeOutputDevice(uid: "usb-b", mechanisms: [])

        fake.controller.apply(device: first, masterVolume: 0.5, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.runningUID == "usb-a")

        fake.controller.apply(device: second, masterVolume: 0.5, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.stopCalls == 1)
        #expect(fake.startCalls == ["usb-a", "usb-b"])
        #expect(fake.runningUID == "usb-b")
        #expect(fake.controller.softwareVolumeActive)
    }

    @Test("Switching from software to hardware mode stops the software tap")
    @MainActor
    func switchingToHardwareStopsSoftwareTap() {
        let fake = MasterOutputFake()
        let softwareDevice = makeOutputDevice(uid: "shared-uid", mechanisms: [])
        let hardwareDevice = makeOutputDevice(uid: "shared-uid", mechanisms: [.virtualMain])

        fake.controller.apply(device: softwareDevice, masterVolume: 0.5, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.runningUID == "shared-uid")
        #expect(fake.controller.softwareVolumeActive)

        fake.controller.apply(device: hardwareDevice, masterVolume: 0.5, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.stopCalls == 1)
        #expect(fake.runningUID == nil)
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.hardwareWrites.count == 1)
    }

    @Test("Hardware write failure falls back to software volume without recreating the tap")
    @MainActor
    func hardwareWriteFailureFallsBackToSoftware() {
        let fake = MasterOutputFake()
        fake.hardwareWriteResult = false
        let device = makeOutputDevice(uid: "built-in", mechanisms: [.virtualMain])

        fake.controller.apply(device: device, masterVolume: 0.8, masterMuted: false, masterBalance: 0, forced: false)
        // One failed hardware write + one best-effort unity normalization attempt.
        #expect(fake.hardwareWrites.count == 2)
        #expect(fake.hardwareWrites.last?.state.volume == 1.0)
        #expect(fake.hardwareWrites.last?.state.muted == false)
        #expect(fake.startCalls == ["built-in"])
        #expect(fake.controller.softwareVolumeActive)
        #expect(fake.controller.activeAction == .softwareVolume)
        #expect(fake.controller.lastError == nil)

        fake.controller.apply(device: device, masterVolume: 0.3, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.hardwareWrites.count == 2, "Fallback state should avoid retrying hardware writes on every update")
        #expect(fake.startCalls == ["built-in"])
        #expect(fake.tapUpdates.last?.gain == 0.3)
        #expect(fake.controller.softwareVolumeActive)
    }

    @Test("Removing the output device stops the global software tap")
    @MainActor
    func removingDeviceStopsTap() {
        let fake = MasterOutputFake()
        let device = makeOutputDevice(uid: "usb-dac", mechanisms: [])

        fake.controller.apply(device: device, masterVolume: 0.5, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.controller.softwareVolumeActive)

        fake.controller.apply(device: nil, masterVolume: 0.5, masterMuted: false, masterBalance: 0, forced: false)
        #expect(fake.stopCalls == 1)
        #expect(fake.runningUID == nil)
        #expect(!fake.controller.softwareVolumeActive)
        #expect(fake.controller.activeAction == .noDevice)
    }
}

@MainActor
private final class MasterOutputFake {
    var runningUID: String?
    var startCalls: [String] = []
    var stopCalls = 0
    var startError: Error?
    var hardwareWriteResult = true
    var hardwareWrites: [(uid: String, state: HardwareOutputWriteState)] = []
    var tapUpdates: [(gain: Float, balance: Float)] = []

    lazy var controller = MasterOutputController(
        startTap: { [weak self] device in
            guard let self else { return }
            self.startCalls.append(device.uid)
            if let startError = self.startError {
                throw startError
            }
            self.runningUID = device.uid
        },
        stopTap: { [weak self] in
            guard let self else { return }
            self.stopCalls += 1
            self.runningUID = nil
        },
        updateTapParameters: { [weak self] gain, balance in
            self?.tapUpdates.append((gain, balance))
        },
        runningTapDeviceUID: { [weak self] in
            self?.runningUID
        },
        writeHardwareState: { [weak self] state, device in
            guard let self else { return false }
            self.hardwareWrites.append((device.uid, state))
            return self.hardwareWriteResult
        }
    )
}

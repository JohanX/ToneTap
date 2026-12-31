import AudioToolbox
import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

@Suite("Hardware output volume/mute synchronization")
struct HardwareOutputSyncTests {
    @Test("External volume changes update state without disturbing hardware mute")
    func externalVolumePolicy() {
        #expect(HardwareOutputSyncPolicy.volumeChange(
            hardwareVolume: 0.42,
            currentVolume: 0.75,
            currentMuted: false,
            hardwareMuteSupported: true
        ) == HardwareOutputStateUpdate(volume: 0.42))

        // Tiny quantization noise is ignored.
        #expect(HardwareOutputSyncPolicy.volumeChange(
            hardwareVolume: 0.7502,
            currentVolume: 0.75,
            currentMuted: false,
            hardwareMuteSupported: true
        ) == nil)

        // A real hardware mute control owns mute state, so volume changes must not
        // clear masterMuted.
        #expect(HardwareOutputSyncPolicy.volumeChange(
            hardwareVolume: 0.4,
            currentVolume: 0.8,
            currentMuted: true,
            hardwareMuteSupported: true
        ) == HardwareOutputStateUpdate(volume: 0.4, muted: nil))

        // Without a hardware mute control, non-zero hardware volume is unmuted.
        #expect(HardwareOutputSyncPolicy.volumeChange(
            hardwareVolume: 0.4,
            currentVolume: 0.8,
            currentMuted: true,
            hardwareMuteSupported: false
        ) == HardwareOutputStateUpdate(volume: 0.4, muted: false))

        // External volume zero on an unmuted volume-only device updates the
        // volume without inventing a hardware mute state.
        #expect(HardwareOutputSyncPolicy.volumeChange(
            hardwareVolume: 0.0,
            currentVolume: 0.8,
            currentMuted: false,
            hardwareMuteSupported: false
        ) == HardwareOutputStateUpdate(volume: 0.0, muted: nil))
    }

    @Test("External mute changes update state")
    func externalMutePolicy() {
        #expect(HardwareOutputSyncPolicy.muteChange(hardwareMuted: true, currentMuted: false) == true)
        #expect(HardwareOutputSyncPolicy.muteChange(hardwareMuted: false, currentMuted: true) == false)
        #expect(HardwareOutputSyncPolicy.muteChange(hardwareMuted: true, currentMuted: true) == nil)
        #expect(HardwareOutputSyncPolicy.muteChange(hardwareMuted: false, currentMuted: false) == nil)
    }

    @Test("Own writes are suppressed as echoes while external changes clear suppression")
    func echoSuppression() {
        var suppressor = HardwareOutputEchoSuppressor(volumeTolerance: 0.01)
        #expect(!suppressor.hasPendingWrites)

        suppressor.recordOwnVolumeWrite(0.5)
        suppressor.recordOwnMuteWrite(true)
        #expect(suppressor.hasPendingWrites)

        // Matching and repeated notifications for our own write are ignored.
        let firstVolumeEcho = suppressor.isVolumeEcho(0.5)
        #expect(firstVolumeEcho)
        let repeatedVolumeEcho = suppressor.isVolumeEcho(0.505)
        #expect(repeatedVolumeEcho)
        let firstMuteEcho = suppressor.isMuteEcho(true)
        #expect(firstMuteEcho)
        let repeatedMuteEcho = suppressor.isMuteEcho(true)
        #expect(repeatedMuteEcho)

        // A differing read is external: it clears that property's expectation and
        // will be applied by the state policy.
        let externalVolumeEcho = suppressor.isVolumeEcho(0.7)
        #expect(!externalVolumeEcho)
        let oldVolumeEcho = suppressor.isVolumeEcho(0.5)
        #expect(!oldVolumeEcho, "Expectation was cleared by the external change")
        let pendingMuteEcho = suppressor.isMuteEcho(true)
        #expect(pendingMuteEcho, "Volume change must not consume pending mute echo")

        let externalMuteEcho = suppressor.isMuteEcho(false)
        #expect(!externalMuteEcho)
        let oldMuteEcho = suppressor.isMuteEcho(true)
        #expect(!oldMuteEcho)

        suppressor.recordOwnVolumeWrite(0.2)
        suppressor.recordOwnMuteWrite(false)
        suppressor.reset()
        #expect(!suppressor.hasPendingWrites)
        let resetVolumeEcho = suppressor.isVolumeEcho(0.2)
        #expect(!resetVolumeEcho)
        let resetMuteEcho = suppressor.isMuteEcho(false)
        #expect(!resetMuteEcho)
    }

    @Test("Muted zero-volume fallback echo preserves pre-mute volume until external volume changes")
    func mutedFallbackEchoAndExternalUnmute() {
        var suppressor = HardwareOutputEchoSuppressor()
        let preMuteVolume: Float = 0.8
        var muted = true
        var volume = preMuteVolume

        // ToneTap mutes a device without a hardware mute property by writing 0.0.
        suppressor.recordOwnVolumeWrite(0.0)
        let firstFallbackEcho = suppressor.isVolumeEcho(0.0)
        #expect(firstFallbackEcho)
        let repeatedFallbackEcho = suppressor.isVolumeEcho(0.0)
        #expect(repeatedFallbackEcho)

        // The property notification caused by that write must not overwrite the
        // stored pre-mute volume.
        #expect(volume == preMuteVolume)
        #expect(muted)

        // User raises hardware volume externally: the 0.0 expectation is cleared,
        // and the policy updates volume and clears mute.
        let externalEcho = suppressor.isVolumeEcho(0.3)
        #expect(!externalEcho)
        let update = HardwareOutputSyncPolicy.volumeChange(
            hardwareVolume: 0.3,
            currentVolume: volume,
            currentMuted: muted,
            hardwareMuteSupported: false
        )
        #expect(update == HardwareOutputStateUpdate(volume: 0.3, muted: false))
        if let volumeUpdate = update?.volume { volume = volumeUpdate }
        if let muteUpdate = update?.muted { muted = muteUpdate }
        #expect(volume == 0.3)
        #expect(!muted)
    }

    @Test("Write state preserves volume for hardware mute and uses zero only as fallback")
    func writeStateFallback() {
        let withMute = HardwareOutputWriteState(volume: 0.8, muted: true, usesHardwareMute: true)
        #expect(withMute.effectiveHardwareVolume == 0.8)

        let withoutMute = HardwareOutputWriteState(volume: 0.8, muted: true, usesHardwareMute: false)
        #expect(withoutMute.effectiveHardwareVolume == 0.0)

        let unmuted = HardwareOutputWriteState(volume: 1.4, muted: false, usesHardwareMute: false)
        #expect(unmuted.effectiveHardwareVolume == 1.0)
    }

    @Test("Listener planner registers, refreshes, and removes device/mechanism properties")
    func observationPlannerLifecycle() {
        var planner = HardwareOutputObservationPlanner()
        let main = UInt32(kAudioObjectPropertyElementMain)

        let targetA = HardwareOutputObservationTarget(
            deviceObjectID: 10,
            deviceUID: "device-a",
            volumeMechanism: .virtualMain,
            muteElement: main
        )
        let first = planner.update(target: targetA)
        #expect(first.added == targetA.listenerKeys)
        #expect(first.removed.isEmpty)
        // Active keys represent successfully installed listeners only.
        #expect(planner.activeKeys.isEmpty)
        for key in first.added { planner.markInstalled(key) }
        #expect(planner.activeKeys.count == 2)
        #expect(planner.activeKeys.contains(HardwareOutputListenerKey(
            deviceObjectID: 10,
            deviceUID: "device-a",
            kind: .volume,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput,
            element: main
        )))
        #expect(planner.activeKeys.contains(HardwareOutputListenerKey(
            deviceObjectID: 10,
            deviceUID: "device-a",
            kind: .mute,
            selector: kAudioDevicePropertyMute,
            scope: kAudioDevicePropertyScopeOutput,
            element: main
        )))

        // Repeated reconciliation is a no-op.
        let repeatDelta = planner.update(target: targetA)
        #expect(repeatDelta.isEmpty)

        // Same device, selected mechanism changes from virtual main to scalar 1:
        // only the volume listener is replaced; the unchanged mute listener stays.
        let scalarTarget = HardwareOutputObservationTarget(
            deviceObjectID: 10,
            deviceUID: "device-a",
            volumeMechanism: .scalar(element: 1),
            muteElement: main
        )
        let mechanismDelta = planner.update(target: scalarTarget)
        #expect(mechanismDelta.added == [HardwareOutputListenerKey(
            deviceObjectID: 10,
            deviceUID: "device-a",
            kind: .volume,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 1
        )])
        #expect(mechanismDelta.removed == [HardwareOutputListenerKey(
            deviceObjectID: 10,
            deviceUID: "device-a",
            kind: .volume,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput,
            element: main
        )])
        for key in mechanismDelta.removed { planner.markRemoved(key) }
        for key in mechanismDelta.added { planner.markInstalled(key) }
        #expect(planner.activeKeys.count == 2)

        // Losing hardware mute support removes only the mute listener.
        let noMuteTarget = HardwareOutputObservationTarget(
            deviceObjectID: 10,
            deviceUID: "device-a",
            volumeMechanism: .scalar(element: 1),
            muteElement: nil
        )
        let muteDelta = planner.update(target: noMuteTarget)
        #expect(muteDelta.added.isEmpty)
        #expect(muteDelta.removed == [HardwareOutputListenerKey(
            deviceObjectID: 10,
            deviceUID: "device-a",
            kind: .mute,
            selector: kAudioDevicePropertyMute,
            scope: kAudioDevicePropertyScopeOutput,
            element: main
        )])
        for key in muteDelta.removed { planner.markRemoved(key) }
        #expect(planner.activeKeys.count == 1)

        // New default output: remove all old addresses and add the new device's.
        let targetB = HardwareOutputObservationTarget(
            deviceObjectID: 20,
            deviceUID: "device-b",
            volumeMechanism: .scalar(element: 1),
            muteElement: nil
        )
        let deviceDelta = planner.update(target: targetB)
        #expect(deviceDelta.removed == [HardwareOutputListenerKey(
            deviceObjectID: 10,
            deviceUID: "device-a",
            kind: .volume,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 1
        )])
        #expect(deviceDelta.added == [HardwareOutputListenerKey(
            deviceObjectID: 20,
            deviceUID: "device-b",
            kind: .volume,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: 1
        )])
        for key in deviceDelta.removed { planner.markRemoved(key) }
        for key in deviceDelta.added { planner.markInstalled(key) }
        #expect(planner.activeKeys == targetB.listenerKeys)

        // Switching to software volume removes every hardware observer.
        let noneDelta = planner.update(target: nil)
        #expect(noneDelta.added.isEmpty)
        #expect(noneDelta.removed == targetB.listenerKeys)
        for key in noneDelta.removed { planner.markRemoved(key) }
        #expect(planner.activeKeys.isEmpty)
        #expect(planner.currentTarget == nil)
        let emptyDelta = planner.update(target: nil)
        #expect(emptyDelta.isEmpty)

        // Returning to hardware re-registers cleanly.
        let returnDelta = planner.update(target: targetA)
        #expect(returnDelta.added == targetA.listenerKeys)
        #expect(returnDelta.removed.isEmpty)
        for key in returnDelta.added { planner.markInstalled(key) }
        #expect(planner.activeKeys == targetA.listenerKeys)
    }

    @Test("Listener identity includes device UID and failed installs retry")
    func observationPlannerUIDReuseAndRetry() {
        var planner = HardwareOutputObservationPlanner()
        let main = UInt32(kAudioObjectPropertyElementMain)
        let targetA = HardwareOutputObservationTarget(
            deviceObjectID: 10,
            deviceUID: "device-a",
            volumeMechanism: .scalar(element: 1),
            muteElement: main
        )

        // Simulate a partial install: volume succeeds, mute fails.
        let first = planner.update(target: targetA)
        let keys = Array(first.added)
        #expect(keys.count == 2)
        let installed = keys[0]
        let failed = keys[1]
        planner.markInstalled(installed)
        #expect(planner.activeKeys == [installed])

        // Next reconciliation retries only the key that failed to install.
        let retry = planner.update(target: targetA)
        #expect(retry.added == [failed])
        #expect(retry.removed.isEmpty)
        planner.markInstalled(failed)
        #expect(planner.activeKeys == targetA.listenerKeys)
        #expect(planner.update(target: targetA).isEmpty)

        // Same CoreAudio object ID reused for a different device UID: all keys
        // must be torn down and re-registered even though addresses match.
        let reused = HardwareOutputObservationTarget(
            deviceObjectID: 10,
            deviceUID: "device-reused",
            volumeMechanism: .scalar(element: 1),
            muteElement: main
        )
        let reuseDelta = planner.update(target: reused)
        #expect(reuseDelta.removed == targetA.listenerKeys)
        #expect(reuseDelta.added == reused.listenerKeys)
        #expect(reuseDelta.added.allSatisfy { $0.deviceUID == "device-reused" })
        #expect(reuseDelta.removed.allSatisfy { $0.deviceUID == "device-a" })

        // Simulate successful teardown/registration of the new identity.
        for key in reuseDelta.removed { planner.markRemoved(key) }
        for key in reuseDelta.added { planner.markInstalled(key) }
        #expect(planner.activeKeys == reused.listenerKeys)

        // Failed removals stay in activeKeys and are retried next pass.
        let removeDelta = planner.update(target: nil)
        #expect(removeDelta.removed == reused.listenerKeys)
        let retained = Array(removeDelta.removed)[0]
        let retriedRemoval = Array(removeDelta.removed)[1]
        planner.markRemoved(retained)
        #expect(planner.activeKeys == [retriedRemoval])
        let secondRemoval = planner.update(target: nil)
        #expect(secondRemoval.removed == [retriedRemoval])
        planner.markRemoved(retriedRemoval)
        #expect(planner.activeKeys.isEmpty)
    }
}

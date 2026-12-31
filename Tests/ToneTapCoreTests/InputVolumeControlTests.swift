import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

@Suite("Input volume and mute synchronization")
struct InputVolumeControlTests {
    @Test("Element fallback prefers main and falls back to channel 1")
    func elementFallbackOrder() {
        #expect(InputVolumeControl.elementFallbackOrder == [kAudioObjectPropertyElementMain, 1])

        let readMain = InputVolumeControl.attemptRead(elements: [0, 1]) { element in
            element == 0 ? Float32(0.4) : Float32(0.9)
        }
        #expect(readMain?.value == 0.4)
        #expect(readMain?.element == 0)

        let readFallback = InputVolumeControl.attemptRead(elements: [0, 1]) { element in
            element == 1 ? Float32(0.7) : nil
        }
        #expect(readFallback?.value == 0.7)
        #expect(readFallback?.element == 1)

        let noRead: (value: Float32, element: UInt32)? = InputVolumeControl.attemptRead(elements: [0, 1]) { _ in nil }
        #expect(noRead == nil)

        var writeAttempts: [UInt32] = []
        let written = InputVolumeControl.attemptWrite(elements: [0, 1]) { element in
            writeAttempts.append(element)
            return element == 1
        }
        #expect(written == 1)
        #expect(writeAttempts == [0, 1])

        #expect(InputVolumeControl.attemptWrite(elements: [0, 1]) { _ in false } == nil)
    }

    @Test("Hardware mute is used without clobbering stored volume")
    func hardwareMutePreservesStoredVolume() {
        // Hardware mute supported, volume reads 0 while muted: keep stored volume.
        let mutedZero = InputStateReconciliation.resolve(
            hardwareVolume: 0,
            hardwareMuted: true,
            storedVolume: 0.72,
            storedMuted: false
        )
        #expect(mutedZero == InputResolvedState(volume: 0.72, muted: true))

        // Hardware mute retained a nonzero volume: reflect both.
        let mutedWithVolume = InputStateReconciliation.resolve(
            hardwareVolume: 0.6,
            hardwareMuted: true,
            storedVolume: 0.72,
            storedMuted: false
        )
        #expect(mutedWithVolume == InputResolvedState(volume: 0.6, muted: true))

        // Unmuted hardware volume updates stored volume.
        let unmuted = InputStateReconciliation.resolve(
            hardwareVolume: 0.45,
            hardwareMuted: false,
            storedVolume: 0.72,
            storedMuted: true
        )
        #expect(unmuted == InputResolvedState(volume: 0.45, muted: false))
    }

    @Test("Volume-zero mute fallback retains unmute volume")
    func volumeZeroMuteFallback() {
        // No hardware mute property: zero means muted, stored volume is retained.
        let muted = InputStateReconciliation.resolve(
            hardwareVolume: 0,
            hardwareMuted: nil,
            storedVolume: 0.65,
            storedMuted: false
        )
        #expect(muted == InputResolvedState(volume: 0.65, muted: true))

        let audible = InputStateReconciliation.resolve(
            hardwareVolume: 0.3,
            hardwareMuted: nil,
            storedVolume: 0.65,
            storedMuted: true
        )
        #expect(audible == InputResolvedState(volume: 0.3, muted: false))

        // Missing readings preserve stored state.
        let unavailable = InputStateReconciliation.resolve(
            hardwareVolume: nil,
            hardwareMuted: nil,
            storedVolume: 0.65,
            storedMuted: true
        )
        #expect(unavailable == InputResolvedState(volume: 0.65, muted: true))

        // No hardware mute and nonzero hardware volume means audible.
        let nonzeroWithoutHardwareMute = InputStateReconciliation.resolve(
            hardwareVolume: 0.5,
            hardwareMuted: nil,
            storedVolume: 0.65,
            storedMuted: true
        )
        #expect(nonzeroWithoutHardwareMute == InputResolvedState(volume: 0.5, muted: false))
    }

    @Test("Write plan encodes mute as zero only without working hardware mute")
    func writePlan() {
        #expect(InputStateReconciliation.volumeToWrite(
            volume: 0.65,
            muted: true,
            hardwareMuteApplied: true
        ) == 0.65)
        #expect(InputStateReconciliation.volumeToWrite(
            volume: 0.65,
            muted: true,
            hardwareMuteApplied: false
        ) == 0)
        #expect(InputStateReconciliation.volumeToWrite(
            volume: 0.65,
            muted: false,
            hardwareMuteApplied: false
        ) == 0.65)
        #expect(InputStateReconciliation.volumeToWrite(
            volume: 4,
            muted: false,
            hardwareMuteApplied: true
        ) == 1)
        #expect(InputStateReconciliation.volumeToWrite(
            volume: .nan,
            muted: false,
            hardwareMuteApplied: true
        ) == InputStateReconciliation.defaultVolume)
    }
}

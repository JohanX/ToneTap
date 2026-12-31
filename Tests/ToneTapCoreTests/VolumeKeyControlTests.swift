import Foundation
import Testing
@testable import ToneTapCore

@Suite("System volume key control")
struct VolumeKeyControlTests {
    @Test("Parses only volume up/down/mute aux-control events and their phases")
    func eventParsing() {
        func flags(_ state: Int, extra: Int = 0) -> Int {
            (state << 8) | extra
        }

        #expect(VolumeKeyPolicy.event(keyCode: 0, flags: flags(VolumeKeyPolicy.keyDownState))
            == VolumeKeyEvent(action: .volumeUp, phase: .down))
        #expect(VolumeKeyPolicy.event(keyCode: 1, flags: flags(VolumeKeyPolicy.keyUpState))
            == VolumeKeyEvent(action: .volumeDown, phase: .up))
        #expect(VolumeKeyPolicy.event(keyCode: 7, flags: flags(VolumeKeyPolicy.keyDownState, extra: 0x20))
            == VolumeKeyEvent(action: .toggleMute, phase: .down))
        #expect(VolumeKeyPolicy.event(keyCode: 0, flags: flags(VolumeKeyPolicy.keyRepeatState))
            == VolumeKeyEvent(action: .volumeUp, phase: .repeatKey))

        // Brightness/playback keys and unknown phases are ignored.
        #expect(VolumeKeyPolicy.event(keyCode: 2, flags: flags(VolumeKeyPolicy.keyDownState)) == nil)
        #expect(VolumeKeyPolicy.event(keyCode: 16, flags: flags(VolumeKeyPolicy.keyDownState)) == nil)
        #expect(VolumeKeyPolicy.event(keyCode: 0, flags: 0) == nil)
        #expect(VolumeKeyPolicy.event(keyCode: 0, flags: flags(0x55)) == nil)
    }

    @Test("Mute-key repeats are ignored while volume repeats apply")
    func repeatPolicy() {
        #expect(VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .volumeUp, phase: .down)))
        #expect(VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .volumeUp, phase: .repeatKey)))
        #expect(VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .volumeDown, phase: .repeatKey)))
        #expect(!VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .volumeUp, phase: .up)))
        #expect(!VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .volumeDown, phase: .up)))

        #expect(VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .toggleMute, phase: .down)))
        #expect(!VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .toggleMute, phase: .repeatKey)))
        #expect(!VolumeKeyPolicy.shouldApply(VolumeKeyEvent(action: .toggleMute, phase: .up)))
    }

    @Test("Volume keys step, clamp, unmute, and toggle mute symmetrically")
    func stateTransitions() {
        let unmuted = VolumeKeyState(volume: 0.5, muted: false)

        let up = VolumeKeyPolicy.apply(.volumeUp, to: unmuted)
        #expect(abs(up.volume - 0.5625) < 0.0001)
        #expect(!up.muted)

        let down = VolumeKeyPolicy.apply(.volumeDown, to: unmuted)
        #expect(abs(down.volume - 0.4375) < 0.0001)
        #expect(!down.muted)

        let maxed = VolumeKeyPolicy.apply(.volumeUp, to: VolumeKeyState(volume: 1, muted: true))
        #expect(maxed.volume == 1)
        #expect(!maxed.muted, "Volume up must unmute even when already at 100%")

        let floor = VolumeKeyPolicy.apply(.volumeDown, to: VolumeKeyState(volume: 0.02, muted: false))
        #expect(floor.volume == 0)
        #expect(!floor.muted)

        let muted = VolumeKeyPolicy.apply(.toggleMute, to: unmuted)
        #expect(muted.volume == 0.5)
        #expect(muted.muted)

        let unmutedByDown = VolumeKeyPolicy.apply(.volumeDown, to: VolumeKeyState(volume: 0.5, muted: true))
        #expect(abs(unmutedByDown.volume - 0.4375) < 0.0001)
        #expect(!unmutedByDown.muted)

        let zeroMutedStaysMutedOnDown = VolumeKeyPolicy.apply(.volumeDown, to: VolumeKeyState(volume: 0, muted: true))
        #expect(zeroMutedStaysMutedOnDown.volume == 0)
        #expect(zeroMutedStaysMutedOnDown.muted)

        let zeroMutedUnmutesOnUp = VolumeKeyPolicy.apply(.volumeUp, to: VolumeKeyState(volume: 0, muted: true))
        #expect(abs(zeroMutedUnmutesOnUp.volume - VolumeKeyPolicy.step) < 0.0001)
        #expect(!zeroMutedUnmutesOnUp.muted)
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import ToneTapCore

@Suite("Native volume HUD layout and behavior")
struct VolumeHUDLayoutTests {
    @Test("Selects the native HUD design from the OS version")
    func appearanceSelection() {
        func appearance(_ major: Int, _ minor: Int) -> VolumeHUDAppearance {
            VolumeHUDAppearance.forOperatingSystem(
                OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            )
        }

        #expect(appearance(26, 0) == .labelledTahoe)
        #expect(appearance(26, 2) == .labelledTahoe)
        #expect(appearance(26, 5) == .labelledTahoe)
        #expect(appearance(27, 0) == .labelledGoldenGate)
        #expect(appearance(27, 1) == .labelledGoldenGate)
        #expect(appearance(27, 2) == .segmented)
        #expect(appearance(27, 5) == .segmented)
        #expect(appearance(28, 0) == .segmented)
    }

    @Test("Capsule sizes, corner radii, and trailing insets match the measured OS designs")
    func capsuleMetrics() {
        #expect(VolumeHUDAppearance.labelledTahoe.capsuleSize == CGSize(width: 292, height: 64))
        #expect(VolumeHUDAppearance.labelledTahoe.cornerRadius == 24)
        #expect(VolumeHUDAppearance.labelledTahoe.trailingInset == 10)
        #expect(VolumeHUDAppearance.labelledTahoe.hasTextLabel)

        #expect(VolumeHUDAppearance.labelledGoldenGate.capsuleSize == CGSize(width: 294, height: 64))
        #expect(VolumeHUDAppearance.labelledGoldenGate.cornerRadius == 20)
        #expect(VolumeHUDAppearance.labelledGoldenGate.trailingInset == 17)
        #expect(VolumeHUDAppearance.labelledGoldenGate.hasTextLabel)

        #expect(VolumeHUDAppearance.segmented.capsuleSize == CGSize(width: 308, height: 66))
        #expect(VolumeHUDAppearance.segmented.cornerRadius == 33)
        #expect(VolumeHUDAppearance.segmented.trailingInset == 9.5)
        #expect(!VolumeHUDAppearance.segmented.hasTextLabel)

        #expect(VolumeHUDAppearance.labelledTahoe.topInset == 10)
        #expect(VolumeHUDAppearance.labelledGoldenGate.topInset == 10)
        #expect(VolumeHUDAppearance.segmented.topInset == 10)
        #expect(VolumeHUDAppearance.labelledGoldenGate.tickOpacity > VolumeHUDAppearance.labelledTahoe.tickOpacity)
    }

    @Test("Labelled slider ticks and fill end on the measured positions")
    func labelledSliderGeometry() {
        #expect(VolumeHUDLabelledMetrics.tickCount == 17)
        #expect(VolumeHUDLabelledMetrics.tickCenterX(0) == 35)
        #expect(abs(VolumeHUDLabelledMetrics.tickCenterX(8) - 141) < 0.0001)
        #expect(abs(VolumeHUDLabelledMetrics.tickCenterX(16) - 247) < 0.0001)

        // Native reference at 50%: fill ends at x = 141, on tick 8.
        #expect(abs(VolumeHUDLabelledMetrics.fillEndX(level: 0.5) - 141) < 0.0001)
        #expect(abs(VolumeHUDLabelledMetrics.fillWidth(level: 0.5) - 111) < 0.0001)
        // 100% fills the whole track; 0/muted has no fill.
        #expect(VolumeHUDLabelledMetrics.fillEndX(level: 1) == 252)
        #expect(VolumeHUDLabelledMetrics.fillWidth(level: 1) == 222)
        #expect(VolumeHUDLabelledMetrics.fillWidth(level: 0) == 0)
        #expect(VolumeHUDLabelledMetrics.fillWidth(level: -1) == 0)
        // Each 1/16 step ends on its tick until the top of the range.
        for step in 1...15 {
            let level = Double(step) / 16.0
            #expect(abs(VolumeHUDLabelledMetrics.fillEndX(level: level)
                - VolumeHUDLabelledMetrics.tickCenterX(step)) < 0.0001)
        }
    }

    @Test("Segmented bar has 16 segments over 214pt with one-point gaps")
    func segmentedBarGeometry() {
        #expect(VolumeHUDSegmentedMetrics.segmentCount == 16)
        #expect(abs(VolumeHUDSegmentedMetrics.segmentWidth - 12.4375) < 0.0001)
        #expect(VolumeHUDSegmentedMetrics.barLeading == 62.5)
        #expect(VolumeHUDSegmentedMetrics.barLength == 214)
        #expect(VolumeHUDSegmentedMetrics.barHeight == 4)
        #expect(abs((VolumeHUDSegmentedMetrics.segmentStart(15)
            + VolumeHUDSegmentedMetrics.segmentWidth) - 214) < 0.001)

        // At 15.25/16 the last segment holds 2.41pt of fill: the fill spans the
        // whole bar rather than one segment's share.
        let intoLast = VolumeHUDSegmentedMetrics.fillLength(level: 15.25 / 16)
            - VolumeHUDSegmentedMetrics.segmentStart(15)
        #expect(abs(intoLast - 2.41) < 0.02)
        #expect(VolumeHUDSegmentedMetrics.fillLength(level: 0) == 0)
        #expect(VolumeHUDSegmentedMetrics.fillLength(level: 1) == 214)
        #expect(VolumeHUDSegmentedMetrics.fillLength(level: 2) == 214)
        #expect(VolumeHUDSegmentedMetrics.fillLength(level: -1) == 0)
    }

    @Test("Segmented glyph follows level, mute, and speaker/device categories")
    func segmentedGlyphs() {
        func symbol(_ level: Double, muted: Bool = false, device: String = "") -> String {
            VolumeHUDSegmentedMetrics.symbolName(level: level, muted: muted, deviceName: device)
        }

        #expect(symbol(0) == "speaker.slash.fill")
        #expect(symbol(1.0 / 16) == "speaker.wave.1.fill")
        #expect(symbol(5.0 / 16) == "speaker.wave.1.fill")
        #expect(symbol(6.0 / 16) == "speaker.wave.2.fill")
        #expect(symbol(10.0 / 16) == "speaker.wave.2.fill")
        #expect(symbol(11.0 / 16) == "speaker.wave.3.fill")
        #expect(symbol(1) == "speaker.wave.3.fill")
        #expect(symbol(0.5, muted: true) == "speaker.slash.fill")
        #expect(symbol(0, device: "ALESIS io|2") == "speaker.slash.fill")
        #expect(symbol(0.5, device: "ALESIS io|2") == "speaker.wave.2.fill")

        #expect(symbol(0.5, device: "AirPods Pro") == "airpodspro")
        #expect(symbol(0.5, device: "AirPods Max") == "airpodsmax")
        #expect(symbol(0.5, device: "AirPods") == "airpods")
        #expect(symbol(0.5, device: "WH-1000XM5 Headphones") == "headphones")
        #expect(symbol(0.5, muted: true, device: "AirPods Pro") == "speaker.slash.fill")
    }

    @Test("Segmented glyph bounce follows the measured press rules")
    func bouncePolicy() {
        func bounce(
            visible: Bool,
            oldVolume: Float,
            oldMuted: Bool = false,
            newVolume: Float,
            newMuted: Bool = false
        ) -> Bool {
            VolumeHUDMotion.shouldBounce(
                wasVisible: visible,
                previousVolume: oldVolume,
                previousMuted: oldMuted,
                newVolume: newVolume,
                newMuted: newMuted
            )
        }

        // Reaching an end on an already-visible HUD bounces.
        #expect(bounce(visible: true, oldVolume: 15.0 / 16, newVolume: 1))
        #expect(bounce(visible: true, oldVolume: 1.0 / 16, newVolume: 0))
        // Bringing the HUD in, repeated presses at an end, and unmuting do not.
        #expect(!bounce(visible: false, oldVolume: 15.0 / 16, newVolume: 1))
        #expect(!bounce(visible: true, oldVolume: 1, newVolume: 1))
        #expect(!bounce(visible: true, oldVolume: 0, newVolume: 0))
        #expect(!bounce(visible: true, oldVolume: 0.5, newVolume: 0.5625))
        // Muting while up bounces; unmuting does not.
        #expect(bounce(visible: true, oldVolume: 0.5, newVolume: 0.5, newMuted: true))
        #expect(!bounce(visible: true, oldVolume: 0.5, oldMuted: true, newVolume: 0.5, newMuted: false))
        #expect(!bounce(visible: true, oldVolume: 0, oldMuted: true, newVolume: 1.0 / 16, newMuted: false))
    }

    @Test("Fill slides only on an already-visible HUD; hold/exit timings are stable")
    func slideAndTiming() {
        #expect(VolumeHUDMotion.shouldSlideFill(wasVisible: true))
        #expect(!VolumeHUDMotion.shouldSlideFill(wasVisible: false))
        #expect(VolumeHUDMotion.fillSlideDuration == 0.13)
        #expect(VolumeHUDMotion.holdDuration == 1.5)
        #expect(VolumeHUDMotion.exitDuration == 0.45)
    }
}

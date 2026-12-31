import AppKit
import SwiftUI
import ToneTapCore

struct SegmentedLevelMeter: View {
    let activeSegments: Int
    let muted: Bool
    let palette: ToneTapPalette
    private let segments = 8

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                let active = !muted && i < activeSegments
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(active ? (i >= 7 ? palette.amber : palette.accent) : palette.track)
                    .frame(width: 6, height: 3.5)
            }
        }
    }
}

/// Observes only the row-scoped meter model so 11 Hz level changes do not
/// re-evaluate the parent ToneTap window view or the side drawer.
struct AppLevelMeterView: View {
    @ObservedObject var meterLevels: MeterLevelsModel
    let bundleID: String
    let muted: Bool
    let palette: ToneTapPalette

    var body: some View {
        SegmentedLevelMeter(
            activeSegments: meterLevels.activeSegments(for: bundleID),
            muted: muted,
            palette: palette
        )
    }
}

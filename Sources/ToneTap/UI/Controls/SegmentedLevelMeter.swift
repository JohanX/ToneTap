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

/// Observes only one row's meter model so level changes for an app invalidate
/// just that app's meter, never sibling rows or the parent window view.
struct AppLevelMeterView: View {
    @ObservedObject var row: MeterRowModel
    let muted: Bool
    let palette: ToneTapPalette

    var body: some View {
        SegmentedLevelMeter(
            activeSegments: row.activeSegments,
            muted: muted,
            palette: palette
        )
    }
}

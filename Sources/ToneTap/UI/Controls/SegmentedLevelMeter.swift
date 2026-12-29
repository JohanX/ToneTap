import AppKit
import SwiftUI

struct SegmentedLevelMeter: View {
    let level: Double
    let muted: Bool
    let palette: ToneTapPalette
    private let segments = 8

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { i in
                let threshold = Double(i + 1) / Double(segments)
                let active = !muted && level >= (threshold * 0.85)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(active ? (i >= 7 ? palette.amber : palette.accent) : palette.track)
                    .frame(width: 6, height: 3.5)
            }
        }
    }
}

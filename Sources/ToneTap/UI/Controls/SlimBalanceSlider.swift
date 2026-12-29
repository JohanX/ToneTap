import AppKit
import SwiftUI

struct SlimBalanceSlider: View {
    @Binding var value: Double // -1 ... +1
    let palette: ToneTapPalette

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thumbSize: CGFloat = 14
            let usable = max(1, w - thumbSize)
            let frac = max(0, min(1, (value + 1.0) / 2.0))
            let centerX = thumbSize / 2 + usable / 2
            let thumbX = usable * CGFloat(frac)
            let fillStart = min(centerX, thumbX + thumbSize / 2)
            let fillWidth = abs((thumbX + thumbSize / 2) - centerX)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.track)
                    .frame(height: 4)
                    .padding(.horizontal, thumbSize / 2)

                if fillWidth > 1 {
                    Capsule()
                        .fill(palette.accent)
                        .frame(width: fillWidth, height: 4)
                        .offset(x: fillStart)
                }

                Rectangle()
                    .fill(palette.textSecondary.opacity(0.55))
                    .frame(width: 1.5, height: 9)
                    .offset(x: centerX - 0.75)

                Circle()
                    .fill(palette.thumb)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let clamped = max(0, min(1, (gesture.location.x - thumbSize / 2) / usable))
                        let raw = Double(clamped) * 2.0 - 1.0
                        value = abs(raw) < 0.04 ? 0.0 : raw
                    }
            )
            .highPriorityGesture(
                TapGesture(count: 2).onEnded {
                    value = 0.0
                }
            )
        }
        .frame(height: 18)
    }
}

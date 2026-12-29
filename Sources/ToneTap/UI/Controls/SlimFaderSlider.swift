import AppKit
import SwiftUI

struct SlimFaderSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let muted: Bool
    var unityMark: Double? = nil
    let palette: ToneTapPalette

    private var span: Double { max(0.0001, range.upperBound - range.lowerBound) }
    private var fraction: Double { max(0, min(1, (value - range.lowerBound) / span)) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thumbSize: CGFloat = 14
            let trackH: CGFloat = 4.5
            let usable = max(1, w - thumbSize)
            let thumbX = usable * CGFloat(fraction)
            let isOver = unityMark.map { value > $0 + 0.01 } ?? false
            let fillColor = muted ? Color.gray.opacity(0.45) : (isOver ? palette.amber : palette.accent)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.track)
                    .frame(height: trackH)
                    .padding(.horizontal, thumbSize / 2)

                Capsule()
                    .fill(fillColor)
                    .frame(width: max(0, thumbX + thumbSize / 2 - 4), height: trackH)
                    .padding(.leading, thumbSize / 2)

                if let unity = unityMark, unity < range.upperBound {
                    let uFrac = (unity - range.lowerBound) / span
                    Rectangle()
                        .fill(palette.textSecondary.opacity(0.55))
                        .frame(width: 1.5, height: 9)
                        .offset(x: thumbSize / 2 + usable * CGFloat(uFrac) - 0.75)
                }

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
                        value = range.lowerBound + Double(clamped) * span
                    }
            )
        }
        .frame(height: 18)
    }
}

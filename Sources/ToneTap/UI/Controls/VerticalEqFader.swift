import AppKit
import SwiftUI

struct VerticalEqFader: View {
    let label: String
    @Binding var value: Double
    let accentValue: Bool
    let palette: ToneTapPalette

    private var readout: String {
        let rounded = (value * 2).rounded() / 2
        if abs(rounded) < 0.05 { return "0" }
        let formatted = rounded.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(rounded))" : String(format: "%.1f", rounded)
        return rounded > 0 ? "+\(formatted)" : formatted
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(readout)
                .font(.system(size: 9, weight: accentValue ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(accentValue ? palette.accent : palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            GeometryReader { geo in
                let h = geo.size.height
                let w = geo.size.width
                let capH: CGFloat = 10
                let usable = max(1, h - capH)
                let norm = max(0, min(1, (12.0 - value) / 24.0))
                let capY = usable * CGFloat(norm)

                ZStack(alignment: .top) {
                    Capsule()
                        .fill(palette.track)
                        .frame(width: 4, height: h - capH)
                        .offset(y: capH / 2)

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(palette.thumb)
                        .frame(width: 18, height: capH)
                        .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.black.opacity(0.30), lineWidth: 0.75))
                        .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
                        .offset(y: capY)
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let clamped = max(0, min(1, (gesture.location.y - capH / 2) / usable))
                            let raw = 12.0 - Double(clamped) * 24.0
                            value = (raw * 2).rounded() / 2
                        }
                )
                .highPriorityGesture(
                    TapGesture(count: 2).onEnded {
                        value = 0
                    }
                )
            }
            .frame(height: 88)

            Text(label)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

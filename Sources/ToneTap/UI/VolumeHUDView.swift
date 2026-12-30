import SwiftUI

@MainActor
final class VolumeHUDModel: ObservableObject {
    @Published var volume: Float = 0
    @Published var muted: Bool = false
}

/// Compact system-style volume HUD shown while ToneTap consumes the keyboard
/// volume keys for software-controlled output devices (such as USB interfaces
/// without CoreAudio hardware volume properties).
struct VolumeHUDView: View {
    @ObservedObject var model: VolumeHUDModel

    private var clampedVolume: Double {
        Double(max(0, min(1, model.volume)))
    }

    private var symbolName: String {
        if model.muted { return "speaker.slash.fill" }
        switch clampedVolume {
        case ..<0.001: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbolName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .frame(width: 28)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                    Capsule()
                        .fill(Color.white.opacity(model.muted ? 0.36 : 0.94))
                        .frame(width: max(0, geo.size.width * (model.muted ? 0 : clampedVolume)))
                }
                .frame(height: 6)
                .frame(maxHeight: .infinity)
            }
            .frame(height: 20)

            Text(model.muted ? "Muted" : "\(Int((clampedVolume * 100).rounded()))%")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.88))
                .monospacedDigit()
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .frame(width: 236, height: 64)
        .background(
            ZStack {
                VisualEffectGlass(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 18)
                Color.black.opacity(0.30)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.42), radius: 12, x: 0, y: 5)
        .padding(14)
    }
}

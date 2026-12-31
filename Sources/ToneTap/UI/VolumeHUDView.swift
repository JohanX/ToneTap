import SwiftUI
import ToneTapCore

@MainActor
final class VolumeHUDModel: ObservableObject {
    @Published var volume: Float = 0
    @Published var muted: Bool = false
    /// Fill level used by the segmented bar. Kept separate so the fill can
    /// slide while the glyph switches immediately on mute/unmute.
    @Published var displayLevel: Double = 0
    @Published var title: String = "Volume"
    @Published var appearance: VolumeHUDAppearance = .labelledTahoe
    @Published var bounce: Int = 0
}

/// Native-style volume HUD content for the software-volume path (such as the
/// Alesis io|2, whose CoreAudio device exposes no hardware volume properties).
/// On macOS 26 and 27.0-27.1 this is the labelled ticked capsule; on macOS
/// 27.2+ it is the unlabelled capsule with one glyph and a 16-segment bar.
struct VolumeHUDView: View {
    @ObservedObject var model: VolumeHUDModel

    var body: some View {
        Group {
            switch model.appearance {
            case .labelledTahoe, .labelledGoldenGate:
                LabelledVolumeHUDContent(model: model, appearance: model.appearance)
            case .segmented:
                SegmentedVolumeHUDContent(model: model)
            }
        }
        .frame(
            width: model.appearance.capsuleSize.width,
            height: model.appearance.capsuleSize.height
        )
    }
}

private struct LabelledVolumeHUDContent: View {
    @ObservedObject var model: VolumeHUDModel
    let appearance: VolumeHUDAppearance

    private var displayLevel: Double {
        guard !model.muted else { return 0 }
        return min(max(Double(model.volume), 0), 1)
    }

    var body: some View {
        let size = appearance.capsuleSize
        let trackOpacity = VolumeHUDLabelledMetrics.trackOpacity
        let tickOpacity = appearance.tickOpacity
        let tickDiameter = VolumeHUDLabelledMetrics.tickDiameter
        let fillWidth = VolumeHUDLabelledMetrics.fillWidth(level: displayLevel)

        ZStack(alignment: .topLeading) {
            Text(model.title)
                .font(.system(size: VolumeHUDLabelledMetrics.titleFontSize, weight: .medium))
                .foregroundStyle(Color.white.opacity(VolumeHUDLabelledMetrics.titleOpacity))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(
                    width: max(0, size.width - VolumeHUDLabelledMetrics.titleLeading - 12),
                    height: VolumeHUDLabelledMetrics.titleLineHeight,
                    alignment: .leading
                )
                .offset(
                    x: VolumeHUDLabelledMetrics.titleLeading,
                    y: appearance.titleTopOffset
                )

            // Draw the slider track, fill, and ticks in one Canvas so their
            // subpixel positions stay exact instead of using an inactive-window
            // SwiftUI Slider (which dims in ToneTap's non-key HUD panel).
            Canvas { context, _ in
                let trackRect = CGRect(
                    x: VolumeHUDLabelledMetrics.trackLeading,
                    y: VolumeHUDLabelledMetrics.trackTop,
                    width: VolumeHUDLabelledMetrics.trackWidth,
                    height: VolumeHUDLabelledMetrics.trackHeight
                )
                context.fill(
                    Path(
                        roundedRect: trackRect,
                        cornerRadius: VolumeHUDLabelledMetrics.trackHeight / 2
                    ),
                    with: .color(.white.opacity(trackOpacity))
                )

                if fillWidth > 0 {
                    let fillRect = CGRect(
                        x: VolumeHUDLabelledMetrics.trackLeading,
                        y: VolumeHUDLabelledMetrics.trackTop,
                        width: fillWidth,
                        height: VolumeHUDLabelledMetrics.trackHeight
                    )
                    context.fill(
                        Path(
                            roundedRect: fillRect,
                            cornerRadius: min(VolumeHUDLabelledMetrics.trackHeight / 2, fillWidth / 2)
                        ),
                        with: .color(.white)
                    )
                }

                for index in 0..<VolumeHUDLabelledMetrics.tickCount {
                    let centerX = VolumeHUDLabelledMetrics.tickCenterX(index)
                    let dotRect = CGRect(
                        x: centerX - tickDiameter / 2,
                        y: VolumeHUDLabelledMetrics.tickCenterY - tickDiameter / 2,
                        width: tickDiameter,
                        height: tickDiameter
                    )
                    context.fill(
                        Path(ellipseIn: dotRect),
                        with: .color(.white.opacity(tickOpacity))
                    )
                }
            }
            .frame(width: size.width, height: size.height)

            Image(systemName: "speaker.fill")
                .font(.system(size: VolumeHUDLabelledMetrics.speakerPointSize, weight: .regular))
                .foregroundStyle(.white)
                .position(
                    x: VolumeHUDLabelledMetrics.leftIconCenter.x,
                    y: VolumeHUDLabelledMetrics.leftIconCenter.y
                )

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: VolumeHUDLabelledMetrics.speakerPointSize, weight: .regular))
                .foregroundStyle(.white)
                .position(
                    x: VolumeHUDLabelledMetrics.rightIconCenter.x,
                    y: VolumeHUDLabelledMetrics.rightIconCenter.y
                )
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

private struct SegmentedVolumeHUDContent: View {
    @ObservedObject var model: VolumeHUDModel

    private var symbolName: String {
        VolumeHUDSegmentedMetrics.symbolName(
            level: Double(model.volume),
            muted: model.muted,
            deviceName: model.title
        )
    }

    private var fillWidth: CGFloat {
        VolumeHUDSegmentedMetrics.fillLength(level: model.displayLevel)
    }

    var body: some View {
        let size = VolumeHUDAppearance.segmented.capsuleSize

        HStack(spacing: 0) {
            Image(systemName: symbolName)
                .font(.system(size: VolumeHUDSegmentedMetrics.glyphPointSize, weight: .medium))
                .foregroundStyle(.white)
                .symbolEffect(.bounce, value: model.bounce)
                .padding(.leading, VolumeHUDSegmentedMetrics.glyphLeading)
                .frame(width: VolumeHUDSegmentedMetrics.barLeading, alignment: .leading)

            ZStack(alignment: .leading) {
                SegmentsShape()
                    .fill(Color.white.opacity(VolumeHUDSegmentedMetrics.emptyLiftOpacity))
                    .blendMode(.plusLighter)
                SegmentsShape()
                    .fill(.white)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(
                                width: max(0, fillWidth),
                                height: VolumeHUDSegmentedMetrics.barHeight
                            )
                    }
            }
            .frame(
                width: VolumeHUDSegmentedMetrics.barLength,
                height: VolumeHUDSegmentedMetrics.barHeight
            )

            Spacer(minLength: 0)
        }
        .offset(y: VolumeHUDSegmentedMetrics.rowOffset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .frame(width: size.width, height: size.height)
    }
}

/// 16 segments spanning the bar, rounded only at its two outer ends.
private struct SegmentsShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = rect.height / 2
        let count = VolumeHUDSegmentedMetrics.segmentCount
        for index in 0..<count {
            let segment = CGRect(
                x: rect.minX + VolumeHUDSegmentedMetrics.segmentStart(index),
                y: rect.minY,
                width: VolumeHUDSegmentedMetrics.segmentWidth,
                height: rect.height
            )
            let leading: CGFloat = index == 0 ? radius : 0
            let trailing: CGFloat = index == count - 1 ? radius : 0
            path.addRoundedRect(
                in: segment,
                cornerRadii: RectangleCornerRadii(
                    topLeading: leading,
                    bottomLeading: leading,
                    bottomTrailing: trailing,
                    topTrailing: trailing
                )
            )
        }
        return path
    }
}

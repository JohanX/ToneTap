import AppKit
import SwiftUI
import ToneTapCore

private enum EqCurveMetrics {
    static let padL: CGFloat = 24
    static let padR: CGFloat = 8
    static let padT: CGFloat = 8
    static let padB: CGFloat = 16
}

private struct EqCurveInputs: Equatable {
    let bands: [Float]
    let preampDB: Float
    let enabled: Bool
    let highPassHz: Float
    let magicBoost: Bool
}

/// Equatable canvas child: SwiftUI skips re-evaluating its body (and recomputing
/// the exact biquad response curve) unless a DSP input, palette, drag state, or
/// layout size changed. Unrelated engine updates no longer recompute the curve.
private struct EqCurveGraph: View, Equatable {
    let inputs: EqCurveInputs
    let draggingBand: Int?
    let isDark: Bool
    let size: CGSize

    nonisolated static func == (lhs: EqCurveGraph, rhs: EqCurveGraph) -> Bool {
        lhs.inputs == rhs.inputs
            && lhs.draggingBand == rhs.draggingBand
            && lhs.isDark == rhs.isDark
            && lhs.size == rhs.size
    }

    var body: some View {
        let p = ToneTapPalette(isDark: isDark)
        let w = max(1, size.width)
        let h = max(1, size.height)
        let padL = EqCurveMetrics.padL
        let padR = EqCurveMetrics.padR
        let padT = EqCurveMetrics.padT
        let padB = EqCurveMetrics.padB
        let plotW = max(1, w - padL - padR)
        let plotH = max(1, h - padT - padB)
        let zeroY = padT + plotH * 0.5
        let curveDB = EQResponse.responseCurveDB(
            bandsDB: inputs.bands,
            preampDB: inputs.preampDB,
            highPassHz: inputs.highPassHz,
            enabled: inputs.enabled,
            steps: 72,
            magicBoost: inputs.magicBoost
        )

        ZStack {
            Canvas { ctx, _ in
                let gridDBs: [Double] = [12, 6, 0, -6, -12]
                for db in gridDBs {
                    let y = padT + CGFloat((15.0 - db) / 30.0) * plotH
                    var line = Path()
                    line.move(to: CGPoint(x: padL, y: y))
                    line.addLine(to: CGPoint(x: w - padR, y: y))
                    ctx.stroke(
                        line,
                        with: .color(db == 0 ? p.textSecondary.opacity(0.35) : p.textSecondary.opacity(0.14)),
                        style: StrokeStyle(lineWidth: db == 0 ? 1 : 0.75, dash: db == 0 ? [] : [3, 3])
                    )
                    if db == 12 || db == 6 || db == 0 || db == -6 || db == -12 {
                        let label = db > 0 ? "+\(Int(db))" : "\(Int(db))"
                        ctx.draw(
                            Text(label).font(.system(size: 7.5, design: .monospaced)).foregroundColor(p.textSecondary),
                            at: CGPoint(x: 11, y: y)
                        )
                    }
                }

                // Frequency labels
                for freq in EQProcessor.frequencies {
                    let x = padL + CGFloat(freqToNorm(freq)) * plotW
                    let label = freq >= 1000 ? "\(Int(freq / 1000))k" : "\(Int(freq))"
                    ctx.draw(
                        Text(label).font(.system(size: 7.5, design: .monospaced)).foregroundColor(p.textSecondary),
                        at: CGPoint(x: x, y: h - 6)
                    )
                }

                // Smooth curve (exact biquad magnitude response)
                let steps = max(1, curveDB.count - 1)
                var curvePath = Path()
                for i in 0...steps {
                    let norm = Double(i) / Double(steps)
                    let db = curveDB[i]
                    let px = padL + CGFloat(norm) * plotW
                    let py = padT + CGFloat((15.0 - max(-15.0, min(15.0, db))) / 30.0) * plotH
                    if i == 0 { curvePath.move(to: CGPoint(x: px, y: py)) }
                    else { curvePath.addLine(to: CGPoint(x: px, y: py)) }
                }

                var fillPath = curvePath
                fillPath.addLine(to: CGPoint(x: padL + plotW, y: zeroY))
                fillPath.addLine(to: CGPoint(x: padL, y: zeroY))
                fillPath.closeSubpath()

                let curveColor = inputs.enabled ? p.accent : Color.gray.opacity(0.6)
                let fillOpacity = inputs.enabled ? 0.28 : 0.08
                ctx.fill(fillPath, with: .linearGradient(
                    Gradient(colors: [curveColor.opacity(fillOpacity), curveColor.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: padT),
                    endPoint: CGPoint(x: 0, y: padT + plotH)
                ))
                ctx.stroke(curvePath, with: .color(curveColor), lineWidth: 1.75)

                // Interactive nodes
                for idx in 0..<EQProcessor.frequencies.count {
                    let freq = EQProcessor.frequencies[idx]
                    let bandDB = idx < inputs.bands.count ? Double(inputs.bands[idx]) : 0
                    let x = padL + CGFloat(freqToNorm(freq)) * plotW
                    let y = padT + CGFloat((15.0 - max(-15.0, min(15.0, inputs.enabled ? bandDB : 0))) / 30.0) * plotH
                    let r: CGFloat = draggingBand == idx ? 5.0 : 3.5
                    let nodeRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: nodeRect), with: .color(p.isDark ? Color(red: 0.09, green: 0.1, blue: 0.13) : .white))
                    ctx.stroke(Path(ellipseIn: nodeRect), with: .color(curveColor), lineWidth: 1.75)
                }
            }
        }
    }

    private func freqToNorm(_ freq: Double) -> Double {
        let clamped = max(20.0, min(20000.0, freq))
        return log10(clamped / 20.0) / 3.0
    }
}

struct EqCurveCanvas: View {
    let bands: [Float]
    let preampDB: Float
    let enabled: Bool
    let highPassHz: Float
    let magicBoost: Bool
    let palette: ToneTapPalette
    let onBandChange: (Int, Float) -> Void

    @State private var draggingBand: Int?

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let padL = EqCurveMetrics.padL
            let padR = EqCurveMetrics.padR
            let padT = EqCurveMetrics.padT
            let padB = EqCurveMetrics.padB
            let plotW = max(1, w - padL - padR)
            let plotH = max(1, h - padT - padB)

            EqCurveGraph(
                inputs: EqCurveInputs(
                    bands: bands,
                    preampDB: preampDB,
                    enabled: enabled,
                    highPassHz: highPassHz,
                    magicBoost: magicBoost
                ),
                draggingBand: draggingBand,
                isDark: palette.isDark,
                size: geo.size
            )
            .equatable()
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let idx = draggingBand ?? nearestBandIndex(x: gesture.location.x, padL: padL, plotW: plotW)
                        draggingBand = idx
                        let normY = (gesture.location.y - padT) / plotH
                        let rawDB = 15.0 - Double(normY) * 30.0
                        let clamped = max(-12.0, min(12.0, (rawDB * 2.0).rounded() / 2.0))
                        onBandChange(idx, Float(clamped))
                    }
                    .onEnded { _ in
                        draggingBand = nil
                    }
            )
        }
    }

    private func nearestBandIndex(x: CGFloat, padL: CGFloat, plotW: CGFloat) -> Int {
        var bestIdx = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (idx, freq) in EQProcessor.frequencies.enumerated() {
            let bx = padL + CGFloat(freqToNorm(freq)) * plotW
            let dist = abs(x - bx)
            if dist < bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func freqToNorm(_ freq: Double) -> Double {
        let clamped = max(20.0, min(20000.0, freq))
        return log10(clamped / 20.0) / 3.0
    }
}

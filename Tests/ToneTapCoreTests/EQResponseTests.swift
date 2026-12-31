import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

private func referencePeakingCoefficients(
    sampleRate: Double,
    freq: Double,
    gainDB: Double,
    q: Double
) -> [Double] {
    let a = pow(10.0, gainDB / 40.0)
    let omega = 2.0 * Double.pi * min(freq, sampleRate * 0.45) / sampleRate
    let sn = sin(omega)
    let cs = cos(omega)
    let alpha = sn / (2.0 * q)
    let b0 = 1.0 + alpha * a
    let b1 = -2.0 * cs
    let b2 = 1.0 - alpha * a
    let a0 = 1.0 + alpha / a
    let a1 = -2.0 * cs
    let a2 = 1.0 - alpha / a
    return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
}

private func referenceHighPassCoefficients(
    sampleRate: Double,
    freq: Double,
    q: Double
) -> [Double] {
    let omega = 2.0 * Double.pi * min(freq, sampleRate * 0.45) / sampleRate
    let sn = sin(omega)
    let cs = cos(omega)
    let alpha = sn / (2.0 * q)
    let b0 = (1.0 + cs) / 2.0
    let b1 = -(1.0 + cs)
    let b2 = (1.0 + cs) / 2.0
    let a0 = 1.0 + alpha
    let a1 = -2.0 * cs
    let a2 = 1.0 - alpha
    return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
}

private func referenceMagnitudeDB(coeffs: [Double], freq: Double, sampleRate: Double) -> Double {
    let omega = 2.0 * Double.pi * max(0.0, min(freq, sampleRate * 0.499)) / sampleRate
    let z1r = cos(omega), z1i = -sin(omega)
    let z2r = cos(2 * omega), z2i = -sin(2 * omega)
    let nr = coeffs[0] + coeffs[1] * z1r + coeffs[2] * z2r
    let ni = coeffs[1] * z1i + coeffs[2] * z2i
    let dr = 1.0 + coeffs[3] * z1r + coeffs[4] * z2r
    let di = coeffs[3] * z1i + coeffs[4] * z2i
    let num = (nr * nr + ni * ni).squareRoot()
    let den = (dr * dr + di * di).squareRoot()
    guard num > 1e-12, den > 1e-12 else { return -200.0 }
    return 20.0 * log10(num / den)
}

private func referenceResponseDB(
    freq: Double,
    bandsDB: [Float],
    preampDB: Float,
    highPassHz: Float,
    enabled: Bool,
    sampleRate: Double,
    magicBoost: Bool = false
) -> Double {
    let boost = magicBoost ? Double(EQProcessor.magicBoostDB) : 0
    guard enabled else { return boost }
    let rate = max(8_000, sampleRate)
    var total = Double(max(-12.0, min(12.0, preampDB))) + boost
    for (index, center) in EQProcessor.frequencies.enumerated() {
        let raw = index < bandsDB.count ? bandsDB[index] : 0
        let gain = Double(max(-12.0, min(12.0, raw)))
        guard abs(gain) > 0.0001 else { continue }
        let coeffs = referencePeakingCoefficients(sampleRate: rate, freq: center, gainDB: gain, q: 1.414)
        total += referenceMagnitudeDB(coeffs: coeffs, freq: freq, sampleRate: rate)
    }
    if highPassHz > 20.5 {
        let coeffs = referenceHighPassCoefficients(sampleRate: rate, freq: Double(highPassHz), q: 0.7071)
        total += referenceMagnitudeDB(coeffs: coeffs, freq: freq, sampleRate: rate)
    }
    return total
}

private func processGain(
    configuration: (bandsDB: [Float], preampDB: Float, highPassHz: Float),
    frequency: Double,
    sampleRate: Double = 48_000,
    enabled: Bool = true,
    magicBoost: Bool = false
) -> Double {
    let processor = EQProcessor(sampleRate: sampleRate)
    processor.configure(
        bandsDB: configuration.bandsDB,
        preampDB: configuration.preampDB,
        highPassHz: configuration.highPassHz,
        enabled: enabled,
        magicBoost: magicBoost
    )
    let frames = 9_600
    let measureFrames = 2_400
    let amplitude: Float = 0.05
    var input = [Float](repeating: 0, count: frames * 2)
    for frame in 0..<frames {
        let sample = Float(sin(2.0 * Double.pi * frequency * Double(frame) / sampleRate)) * amplitude
        input[frame * 2] = sample
        input[frame * 2 + 1] = sample
    }
    let byteCount = input.count * MemoryLayout<Float>.size
    let inData = UnsafeMutablePointer<Float>.allocate(capacity: input.count)
    let outData = UnsafeMutablePointer<Float>.allocate(capacity: input.count)
    inData.initialize(from: input, count: input.count)
    outData.initialize(repeating: 0, count: input.count)
    let inputList = AudioBufferList.allocate(maximumBuffers: 1)
    let outputList = AudioBufferList.allocate(maximumBuffers: 1)
    defer {
        inData.deallocate()
        outData.deallocate()
        free(inputList.unsafeMutablePointer)
        free(outputList.unsafeMutablePointer)
    }
    inputList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(byteCount), mData: UnsafeMutableRawPointer(inData))
    outputList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(byteCount), mData: UnsafeMutableRawPointer(outData))

    processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)

    let startFrame = frames - measureFrames
    var outputSquares = 0.0
    for frame in startFrame..<frames {
        let value = Double(outData[frame * 2])
        outputSquares += value * value
    }
    let outputRMS = (outputSquares / Double(measureFrames)).squareRoot()
    let inputRMS = Double(amplitude) / 2.0.squareRoot()
    return 20.0 * log10(outputRMS / inputRMS)
}

@Suite("EQ response visualization")
struct EQResponseTests {
    private let representativeBands: [Float] = [4.0, 0.0, -3.0, 0.0, 0.0, 6.0, 0.0, 0.0, 2.0, -1.5]

    @Test("Graph response matches independent biquad reference calculation")
    func matchesIndependentReference() {
        let frequencies: [Double] = [20, 32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000, 20_000]
        for frequency in frequencies {
            let actual = EQResponse.responseDB(
                freq: frequency,
                bandsDB: representativeBands,
                preampDB: -2.0,
                highPassHz: 120,
                enabled: true,
                sampleRate: 48_000
            )
            let expected = referenceResponseDB(
                freq: frequency,
                bandsDB: representativeBands,
                preampDB: -2.0,
                highPassHz: 120,
                enabled: true,
                sampleRate: 48_000
            )
            #expect(abs(actual - expected) < 0.001, "Mismatch at \(frequency) Hz: \(actual) vs \(expected)")
        }

        // A single 1 kHz band must peak exactly at its configured gain plus preamp,
        // and must not follow the old Gaussian approximation far from 1 kHz.
        var singleBand = [Float](repeating: 0, count: 10)
        singleBand[5] = 6.0
        let center = EQResponse.responseDB(
            freq: 1_000,
            bandsDB: singleBand,
            preampDB: -1.0,
            highPassHz: 20,
            enabled: true,
            sampleRate: 48_000
        )
        #expect(abs(center - 5.0) < 0.01)
        let far = EQResponse.responseDB(
            freq: 125,
            bandsDB: singleBand,
            preampDB: -1.0,
            highPassHz: 20,
            enabled: true,
            sampleRate: 48_000
        )
        let farReference = referenceResponseDB(
            freq: 125,
            bandsDB: singleBand,
            preampDB: -1.0,
            highPassHz: 20,
            enabled: true,
            sampleRate: 48_000
        )
        #expect(abs(far - farReference) < 0.001)
        #expect(far < 0.0, "Off-center response should be near preamp, not boosted by a Gaussian")
    }

    @Test("Graph response matches measured EQProcessor DSP response")
    func matchesMeasuredDSP() {
        let configuration: (bandsDB: [Float], preampDB: Float, highPassHz: Float) = (
            bandsDB: representativeBands,
            preampDB: -2.0,
            highPassHz: 120.0
        )
        // Frequencies divide the 2400-frame measurement window evenly for clean RMS.
        for frequency in [40.0, 120.0, 1_000.0, 4_000.0, 8_000.0] {
            let graphDB = EQResponse.responseDB(
                freq: frequency,
                bandsDB: configuration.bandsDB,
                preampDB: configuration.preampDB,
                highPassHz: configuration.highPassHz,
                enabled: true,
                sampleRate: 48_000
            )
            let measuredDB = processGain(configuration: configuration, frequency: frequency)
            #expect(abs(graphDB - measuredDB) < 0.15, "Graph \(graphDB) dB vs measured \(measuredDB) dB at \(frequency) Hz")
        }
    }

    @Test("Bypassed EQ is flat and excludes preamp, bands, and high-pass")
    func bypassedResponseIsFlat() {
        #expect(EQResponse.responseDB(
            freq: 32,
            bandsDB: representativeBands,
            preampDB: 6,
            highPassHz: 180,
            enabled: false
        ) == 0)
        let curve = EQResponse.responseCurveDB(
            bandsDB: representativeBands,
            preampDB: 6,
            highPassHz: 180,
            enabled: false,
            steps: 72
        )
        #expect(curve.count == 73)
        #expect(curve.allSatisfy { $0 == 0 })
    }

    @Test("Magic Boost parity for bypassed and enabled graph/measured response")
    func magicBoostParity() {
        let boost = Double(EQProcessor.magicBoostDB)
        let config: (bandsDB: [Float], preampDB: Float, highPassHz: Float) = (
            bandsDB: representativeBands,
            preampDB: -2.0,
            highPassHz: 120.0
        )

        // Bypassed EQ still shows Magic Boost; preamp/bands/HPF stay excluded.
        let bypassed = EQResponse.responseDB(
            freq: 1_000,
            bandsDB: config.bandsDB,
            preampDB: 6,
            highPassHz: 180,
            enabled: false,
            magicBoost: true
        )
        #expect(abs(bypassed - boost) < 1e-9)
        let bypassedCurve = EQResponse.responseCurveDB(
            bandsDB: config.bandsDB,
            preampDB: 6,
            highPassHz: 180,
            enabled: false,
            steps: 72,
            magicBoost: true
        )
        #expect(bypassedCurve.count == 73)
        #expect(bypassedCurve.allSatisfy { abs($0 - boost) < 1e-9 })

        // Enabled EQ adds boost on top of preamp/bands/HPF and matches DSP.
        for frequency in [40.0, 120.0, 1_000.0, 4_000.0, 8_000.0] {
            let withoutBoost = EQResponse.responseDB(
                freq: frequency,
                bandsDB: config.bandsDB,
                preampDB: config.preampDB,
                highPassHz: config.highPassHz,
                enabled: true,
                magicBoost: false
            )
            let withBoost = EQResponse.responseDB(
                freq: frequency,
                bandsDB: config.bandsDB,
                preampDB: config.preampDB,
                highPassHz: config.highPassHz,
                enabled: true,
                magicBoost: true
            )
            #expect(abs(withBoost - (withoutBoost + boost)) < 1e-9)
            let measured = processGain(
                configuration: config,
                frequency: frequency,
                enabled: true,
                magicBoost: true
            )
            #expect(abs(withBoost - measured) < 0.15)
        }

        let curveNoBoost = EQResponse.responseCurveDB(
            bandsDB: config.bandsDB,
            preampDB: config.preampDB,
            highPassHz: config.highPassHz,
            enabled: true,
            steps: 72,
            magicBoost: false
        )
        let curveWithBoost = EQResponse.responseCurveDB(
            bandsDB: config.bandsDB,
            preampDB: config.preampDB,
            highPassHz: config.highPassHz,
            enabled: true,
            steps: 72,
            magicBoost: true
        )
        for index in curveNoBoost.indices {
            #expect(abs(curveWithBoost[index] - (curveNoBoost[index] + boost)) < 1e-9)
        }

        let measuredBypassBoost = processGain(
            configuration: config,
            frequency: 1_000,
            enabled: false,
            magicBoost: true
        )
        #expect(abs(measuredBypassBoost - boost) < 0.05)
    }

    @Test("High-pass stage, extreme settings, frequency edges, and sample rates")
    func edgeCasesAndSampleRates() {
        let flatBands = [Float](repeating: 0, count: 10)
        let hpfAtLow = EQResponse.responseDB(freq: 20, bandsDB: flatBands, preampDB: 0, highPassHz: 120, enabled: true)
        let hpfAtHigh = EQResponse.responseDB(freq: 10_000, bandsDB: flatBands, preampDB: 0, highPassHz: 120, enabled: true)
        #expect(hpfAtLow < -12)
        #expect(abs(hpfAtHigh) < 0.1)

        let extremes = [Float](repeating: 12, count: 10)
        let extremeCurve = EQResponse.responseCurveDB(
            bandsDB: extremes,
            preampDB: 12,
            highPassHz: 500,
            enabled: true,
            sampleRate: 8_000,
            steps: 24
        )
        #expect(extremeCurve.count == 25)
        #expect(extremeCurve.allSatisfy { $0.isFinite })
        #expect(EQResponse.responseDB(freq: 0, bandsDB: extremes, preampDB: 12, highPassHz: 500, enabled: true).isFinite)
        #expect(EQResponse.responseDB(freq: 100_000, bandsDB: extremes, preampDB: -12, highPassHz: 20, enabled: true, sampleRate: 96_000).isFinite)

        // Same band gain at 1 kHz is sample-rate independent, while the high-pass
        // response at 40 Hz must match the reference at each rate.
        var oneBand = [Float](repeating: 0, count: 10)
        oneBand[5] = 6.0
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            let center = EQResponse.responseDB(freq: 1_000, bandsDB: oneBand, preampDB: 0, highPassHz: 20, enabled: true, sampleRate: rate)
            #expect(abs(center - 6.0) < 0.05)
            for frequency in [20.0, 40.0, 120.0, 8_000.0] {
                let actual = EQResponse.responseDB(freq: frequency, bandsDB: representativeBands, preampDB: -2, highPassHz: 120, enabled: true, sampleRate: rate)
                let expected = referenceResponseDB(freq: frequency, bandsDB: representativeBands, preampDB: -2, highPassHz: 120, enabled: true, sampleRate: rate)
                #expect(abs(actual - expected) < 0.001, "Rate \(rate), freq \(frequency)")
            }
        }

        // Curve endpoints correspond to 20 Hz and 20 kHz.
        let curve = EQResponse.responseCurveDB(
            bandsDB: oneBand,
            preampDB: 0,
            highPassHz: 120,
            enabled: true,
            sampleRate: 48_000,
            steps: 72
        )
        #expect(abs(curve.first! - EQResponse.responseDB(freq: 20, bandsDB: oneBand, preampDB: 0, highPassHz: 120, enabled: true)) < 0.001)
        #expect(abs(curve.last! - EQResponse.responseDB(freq: 20_000, bandsDB: oneBand, preampDB: 0, highPassHz: 120, enabled: true)) < 0.001)
    }
}

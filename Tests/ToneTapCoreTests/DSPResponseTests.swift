import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

/// Measures the steady-state dB gain of `EQProcessor` for a sine wave after
/// discarding the initial filter transient. Stereo interleaved buffers.
private func measuredGainDB(
    bandsDB: [Float],
    preampDB: Float = 0,
    highPassHz: Float = 20,
    enabled: Bool = true,
    magicBoost: Bool = false,
    frequency: Double,
    sampleRate: Double = 48_000,
    amplitude: Float = 0.04,
    frames: Int = 48_000,
    measureFrames: Int = 24_000
) -> Double {
    let sampleCount = frames * 2
    var input = [Float](repeating: 0, count: sampleCount)
    for frame in 0..<frames {
        let sample = Float(sin(2.0 * Double.pi * frequency * Double(frame) / sampleRate)) * amplitude
        input[frame * 2] = sample
        input[frame * 2 + 1] = sample
    }
    let byteCount = sampleCount * MemoryLayout<Float>.size
    let inData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
    let outData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
    inData.initialize(from: input, count: sampleCount)
    outData.initialize(repeating: 0, count: sampleCount)
    let inputList = AudioBufferList.allocate(maximumBuffers: 1)
    let outputList = AudioBufferList.allocate(maximumBuffers: 1)
    defer {
        inData.deallocate()
        outData.deallocate()
        free(inputList.unsafeMutablePointer)
        free(outputList.unsafeMutablePointer)
    }
    inputList[0] = AudioBuffer(
        mNumberChannels: 2,
        mDataByteSize: UInt32(byteCount),
        mData: UnsafeMutableRawPointer(inData)
    )
    outputList[0] = AudioBuffer(
        mNumberChannels: 2,
        mDataByteSize: UInt32(byteCount),
        mData: UnsafeMutableRawPointer(outData)
    )

    let processor = EQProcessor(sampleRate: sampleRate)
    processor.configure(
        bandsDB: bandsDB,
        preampDB: preampDB,
        highPassHz: highPassHz,
        enabled: enabled,
        magicBoost: magicBoost
    )
    processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)

    let startFrame = frames - measureFrames
    var outputSquares = 0.0
    for frame in startFrame..<frames {
        let left = Double(outData[frame * 2])
        let right = Double(outData[frame * 2 + 1])
        #expect(left.isFinite && right.isFinite)
        outputSquares += (left * left + right * right) * 0.5
    }
    let outputRMS = (outputSquares / Double(measureFrames)).squareRoot()
    let inputRMS = Double(amplitude) / 2.0.squareRoot()
    return 20.0 * log10(max(outputRMS, 1e-12) / inputRMS)
}

private func flatBands() -> [Float] {
    Array(repeating: 0, count: 10)
}

private func bands(_ index: Int, _ gain: Float) -> [Float] {
    var result = flatBands()
    result[index] = gain
    return result
}

@Suite("DSP signal response & HPF matrix")
struct DSPResponseTests {
    @Test("Low-band boost, mid-band cut, and high-band boost match approximate gain")
    func bandBoostAndCutDirections() {
        let lowBoost = measuredGainDB(
            bandsDB: bands(0, 6),
            frequency: 32,
            amplitude: 0.02
        )
        #expect(abs(lowBoost - 6.0) < 0.35, "32 Hz band boost measured \(lowBoost) dB")
        #expect(lowBoost > 5.0)

        let midCut = measuredGainDB(
            bandsDB: bands(5, -9),
            frequency: 1_000,
            amplitude: 0.04
        )
        #expect(abs(midCut - (-9.0)) < 0.25, "1 kHz band cut measured \(midCut) dB")
        #expect(midCut < -8.0)

        let highBoost = measuredGainDB(
            bandsDB: bands(8, 6),
            frequency: 8_000,
            amplitude: 0.02
        )
        #expect(abs(highBoost - 6.0) < 0.4, "8 kHz band boost measured \(highBoost) dB")
        #expect(highBoost > 5.0)
    }

    @Test("Band isolation: an off-center band barely affects distant frequencies")
    func bandIsolation() {
        let singleBand = bands(5, 9) // 1 kHz +9 dB
        let low = measuredGainDB(bandsDB: singleBand, frequency: 32)
        let high = measuredGainDB(bandsDB: singleBand, frequency: 16_000)
        #expect(abs(low) < 0.25, "32 Hz should be essentially unaffected by 1 kHz boost: \(low)")
        #expect(abs(high) < 0.25, "16 kHz should be essentially unaffected by 1 kHz boost: \(high)")

        // Center gain should still be close to +9 dB.
        let center = measuredGainDB(bandsDB: singleBand, frequency: 1_000)
        #expect(abs(center - 9.0) < 0.25)
    }

    @Test("Standalone high-pass strongly attenuates below cutoff and preserves passband")
    func standaloneHighPass() {
        let config = flatBands()
        let below = measuredGainDB(
            bandsDB: config,
            highPassHz: 120,
            frequency: 30,
            amplitude: 0.04
        )
        let passband = measuredGainDB(
            bandsDB: config,
            highPassHz: 120,
            frequency: 10_000,
            amplitude: 0.04
        )
        #expect(below < -18.0, "HPF at 120 Hz should strongly attenuate 30 Hz: \(below) dB")
        #expect(abs(passband) < 0.25, "HPF passband at 10 kHz should be near unity: \(passband) dB")

        let graphBelow = EQResponse.responseDB(
            freq: 30,
            bandsDB: config,
            preampDB: 0,
            highPassHz: 120,
            enabled: true
        )
        #expect(abs(below - graphBelow) < 0.3, "Measured HPF \(below) vs graph \(graphBelow)")
    }

    @Test("Flat EQ enabled is approximately flat")
    func flatEnabledResponse() {
        for frequency in [32.0, 1_000.0, 8_000.0] {
            let gain = measuredGainDB(bandsDB: flatBands(), frequency: frequency)
            #expect(abs(gain) < 0.15, "Flat response at \(frequency) Hz measured \(gain) dB")
        }
    }

    @Test("Bypass plus Magic Boost matrix matches measured DSP and graph")
    func bypassAndMagicBoostMatrix() {
        let boost = Double(EQProcessor.magicBoostDB)
        let config = representativeBands()

        let bypassNoBoost = measuredGainDB(
            bandsDB: config, preampDB: 6, highPassHz: 180,
            enabled: false, magicBoost: false, frequency: 1_000
        )
        let bypassBoost = measuredGainDB(
            bandsDB: config, preampDB: 6, highPassHz: 180,
            enabled: false, magicBoost: true, frequency: 1_000
        )
        let enabledNoBoost = measuredGainDB(
            bandsDB: config, preampDB: 6, highPassHz: 180,
            enabled: true, magicBoost: false, frequency: 1_000
        )
        let enabledBoost = measuredGainDB(
            bandsDB: config, preampDB: 6, highPassHz: 180,
            enabled: true, magicBoost: true, frequency: 1_000
        )

        #expect(abs(bypassNoBoost) < 0.1)
        #expect(abs(bypassBoost - boost) < 0.1)
        #expect(abs((enabledBoost - enabledNoBoost) - boost) < 0.1)

        let cases: [(measured: Double, enabled: Bool)] = [
            (enabledBoost, true),
            (bypassBoost, false)
        ]
        for item in cases {
            let graph = EQResponse.responseDB(
                freq: 1_000,
                bandsDB: config,
                preampDB: 6,
                highPassHz: 180,
                enabled: item.enabled,
                magicBoost: true
            )
            #expect(abs(graph - item.measured) < 0.35, "Graph \(graph) vs measured \(item.measured)")
        }
    }

    @Test("Silence produces exact finite zero output with no stale peak")
    func silenceInput() {
        let frames = 512
        let sampleCount = frames * 2
        let inData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        let outData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        inData.initialize(repeating: 0, count: sampleCount)
        outData.initialize(repeating: 0.5, count: sampleCount)
        let inputList = AudioBufferList.allocate(maximumBuffers: 1)
        let outputList = AudioBufferList.allocate(maximumBuffers: 1)
        defer {
            inData.deallocate()
            outData.deallocate()
            free(inputList.unsafeMutablePointer)
            free(outputList.unsafeMutablePointer)
        }
        let byteCount = UInt32(sampleCount * MemoryLayout<Float>.size)
        inputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: byteCount,
            mData: UnsafeMutableRawPointer(inData)
        )
        outputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: byteCount,
            mData: UnsafeMutableRawPointer(outData)
        )
        let processor = EQProcessor(sampleRate: 48_000)
        processor.configure(
            bandsDB: [Float](repeating: 12, count: 10),
            preampDB: 12,
            highPassHz: 240,
            enabled: true,
            magicBoost: true
        )
        processor.setGain(4.0)
        processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
        for index in 0..<sampleCount {
            #expect(outData[index] == 0)
            #expect(outData[index].isFinite)
        }
        #expect(processor.consumePeakLevel() == 0)
    }

    @Test("Extreme allowed settings stay finite and bounded across sample rates")
    func extremeSettingsStability() {
        let frames = 512
        let sampleCount = frames * 2
        let inputSamples: [Float] = (0..<sampleCount).map { index in
            Float(sin(Double(index) * 0.11)) * 0.4
        }
        let inData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        let outData = UnsafeMutablePointer<Float>.allocate(capacity: sampleCount)
        inData.initialize(from: inputSamples, count: sampleCount)
        let inputList = AudioBufferList.allocate(maximumBuffers: 1)
        let outputList = AudioBufferList.allocate(maximumBuffers: 1)
        defer {
            inData.deallocate()
            outData.deallocate()
            free(inputList.unsafeMutablePointer)
            free(outputList.unsafeMutablePointer)
        }
        let byteCount = UInt32(sampleCount * MemoryLayout<Float>.size)
        inputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: byteCount,
            mData: UnsafeMutableRawPointer(inData)
        )
        outputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: byteCount,
            mData: UnsafeMutableRawPointer(outData)
        )

        let extremeBands = [Float](repeating: 12, count: 10)
        for sampleRate in [8_000.0, 44_100.0, 48_000.0, 96_000.0] {
            outData.initialize(repeating: 0, count: sampleCount)
            let processor = EQProcessor(sampleRate: sampleRate)
            #expect(processor.configure(
                bandsDB: extremeBands,
                preampDB: 12,
                highPassHz: 240,
                enabled: true,
                magicBoost: true
            ) == .applied)
            processor.setGain(4.0)
            processor.setBalance(-1.0)
            for _ in 0..<4 {
                processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
                for index in 0..<sampleCount {
                    #expect(outData[index].isFinite)
                    #expect(abs(outData[index]) <= EQProcessor.limiterCeiling + 0.001)
                }
            }
            // Ensure the filter/gain chain still produced signal rather than NaN zeros.
            let peak = UnsafeBufferPointer(start: outData, count: sampleCount).map { abs($0) }.max() ?? 0
            #expect(peak > 0.1)
        }
    }

    private func representativeBands() -> [Float] {
        [4.0, 0.0, -3.0, 0.0, 0.0, 6.0, 0.0, 0.0, 2.0, -1.5]
    }
}

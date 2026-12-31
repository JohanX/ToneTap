import Accelerate
import CoreAudio
import Foundation
import Testing
@testable import ToneTapCore

private func withStereoBuffers(
    input: [Float],
    _ body: (UnsafeMutableAudioBufferListPointer, UnsafeMutableAudioBufferListPointer, UnsafeMutablePointer<Float>) -> Void
) {
    precondition(input.count % 2 == 0, "stereo interleaved samples expected")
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

    body(inputList, outputList, outData)
}

private func processNonInterleaved(
    processor: EQProcessor,
    channels: [[Float]]
) -> [[Float]] {
    let frameCount = channels.map(\.count).min() ?? 0
    guard frameCount > 0, !channels.isEmpty else { return [] }
    let inputArrays = channels.map { Array($0.prefix(frameCount)) }
    let inputMem = inputArrays.map { array -> UnsafeMutablePointer<Float> in
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: frameCount)
        ptr.initialize(from: array, count: frameCount)
        return ptr
    }
    let outputMem = channels.map { _ -> UnsafeMutablePointer<Float> in
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: frameCount)
        ptr.initialize(repeating: 0, count: frameCount)
        return ptr
    }
    let inputList = AudioBufferList.allocate(maximumBuffers: channels.count)
    let outputList = AudioBufferList.allocate(maximumBuffers: channels.count)
    defer {
        inputMem.forEach { $0.deallocate() }
        outputMem.forEach { $0.deallocate() }
        free(inputList.unsafeMutablePointer)
        free(outputList.unsafeMutablePointer)
    }
    inputList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(channels.count)
    outputList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(channels.count)
    let byteCount = UInt32(frameCount * MemoryLayout<Float>.size)
    for ch in 0..<channels.count {
        inputList[ch] = AudioBuffer(
            mNumberChannels: 1,
            mDataByteSize: byteCount,
            mData: UnsafeMutableRawPointer(inputMem[ch])
        )
        outputList[ch] = AudioBuffer(
            mNumberChannels: 1,
            mDataByteSize: byteCount,
            mData: UnsafeMutableRawPointer(outputMem[ch])
        )
    }

    processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
    return outputMem.map { ptr in
        Array(UnsafeBufferPointer(start: ptr, count: frameCount))
    }
}

/// Injectable biquad setup factory controller for deterministic allocation
/// failure tests. Not shared across threads; configure() is synchronous.
private final class SetupFactoryController {
    var creationCount = 0
    var failOnCreation: Int?

    func makeSetup(_ coefficients: [Double]) -> vDSP_biquad_Setup? {
        creationCount += 1
        if creationCount == failOnCreation { return nil }
        return EQProcessor.makeBiquadSetup(coefficients)
    }
}

/// Allocates an AudioBufferList from per-buffer channel counts and sample data,
/// invokes `processor.process`, and returns each output buffer's samples.
private func processBuffers(
    processor: EQProcessor,
    inputs: [(channels: Int, samples: [Float])],
    outputs: [(channels: Int, samples: [Float])],
    inputBufferOffset: Int = 0
) -> [[Float]] {
    let inputList = AudioBufferList.allocate(maximumBuffers: max(inputs.count, 1))
    let outputList = AudioBufferList.allocate(maximumBuffers: max(outputs.count, 1))
    inputList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(inputs.count)
    outputList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(outputs.count)

    let inPointers = inputs.map { input -> UnsafeMutablePointer<Float> in
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: max(input.samples.count, 1))
        if !input.samples.isEmpty {
            ptr.initialize(from: input.samples, count: input.samples.count)
        }
        return ptr
    }
    let outPointers = outputs.map { output -> UnsafeMutablePointer<Float> in
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: max(output.samples.count, 1))
        if !output.samples.isEmpty {
            ptr.initialize(from: output.samples, count: output.samples.count)
        }
        return ptr
    }
    defer {
        inPointers.forEach { $0.deallocate() }
        outPointers.forEach { $0.deallocate() }
        free(inputList.unsafeMutablePointer)
        free(outputList.unsafeMutablePointer)
    }

    for index in inputs.indices {
        inputList[index] = AudioBuffer(
            mNumberChannels: UInt32(inputs[index].channels),
            mDataByteSize: UInt32(inputs[index].samples.count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(inPointers[index])
        )
    }
    for index in outputs.indices {
        outputList[index] = AudioBuffer(
            mNumberChannels: UInt32(outputs[index].channels),
            mDataByteSize: UInt32(outputs[index].samples.count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(outPointers[index])
        )
    }

    processor.process(
        input: inputList.unsafePointer,
        output: outputList.unsafeMutablePointer,
        inputBufferOffset: inputBufferOffset
    )
    return outPointers.enumerated().map { index, ptr in
        Array(UnsafeBufferPointer(start: ptr, count: outputs[index].samples.count))
    }
}

@Suite("EQProcessor")
struct EQProcessorTests {
    @Test("Flat unity processing preserves audio and reports peak level")
    func unityPassThrough() {
        let processor = EQProcessor(sampleRate: 48_000)
        let input: [Float] = [0.5, -0.25, 0.125, 0.4, -0.5, 0.2]

        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in input.indices {
                #expect(abs(outData[i] - input[i]) < 0.0001)
            }
        }

        #expect(abs(processor.consumePeakLevel() - 0.5) < 0.01)
    }

    @Test("Tap processing skips leading subdevice input buffers on bidirectional aggregates")
    func tapInputBufferOffsetSkipsSubdeviceInputs() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(0.5)

        let frames = 8
        let subdeviceInput = [Float](repeating: 0.8, count: frames * 2)
        let tapInput = (0..<(frames * 2)).map { Float($0 % 2 == 0 ? 0.2 : -0.4) }
        let inSub = UnsafeMutablePointer<Float>.allocate(capacity: subdeviceInput.count)
        let inTap = UnsafeMutablePointer<Float>.allocate(capacity: tapInput.count)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: tapInput.count)
        inSub.initialize(from: subdeviceInput, count: subdeviceInput.count)
        inTap.initialize(from: tapInput, count: tapInput.count)
        out.initialize(repeating: 0, count: tapInput.count)

        let inputList = AudioBufferList.allocate(maximumBuffers: 2)
        let outputList = AudioBufferList.allocate(maximumBuffers: 1)
        defer {
            inSub.deallocate()
            inTap.deallocate()
            out.deallocate()
            free(inputList.unsafeMutablePointer)
            free(outputList.unsafeMutablePointer)
        }

        inputList.unsafeMutablePointer.pointee.mNumberBuffers = 2
        inputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: UInt32(subdeviceInput.count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(inSub)
        )
        inputList[1] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: UInt32(tapInput.count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(inTap)
        )
        outputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: UInt32(tapInput.count * MemoryLayout<Float>.size),
            mData: UnsafeMutableRawPointer(out)
        )

        processor.process(
            input: inputList.unsafePointer,
            output: outputList.unsafeMutablePointer,
            inputBufferOffset: 1
        )

        for i in tapInput.indices {
            #expect(abs(out[i] - tapInput[i] * 0.5) < 0.0001)
        }

        // Planar tap input after a leading subdevice buffer: offset skips the
        // first buffer, then the two mono tap buffers map to L/R without a swap.
        let planarOffset = processBuffers(
            processor: processor,
            inputs: [
                (channels: 1, samples: [0.8, 0.8]),
                (channels: 1, samples: [0.2, 0.1]),
                (channels: 1, samples: [-0.4, -0.2])
            ],
            outputs: [
                (channels: 1, samples: [0.7, 0.7]),
                (channels: 1, samples: [0.7, 0.7])
            ],
            inputBufferOffset: 1
        )
        #expect(abs(planarOffset[0][0] - 0.1) < 0.0001)
        #expect(abs(planarOffset[0][1] - 0.05) < 0.0001)
        #expect(abs(planarOffset[1][0] - (-0.2)) < 0.0001)
        #expect(abs(planarOffset[1][1] - (-0.1)) < 0.0001)
    }

    @Test("Gain scales output and clamps to the 0...4 range")
    func gainScalingAndClamping() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(0.5)
        let input: [Float] = Array(repeating: 0.4, count: 16)

        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in 0..<8 {
                #expect(abs(outData[i] - 0.2) < 0.0001)
            }
        }

        processor.setGain(10.0) // clamped to 4.0
        let quiet: [Float] = Array(repeating: 0.1, count: 16)
        withStereoBuffers(input: quiet) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in 0..<8 {
                #expect(abs(outData[i] - 0.4) < 0.0001)
            }
        }

        processor.setGain(-2.0) // clamped to 0.0
        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in 0..<8 {
                #expect(outData[i] == 0)
            }
        }
    }

    @Test("Stereo balance attenuates the opposite channel")
    func stereoBalance() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setBalance(1.0) // full right: silence left, keep right
        let input: [Float] = [0.4, 0.4, 0.4, 0.4]

        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for frame in 0..<2 {
                #expect(abs(outData[frame * 2] - 0.0) < 0.0001)
                #expect(abs(outData[frame * 2 + 1] - 0.4) < 0.0001)
            }
        }

        processor.setBalance(-1.0) // full left: keep left, silence right
        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for frame in 0..<2 {
                #expect(abs(outData[frame * 2] - 0.4) < 0.0001)
                #expect(abs(outData[frame * 2 + 1] - 0.0) < 0.0001)
            }
        }
    }

    @Test("Overdrive soft limiter keeps output bounded")
    func softLimiter() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(4.0)
        let input: [Float] = [1.0, 1.0, -1.0, -1.0, 0.9, 0.9, 0.0, 0.0]

        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for value in UnsafeBufferPointer(start: outData, count: input.count) {
                #expect(abs(value) <= 1.0)
            }
            #expect(outData[0] > 0.9 && outData[0] < 1.0)
            #expect(outData[2] < -0.9 && outData[2] > -1.0)
            #expect(abs(outData[7]) < 0.0001)
        }
    }

    @Test("Soft limiter curve is continuous, monotonic, symmetric, and bounded")
    func softLimiterCurveProperties() {
        let threshold = EQProcessor.limiterThreshold
        let ceiling = EQProcessor.limiterCeiling
        let epsilon: Float = 1e-4

        // Tolerance 3e-4 covers the unit slope around the threshold plus Float rounding.
        let below = EQProcessor.limitSample(threshold - epsilon)
        let at = EQProcessor.limitSample(threshold)
        let above = EQProcessor.limitSample(threshold + epsilon)
        #expect(abs(at - threshold) < 1e-5)
        #expect(abs(above - below) < 3e-4)
        #expect(below <= at && at <= above)

        let negBelow = EQProcessor.limitSample(-(threshold - epsilon))
        let negAt = EQProcessor.limitSample(-threshold)
        let negAbove = EQProcessor.limitSample(-(threshold + epsilon))
        #expect(abs(negAt + threshold) < 1e-5)
        #expect(abs(negAbove - negBelow) < 3e-4)
        #expect(negAbove <= negAt && negAt <= negBelow)
        #expect(abs(EQProcessor.limitSample(0.4) - 0.4) < 1e-6)

        var previous: Float = -.greatestFiniteMagnitude
        var x: Float = -8.0
        while x <= 8.0 {
            let y = EQProcessor.limitSample(x)
            let mirror = EQProcessor.limitSample(-x)
            #expect(y >= previous - 1e-6)
            #expect(abs(y + mirror) < 1e-6)
            #expect(abs(y) <= ceiling + 1e-5)
            previous = y
            x += 0.01
        }
        #expect(abs(EQProcessor.limitSample(-1_000) + ceiling) < 1e-4)
        #expect(abs(EQProcessor.limitSample(1_000) - ceiling) < 1e-4)
    }

    @Test("Vectorized limiter matches scalar curve across chunk boundaries")
    func vectorizedLimiterChunkParity() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(4.0)
        // 1400 interleaved samples spans multiple 256-sample limiter chunks and
        // includes values below, near, and above the soft-knee threshold.
        let frames = 700
        let input: [Float] = (0..<(frames * 2)).map { index in
            let value = sin(Float(index) * 0.031) * 0.35
            return index % 17 == 0 ? value * 3.0 : value
        }
        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for index in input.indices {
                let expected = EQProcessor.limitSample(input[index] * 4.0)
                #expect(abs(outData[index] - expected) < 1e-4)
            }
        }
    }

    @Test("Soft limiter matches across interleaved and non-interleaved buffers")
    func limiterBufferLayoutParity() {
        let frames = 8
        let left: [Float] = [0.10, 0.22, 0.2301, 0.235, 0.25, 0.5, 1.0, 4.0]
        let right: [Float] = [-0.10, -0.22, -0.2301, -0.235, -0.25, -0.5, -1.0, -4.0]
        var interleaved = [Float]()
        interleaved.reserveCapacity(frames * 2)
        for i in 0..<frames {
            interleaved.append(left[i])
            interleaved.append(right[i])
        }

        for length in [1, 2, 4, frames] {
            let processor = EQProcessor(sampleRate: 48_000)
            processor.setGain(4.0)
            let frameInput = Array(interleaved.prefix(length * 2))
            var interleavedOutput = [Float](repeating: 0, count: frameInput.count)
            withStereoBuffers(input: frameInput) { inputList, outputList, outData in
                processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
                interleavedOutput = Array(UnsafeBufferPointer(start: outData, count: frameInput.count))
            }

            let nonInterleaved = processNonInterleaved(
                processor: processor,
                channels: [Array(left.prefix(length)), Array(right.prefix(length))]
            )
            for i in 0..<length {
                #expect(abs(nonInterleaved[0][i] - interleavedOutput[i * 2]) < 1e-4)
                #expect(abs(nonInterleaved[1][i] - interleavedOutput[i * 2 + 1]) < 1e-4)
            }
            if length >= 3 {
                // 0.2301 and 0.235 straddle the limiter threshold at 4x gain.
                let preThreshold = interleavedOutput[4]
                let postThreshold = interleavedOutput[6]
                #expect(abs(postThreshold - preThreshold) < 0.25)
                #expect(postThreshold > preThreshold)
            }
        }
    }

    @Test("Concurrent parameter updates and processing are race-free and bounded")
    func concurrentParameterStress() async {
        let processor = EQProcessor(sampleRate: 48_000)
        let input: [Float] = (0..<256).map { i in
            sin(Float(i) * 0.07) * 0.35
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<250 {
                    withStereoBuffers(input: input) { inputList, outputList, outData in
                        processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
                        for i in 0..<input.count {
                            #expect(outData[i].isFinite)
                            #expect(abs(outData[i]) <= EQProcessor.limiterCeiling + 1e-4)
                        }
                    }
                }
            }
            group.addTask {
                for i in 0..<400 {
                    processor.setGain(Float(i % 40) / 10.0)
                    processor.setBalance(Float((i % 21) - 10) / 10.0)
                    let bands = (0..<10).map { band in
                        Float(((i + band * 3) % 25) - 12)
                    }
                    processor.configure(
                        bandsDB: bands,
                        preampDB: Float((i % 13) - 6),
                        highPassHz: i % 2 == 0 ? 20 : 180,
                        enabled: i % 3 != 0
                    )
                }
            }
            group.addTask {
                var rng = SystemRandomNumberGenerator()
                for _ in 0..<500 {
                    processor.setGain(Float.random(in: 0...4, using: &rng))
                    _ = processor.consumePeakLevel()
                }
            }
        }
    }

    private func steadySineGain(
        processor: EQProcessor,
        frequency: Double,
        amplitude: Float = 0.05,
        sampleRate: Double = 48_000,
        channel: Int = 0
    ) -> Double {
        let frames = 9_600
        var input = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let sample = sin(2.0 * Double.pi * frequency * Double(frame) / sampleRate) * Double(amplitude)
            input[frame * 2] = Float(sample)
            input[frame * 2 + 1] = Float(sample)
        }
        var output = [Float](repeating: 0, count: input.count)
        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            output = Array(UnsafeBufferPointer(start: outData, count: input.count))
        }
        let measureStart = frames - 2_400
        var sumSquares = 0.0
        for frame in measureStart..<frames {
            let value = Double(output[frame * 2 + channel])
            sumSquares += value * value
        }
        let outputRMS = (sumSquares / 2_400.0).squareRoot()
        return outputRMS / (Double(amplitude) / sqrt(2.0))
    }

    @Test("EQ bypass and Magic Boost are independent stages")
    func eqBypassAndMagicBoostMatrix() {
        let bands: [Float] = [12, 12, 12, 12, 12, 12, 12, 12, 12, 12]
        let boostGain = pow(10.0, Double(EQProcessor.magicBoostDB) / 20.0)

        // EQ off, Magic Boost off: no EQ, preamp, or boost processing.
        let bypassProcessor = EQProcessor(sampleRate: 48_000)
        bypassProcessor.configure(bandsDB: bands, preampDB: 6, highPassHz: 120, enabled: false, magicBoost: false)
        let input: [Float] = [0.2, 0.2, -0.3, -0.3, 0.5, 0.5, 0.0, 0.0]
        withStereoBuffers(input: input) { inputList, outputList, outData in
            bypassProcessor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in input.indices {
                #expect(abs(outData[i] - input[i]) < 1e-5)
            }
        }

        // EQ off, Magic Boost on: boost applies, but user EQ bands, preamp, and HPF stay bypassed.
        let boostOnlyProcessor = EQProcessor(sampleRate: 48_000)
        boostOnlyProcessor.configure(bandsDB: bands, preampDB: 6, highPassHz: 120, enabled: false, magicBoost: true)
        withStereoBuffers(input: input) { inputList, outputList, outData in
            boostOnlyProcessor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in input.indices {
                let expected = input[i] * Float(boostGain)
                #expect(abs(outData[i] - expected) < 1e-4)
            }
        }

        // EQ on, Magic Boost off: user preamp and band boost apply (~+3 dB at 1 kHz).
        var singleBand = [Float](repeating: 0, count: 10)
        singleBand[5] = 6.0 // 1 kHz
        let eqOnly = EQProcessor(sampleRate: 48_000)
        eqOnly.configure(bandsDB: singleBand, preampDB: -3, highPassHz: 20, enabled: true, magicBoost: false)
        let eqGain = steadySineGain(processor: eqOnly, frequency: 1_000)
        let expectedEQGain = pow(10.0, 3.0 / 20.0)
        #expect(abs(eqGain - expectedEQGain) / expectedEQGain < 0.02)

        // EQ on, Magic Boost on: both apply; boost adds a further +2.5 dB.
        let both = EQProcessor(sampleRate: 48_000)
        both.configure(bandsDB: singleBand, preampDB: -3, highPassHz: 20, enabled: true, magicBoost: true)
        let bothGain = steadySineGain(processor: both, frequency: 1_000)
        let expectedBothGain = expectedEQGain * boostGain
        #expect(abs(bothGain - expectedBothGain) / expectedBothGain < 0.02)
    }

    @Test("Configuration only rebuilds DSP setups for changed filter parameters")
    func incrementalConfigurationRebuilds() {
        let processor = EQProcessor(sampleRate: 48_000)
        #expect(processor.debugSetupAllocationCount == 0)

        processor.setGain(0.5)
        processor.setBalance(0.25)
        processor.configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 6, highPassHz: 20, enabled: true, magicBoost: true)
        #expect(processor.debugSetupAllocationCount == 0)

        var bands = [Float](repeating: 0, count: 10)
        bands[5] = 6.0
        processor.configure(bandsDB: bands, preampDB: 6, highPassHz: 20, enabled: true, magicBoost: true)
        #expect(processor.debugSetupAllocationCount == 2) // one band, L + R

        let afterOneBand = processor.debugSetupAllocationCount
        // Preamp, bypass, and Magic Boost changes do not touch biquad setups.
        processor.configure(bandsDB: bands, preampDB: -3, highPassHz: 20, enabled: false, magicBoost: true)
        #expect(processor.debugSetupAllocationCount == afterOneBand)

        bands[0] = 3.0
        processor.configure(bandsDB: bands, preampDB: -3, highPassHz: 20, enabled: true, magicBoost: false)
        #expect(processor.debugSetupAllocationCount == afterOneBand + 2)

        // Returning a band to 0 dB drops its setup without allocating new ones.
        bands[0] = 0
        processor.configure(bandsDB: bands, preampDB: -3, highPassHz: 20, enabled: true, magicBoost: false)
        #expect(processor.debugSetupAllocationCount == afterOneBand + 2)

        processor.configure(bandsDB: bands, preampDB: -3, highPassHz: 120, enabled: true, magicBoost: false)
        let afterHPF = processor.debugSetupAllocationCount
        #expect(afterHPF == afterOneBand + 4) // + high-pass L/R
        processor.configure(bandsDB: bands, preampDB: -3, highPassHz: 120, enabled: true, magicBoost: false)
        #expect(processor.debugSetupAllocationCount == afterHPF)
        processor.configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 0, highPassHz: 20, enabled: true, magicBoost: false)
        #expect(processor.debugSetupAllocationCount == afterHPF)
    }

    @Test("Filter setup failure retains last valid state, cleans partial setups, and recovers")
    func setupFailureRetainsValidStateAndRecovers() {
        let factory = SetupFactoryController()
        let processor = EQProcessor(sampleRate: 48_000, setupFactory: factory.makeSetup)

        var initialBands = [Float](repeating: 0, count: 10)
        initialBands[5] = 6.0 // 1 kHz
        #expect(processor.configure(
            bandsDB: initialBands,
            preampDB: 0,
            highPassHz: 20,
            enabled: true,
            magicBoost: false
        ) == .applied)
        #expect(factory.creationCount == 2)
        #expect(processor.debugSetupAllocationCount == 2)
        #expect(processor.debugSetupDestructionCount == 0)
        let initialLeft = steadySineGain(processor: processor, frequency: 1_000, channel: 0)
        let initialRight = steadySineGain(processor: processor, frequency: 1_000, channel: 1)
        #expect(abs(initialLeft - initialRight) < 0.001)

        // Fail the right-channel setup for a changed 1 kHz band. The left setup
        // was created and must be destroyed; the old filter/gain state stays live.
        var changedBands = [Float](repeating: 0, count: 10)
        changedBands[5] = -6.0
        factory.failOnCreation = factory.creationCount + 2
        #expect(processor.configure(
            bandsDB: changedBands,
            preampDB: -6,
            highPassHz: 20,
            enabled: true,
            magicBoost: true
        ) == .setupCreationFailed)
        #expect(factory.creationCount == 4)
        #expect(processor.debugSetupAllocationCount == 3) // partial new left setup
        #expect(processor.debugSetupDestructionCount == 1) // partial setup destroyed once
        let retainedLeft = steadySineGain(processor: processor, frequency: 1_000, channel: 0)
        let retainedRight = steadySineGain(processor: processor, frequency: 1_000, channel: 1)
        #expect(abs(retainedLeft - initialLeft) < 0.001)
        #expect(abs(retainedRight - initialRight) < 0.001)
        #expect(abs(retainedLeft - retainedRight) < 0.001)

        // Fail the right-channel high-pass setup; the left setup is cleaned up and
        // the previously valid 1 kHz-band filter remains active.
        factory.failOnCreation = factory.creationCount + 2
        #expect(processor.configure(
            bandsDB: initialBands,
            preampDB: 0,
            highPassHz: 120,
            enabled: true,
            magicBoost: false
        ) == .setupCreationFailed)
        #expect(factory.creationCount == 6)
        #expect(processor.debugSetupAllocationCount == 4)
        #expect(processor.debugSetupDestructionCount == 2)
        let afterHPFFailure = steadySineGain(processor: processor, frequency: 1_000)
        #expect(abs(afterHPFFailure - initialLeft) < 0.001)

        // Recovery: a later valid configuration applies and releases old setups once.
        factory.failOnCreation = nil
        var recoveredBands = [Float](repeating: 0, count: 10)
        recoveredBands[0] = 3.0
        recoveredBands[5] = -6.0
        #expect(processor.configure(
            bandsDB: recoveredBands,
            preampDB: -3,
            highPassHz: 120,
            enabled: true,
            magicBoost: true
        ) == .applied)
        #expect(processor.debugSetupAllocationCount == 10) // old band5 L/R + band0 L/R + new band5 L/R + HPF L/R
        #expect(processor.debugSetupDestructionCount == 4) // 2 partial cleanups + 2 old band5 setups
        let recoveredGain = steadySineGain(processor: processor, frequency: 1_000)
        #expect(abs(recoveredGain - initialLeft) > 0.01)

        // Reapplying the same configuration is a no-op with no allocation/destruction.
        #expect(processor.configure(
            bandsDB: recoveredBands,
            preampDB: -3,
            highPassHz: 120,
            enabled: true,
            magicBoost: true
        ) == .applied)
        #expect(processor.debugSetupAllocationCount == 10)
        #expect(processor.debugSetupDestructionCount == 4)
    }

    @Test("Bypassed EQ still applies gain and balance")
    func bypassStillAppliesGain() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.configure(bandsDB: [6, 6, 6, 6, 6, 6, 6, 6, 6, 6], preampDB: 0, highPassHz: 120, enabled: false)
        processor.setGain(0.5)
        let input: [Float] = Array(repeating: 0.5, count: 8)

        withStereoBuffers(input: input) { inputList, outputList, outData in
            processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
            for i in 0..<8 {
                #expect(abs(outData[i] - 0.25) < 0.0001)
            }
        }
    }

    @Test("Unsupported buffer layouts fail safely to silence")
    func unsupportedLayoutsFallbackToSilence() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(0.5)

        // Interleaved input → planar output is not converted.
        let mixedOutput = processBuffers(
            processor: processor,
            inputs: [(channels: 2, samples: [0.4, -0.4, 0.2, -0.2])],
            outputs: [
                (channels: 1, samples: [0.7, 0.7]),
                (channels: 1, samples: [0.7, 0.7])
            ]
        )
        #expect(mixedOutput == [[0, 0], [0, 0]])

        // Planar input → interleaved output is not converted.
        let mixedReverse = processBuffers(
            processor: processor,
            inputs: [
                (channels: 1, samples: [0.4, 0.2]),
                (channels: 1, samples: [-0.4, -0.2])
            ],
            outputs: [(channels: 2, samples: [0.7, 0.7, 0.7, 0.7])]
        )
        #expect(mixedReverse == [[0, 0, 0, 0]])

        // Stereo input cannot be mapped into one interleaved channel.
        let stereoToMono = processBuffers(
            processor: processor,
            inputs: [(channels: 2, samples: [0.4, -0.4, 0.2, -0.2])],
            outputs: [(channels: 1, samples: [0.7, 0.7])]
        )
        #expect(stereoToMono == [[0, 0]])

        // Stereo planar input cannot be mapped into one planar buffer.
        let stereoPlanarToMono = processBuffers(
            processor: processor,
            inputs: [
                (channels: 1, samples: [0.4, 0.2]),
                (channels: 1, samples: [-0.4, -0.2])
            ],
            outputs: [(channels: 1, samples: [0.7, 0.7])]
        )
        #expect(stereoPlanarToMono == [[0, 0]])

        // More than two input channels is unsupported.
        let quadInput = processBuffers(
            processor: processor,
            inputs: [(channels: 4, samples: [Float](repeating: 0.4, count: 8))],
            outputs: [(channels: 4, samples: [Float](repeating: 0.7, count: 8))]
        )
        #expect(quadInput == [[Float](repeating: 0, count: 8)])
    }

    @Test("Multichannel output maps stereo to the first two channels and silences extras")
    func multichannelOutputMapping() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(0.5)
        let input: [Float] = [0.4, -0.4, 0.2, -0.2]
        let prefilled = [Float](repeating: 0.7, count: 12)

        let interleaved = processBuffers(
            processor: processor,
            inputs: [(channels: 2, samples: input)],
            outputs: [(channels: 4, samples: prefilled)]
        )
        let out = interleaved[0]
        #expect(abs(out[0] - 0.2) < 0.0001)
        #expect(abs(out[1] - (-0.2)) < 0.0001)
        #expect(out[2] == 0)
        #expect(out[3] == 0)
        #expect(abs(out[4] - 0.1) < 0.0001)
        #expect(abs(out[5] - (-0.1)) < 0.0001)
        #expect(out[6] == 0)
        #expect(out[7] == 0)

        let planar = processBuffers(
            processor: processor,
            inputs: [
                (channels: 1, samples: [0.4, 0.2]),
                (channels: 1, samples: [-0.4, -0.2])
            ],
            outputs: [
                (channels: 1, samples: [0.7, 0.7]),
                (channels: 1, samples: [0.7, 0.7]),
                (channels: 1, samples: [0.7, 0.7]),
                (channels: 1, samples: [0.7, 0.7])
            ]
        )
        #expect(abs(planar[0][0] - 0.2) < 0.0001)
        #expect(abs(planar[0][1] - 0.1) < 0.0001)
        #expect(abs(planar[1][0] - (-0.2)) < 0.0001)
        #expect(abs(planar[1][1] - (-0.1)) < 0.0001)
        #expect(planar[2] == [0, 0])
        #expect(planar[3] == [0, 0])
    }

    @Test("Mono input duplicates into stereo and applies balance")
    func monoDuplicationAndBalance() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(1.0)

        let interleaved = processBuffers(
            processor: processor,
            inputs: [(channels: 1, samples: [0.4, 0.2])],
            outputs: [(channels: 2, samples: [0.7, 0.7, 0.7, 0.7])]
        )
        // Mono→stereo duplicates before EQ processing, so each frame holds the
        // same sample in both channels.
        #expect(abs(interleaved[0][0] - 0.4) < 0.0001)
        #expect(abs(interleaved[0][1] - 0.4) < 0.0001)
        #expect(abs(interleaved[0][2] - 0.2) < 0.0001)
        #expect(abs(interleaved[0][3] - 0.2) < 0.0001)

        // Balance attenuates one side only.
        processor.setBalance(0.5)
        let balanced = processBuffers(
            processor: processor,
            inputs: [(channels: 1, samples: [0.4])],
            outputs: [(channels: 2, samples: [0.7, 0.7])]
        )
        #expect(abs(balanced[0][0] - 0.2) < 0.0001)
        #expect(abs(balanced[0][1] - 0.4) < 0.0001)

        processor.setBalance(0)
        let planar = processBuffers(
            processor: processor,
            inputs: [(channels: 1, samples: [0.4, 0.2])],
            outputs: [
                (channels: 1, samples: [0.7, 0.7]),
                (channels: 1, samples: [0.7, 0.7])
            ]
        )
        #expect(abs(planar[0][0] - 0.4) < 0.0001)
        #expect(abs(planar[1][0] - 0.4) < 0.0001)
        #expect(abs(planar[0][1] - 0.2) < 0.0001)
        #expect(abs(planar[1][1] - 0.2) < 0.0001)
    }

    @Test("Empty, zero-length, and shorter buffers produce defined silence")
    func emptyAndMismatchedBuffers() {
        let processor = EQProcessor(sampleRate: 48_000)
        processor.setGain(0.5)

        // Zero-frame input: output is cleared to silence.
        let zeroFrames = processBuffers(
            processor: processor,
            inputs: [(channels: 2, samples: [])],
            outputs: [(channels: 2, samples: [0.7, 0.7])]
        )
        #expect(zeroFrames == [[0, 0]])

        // Empty input buffer list: output is cleared to silence.
        let noInput = processBuffers(
            processor: processor,
            inputs: [],
            outputs: [(channels: 2, samples: [0.7, 0.7])]
        )
        #expect(noInput == [[0, 0]])

        // Shorter input than output: only available frames are written and the
        // output tail remains initialized to zero.
        let shorterInput = processBuffers(
            processor: processor,
            inputs: [(channels: 2, samples: [0.4, -0.4])],
            outputs: [(channels: 2, samples: [0.7, 0.7, 0.7, 0.7])]
        )
        #expect(abs(shorterInput[0][0] - 0.2) < 0.0001)
        #expect(abs(shorterInput[0][1] - (-0.2)) < 0.0001)
        #expect(shorterInput[0][2] == 0)
        #expect(shorterInput[0][3] == 0)

        // Null input data must not crash and must leave output silent.
        let outputData = UnsafeMutablePointer<Float>.allocate(capacity: 4)
        outputData.initialize(repeating: 0.7, count: 4)
        let inputList = AudioBufferList.allocate(maximumBuffers: 1)
        let outputList = AudioBufferList.allocate(maximumBuffers: 1)
        defer {
            outputData.deallocate()
            free(inputList.unsafeMutablePointer)
            free(outputList.unsafeMutablePointer)
        }
        inputList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: nil)
        outputList[0] = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: 16,
            mData: UnsafeMutableRawPointer(outputData)
        )
        processor.process(input: inputList.unsafePointer, output: outputList.unsafeMutablePointer)
        #expect(Array(UnsafeBufferPointer(start: outputData, count: 4)) == [0, 0, 0, 0])
    }

    @Test("Tap stream format validation accepts only float32 mono/stereo PCM")
    func tapFormatValidation() {
        func makeFormat(
            formatID: AudioFormatID = kAudioFormatLinearPCM,
            flags: AudioFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            channels: UInt32 = 2,
            bits: UInt32 = 32,
            sampleRate: Double = 48_000
        ) -> AudioStreamBasicDescription {
            AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: formatID,
                mFormatFlags: flags,
                mBytesPerPacket: (bits / 8) * channels,
                mFramesPerPacket: 1,
                mBytesPerFrame: (bits / 8) * channels,
                mChannelsPerFrame: channels,
                mBitsPerChannel: bits,
                mReserved: 0
            )
        }

        #expect(EQProcessor.isSupportedTapFormat(makeFormat()))
        #expect(EQProcessor.isSupportedTapFormat(makeFormat(channels: 1)))
        #expect(!EQProcessor.isSupportedTapFormat(makeFormat(flags: 0, bits: 16)))
        #expect(!EQProcessor.isSupportedTapFormat(makeFormat(channels: 3)))
        #expect(!EQProcessor.isSupportedTapFormat(makeFormat(channels: 0)))
        #expect(!EQProcessor.isSupportedTapFormat(makeFormat(formatID: kAudioFormatMPEG4AAC)))
        #expect(!EQProcessor.isSupportedTapFormat(makeFormat(sampleRate: 0)))
        #expect(!EQProcessor.isSupportedTapFormat(makeFormat(sampleRate: .infinity)))
    }
}

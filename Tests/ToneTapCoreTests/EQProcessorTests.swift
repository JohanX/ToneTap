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
        sampleRate: Double = 48_000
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
            let value = Double(output[frame * 2])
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
}

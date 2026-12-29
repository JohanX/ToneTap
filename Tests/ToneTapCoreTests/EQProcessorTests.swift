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

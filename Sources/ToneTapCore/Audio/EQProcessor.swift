import Accelerate
import CoreAudio
import Foundation
import os

/// Real-time safe 10-band biquad peaking equalizer + high-pass filter using Accelerate/vDSP.
/// Supports interleaved and non-interleaved CoreAudio buffers, preamp, overdrive (400%),
/// L/R balance attenuation, soft-knee limiting, and lock-free peak metering.
public final class EQProcessor: @unchecked Sendable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let sampleRate: Double
    private let qFactor: Double = 1.414
    private let lock: UnsafeMutablePointer<os_unfair_lock_s>

    private var linearGain: Float = 1.0
    private var preampGain: Float = 1.0
    private var balance: Float = 0.0
    private var eqEnabled: Bool = true
    private var hpfEnabled: Bool = false
    private var latestPeak: Float = 0.0

    private var setupsL: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
    private var setupsR: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
    private var hpfSetupL: vDSP_biquad_Setup?
    private var hpfSetupR: vDSP_biquad_Setup?

    private var delayL: [[Float]] = Array(repeating: [Float](repeating: 0, count: 4), count: 10)
    private var delayR: [[Float]] = Array(repeating: [Float](repeating: 0, count: 4), count: 10)
    private var hpfDelayL: [Float] = [Float](repeating: 0, count: 4)
    private var hpfDelayR: [Float] = [Float](repeating: 0, count: 4)

    public init(sampleRate: Double) {
        self.sampleRate = max(8_000, sampleRate)
        self.lock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        self.lock.initialize(to: os_unfair_lock_s())
        configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 0, highPassHz: 20, enabled: true)
    }

    deinit {
        for s in setupsL { if let s { vDSP_biquad_DestroySetup(s) } }
        for s in setupsR { if let s { vDSP_biquad_DestroySetup(s) } }
        if let hpfSetupL { vDSP_biquad_DestroySetup(hpfSetupL) }
        if let hpfSetupR { vDSP_biquad_DestroySetup(hpfSetupR) }
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    public func consumePeakLevel() -> Float {
        if os_unfair_lock_trylock(lock) {
            let value = latestPeak
            latestPeak *= 0.72
            os_unfair_lock_unlock(lock)
            return value
        }
        return latestPeak
    }

    public func setGain(_ gain: Float) {
        os_unfair_lock_lock(lock)
        linearGain = max(0.0, min(4.0, gain))
        os_unfair_lock_unlock(lock)
    }

    public func setBalance(_ newBalance: Float) {
        os_unfair_lock_lock(lock)
        balance = max(-1.0, min(1.0, newBalance))
        os_unfair_lock_unlock(lock)
    }

    public func configure(bandsDB: [Float], preampDB: Float, highPassHz: Float = 20, enabled: Bool) {
        let clampedPreamp = max(-12.0, min(12.0, preampDB))
        let newPreampGain = Float(pow(10.0, Double(clampedPreamp) / 20.0))

        var newSetupsL: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
        var newSetupsR: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
        for idx in 0..<Self.frequencies.count {
            let db = idx < bandsDB.count ? Double(max(-12.0, min(12.0, bandsDB[idx]))) : 0.0
            let coeffs = Self.peakingCoefficients(
                sampleRate: sampleRate,
                freq: Self.frequencies[idx],
                gainDB: db,
                q: qFactor
            )
            newSetupsL[idx] = vDSP_biquad_CreateSetup(coeffs, 1)
            newSetupsR[idx] = vDSP_biquad_CreateSetup(coeffs, 1)
        }

        let useHPF = highPassHz > 20.5
        let newHPFL: vDSP_biquad_Setup?
        let newHPFR: vDSP_biquad_Setup?
        if useHPF {
            let hpfCoeffs = Self.highPassCoefficients(sampleRate: sampleRate, freq: Double(highPassHz), q: 0.7071)
            newHPFL = vDSP_biquad_CreateSetup(hpfCoeffs, 1)
            newHPFR = vDSP_biquad_CreateSetup(hpfCoeffs, 1)
        } else {
            newHPFL = nil
            newHPFR = nil
        }

        os_unfair_lock_lock(lock)
        let oldL = setupsL
        let oldR = setupsR
        let oldHPFL = hpfSetupL
        let oldHPFR = hpfSetupR
        setupsL = newSetupsL
        setupsR = newSetupsR
        hpfSetupL = newHPFL
        hpfSetupR = newHPFR
        preampGain = newPreampGain
        eqEnabled = enabled
        hpfEnabled = useHPF
        os_unfair_lock_unlock(lock)

        for s in oldL { if let s { vDSP_biquad_DestroySetup(s) } }
        for s in oldR { if let s { vDSP_biquad_DestroySetup(s) } }
        if let oldHPFL { vDSP_biquad_DestroySetup(oldHPFL) }
        if let oldHPFR { vDSP_biquad_DestroySetup(oldHPFR) }
    }

    public func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)

        for outBuf in outBuffers {
            if let data = outBuf.mData, outBuf.mDataByteSize > 0 {
                memset(data, 0, Int(outBuf.mDataByteSize))
            }
        }

        guard !inBuffers.isEmpty, !outBuffers.isEmpty else { return }

        let locked = os_unfair_lock_trylock(lock)
        defer {
            if locked { os_unfair_lock_unlock(lock) }
        }

        let gain = linearGain * preampGain
        let leftGain = gain * (balance > 0 ? max(0.0, 1.0 - balance) : 1.0)
        let rightGain = gain * (balance < 0 ? max(0.0, 1.0 + balance) : 1.0)
        var blockPeak: Float = 0.0

        let inCount = inBuffers.count
        let outCount = outBuffers.count

        if inCount == 1 && outCount == 1 {
            let inBuf = inBuffers[0]
            let outBuf = outBuffers[0]
            guard let inRaw = inBuf.mData, let outRaw = outBuf.mData else { return }
            let channels = max(1, Int(inBuf.mNumberChannels))
            let bytes = min(Int(inBuf.mDataByteSize), Int(outBuf.mDataByteSize))
            let sampleCount = bytes / MemoryLayout<Float>.size
            let frameCount = sampleCount / channels
            guard frameCount > 0 else { return }

            let inPtr = inRaw.assumingMemoryBound(to: Float.self)
            let outPtr = outRaw.assumingMemoryBound(to: Float.self)
            memcpy(outPtr, inPtr, frameCount * channels * MemoryLayout<Float>.size)

            let stride = vDSP_Stride(channels)
            if locked && eqEnabled {
                if hpfEnabled, let hpfL = hpfSetupL {
                    vDSP_biquad(hpfL, &hpfDelayL, outPtr, stride, outPtr, stride, vDSP_Length(frameCount))
                }
                for band in 0..<setupsL.count {
                    if let setup = setupsL[band] {
                        vDSP_biquad(setup, &delayL[band], outPtr, stride, outPtr, stride, vDSP_Length(frameCount))
                    }
                }
                if channels >= 2 {
                    if hpfEnabled, let hpfR = hpfSetupR {
                        vDSP_biquad(hpfR, &hpfDelayR, outPtr.advanced(by: 1), stride, outPtr.advanced(by: 1), stride, vDSP_Length(frameCount))
                    }
                    for band in 0..<setupsR.count {
                        if let setup = setupsR[band] {
                            vDSP_biquad(setup, &delayR[band], outPtr.advanced(by: 1), stride, outPtr.advanced(by: 1), stride, vDSP_Length(frameCount))
                        }
                    }
                }
            }

            var lg = leftGain
            vDSP_vsmul(outPtr, stride, &lg, outPtr, stride, vDSP_Length(frameCount))
            if channels >= 2 {
                var rg = rightGain
                vDSP_vsmul(outPtr.advanced(by: 1), stride, &rg, outPtr.advanced(by: 1), stride, vDSP_Length(frameCount))
            }

            for i in 0..<(frameCount * channels) {
                var s = outPtr[i]
                if s > 0.92 || s < -0.92 {
                    s = tanhf(s)
                    outPtr[i] = s
                }
                let a = abs(s)
                if a > blockPeak { blockPeak = a }
            }
            if locked && blockPeak > latestPeak {
                latestPeak = min(1.0, blockPeak)
            }
            return
        }

        let bufferCount = min(inCount, outCount)
        for ch in 0..<bufferCount {
            let inBuf = inBuffers[ch]
            let outBuf = outBuffers[ch]
            guard let inRaw = inBuf.mData, let outRaw = outBuf.mData else { continue }
            let bytes = min(Int(inBuf.mDataByteSize), Int(outBuf.mDataByteSize))
            let frameCount = bytes / MemoryLayout<Float>.size
            guard frameCount > 0 else { continue }

            let inPtr = inRaw.assumingMemoryBound(to: Float.self)
            let outPtr = outRaw.assumingMemoryBound(to: Float.self)
            memcpy(outPtr, inPtr, frameCount * MemoryLayout<Float>.size)

            if locked && eqEnabled {
                if ch == 0 {
                    if hpfEnabled, let hpfL = hpfSetupL {
                        vDSP_biquad(hpfL, &hpfDelayL, outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                    }
                    for band in 0..<setupsL.count {
                        if let setup = setupsL[band] {
                            vDSP_biquad(setup, &delayL[band], outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                        }
                    }
                } else if ch == 1 {
                    if hpfEnabled, let hpfR = hpfSetupR {
                        vDSP_biquad(hpfR, &hpfDelayR, outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                    }
                    for band in 0..<setupsR.count {
                        if let setup = setupsR[band] {
                            vDSP_biquad(setup, &delayR[band], outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                        }
                    }
                }
            }

            var chGain: Float = (ch == 0) ? leftGain : ((ch == 1) ? rightGain : gain)
            vDSP_vsmul(outPtr, 1, &chGain, outPtr, 1, vDSP_Length(frameCount))

            for i in 0..<frameCount {
                var s = outPtr[i]
                if s > 0.92 || s < -0.92 {
                    s = tanhf(s)
                    outPtr[i] = s
                }
                let a = abs(s)
                if a > blockPeak { blockPeak = a }
            }
        }
        if locked && blockPeak > latestPeak {
            latestPeak = min(1.0, blockPeak)
        }
    }

    private static func peakingCoefficients(sampleRate: Double, freq: Double, gainDB: Double, q: Double) -> [Double] {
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

    private static func highPassCoefficients(sampleRate: Double, freq: Double, q: Double) -> [Double] {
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
}

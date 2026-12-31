import Accelerate
import CoreAudio
import Foundation
import os
import Synchronization

/// Real-time safe 10-band biquad peaking equalizer + high-pass filter using Accelerate/vDSP.
/// Supports interleaved and non-interleaved CoreAudio buffers, preamp, overdrive (400%),
/// L/R balance attenuation, soft-knee limiting, and lock-free peak metering.
///
/// Synchronization contract:
/// - Scalar parameters read by the audio callback (`linearGain`, preamp/boost gain,
///   `balance`, and `latestPeak`) are atomics, so the callback never reads racy state
///   and never blocks waiting for UI/control updates.
/// - Filter setups, enable flags, and delay lines are guarded by `lock`. The audio
///   callback only tries to acquire `lock` (never waits); if it is held by a control
///   update, the callback skips the filter chain and still processes gain/limiting.
/// - `configure()` builds replacement setups before taking `lock`, swaps them under
///   `lock`, and destroys the old setups only after releasing `lock`. Because the
///   callback uses setups only while holding `lock`, old setups cannot be freed while
///   the callback is using them.
public final class EQProcessor: @unchecked Sendable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    /// Soft-limiter transfer parameters. Below `limiterThreshold` the signal is
    /// untouched (linear, unity). Above it, a C1-continuous tanh knee compresses
    /// toward `limiterCeiling`, so the curve is continuous, strictly monotonic,
    /// sign-symmetric, and bounded in magnitude by `limiterCeiling` (< 1.0).
    static let limiterThreshold: Float = 0.92
    static let limiterCeiling: Float = 0.98

    @inline(__always)
    static func limitSample(_ sample: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > limiterThreshold else { return sample }
        let kneeWidth = limiterCeiling - limiterThreshold
        let compressed = limiterThreshold + kneeWidth * tanh((magnitude - limiterThreshold) / kneeWidth)
        return sample < 0 ? -compressed : compressed
    }

    /// Magic Boost is an independent +2.5 dB gain stage; it does not enable the
    /// user EQ filter chain when `enabled` (EQ) is false.
    static let magicBoostDB: Float = 2.5

    static let peakingQ: Double = 1.414
    static let highPassQ: Double = 0.7071
    static let highPassCutoffThreshold: Float = 20.5

    private let sampleRate: Double
    private let lock: UnsafeMutablePointer<os_unfair_lock_s>
    private let configLock: UnsafeMutablePointer<os_unfair_lock_s>

    // Atomics protect all scalar state shared between the audio callback and control/UI threads.
    private let linearGainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    private let preampGainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    private let balanceBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let latestPeakBits = Atomic<UInt32>(Float(0.0).bitPattern)

    // The following DSP state is only accessed while holding `lock`, except for
    // configure()'s swap which also holds `lock`.
    private var eqEnabled: Bool = true
    private var hpfEnabled: Bool = false

    // Control-thread-only state guarded by `configLock` (never touched by the callback).
    private var configuredBandsDB: [Float] = Array(repeating: 0, count: 10)
    private var configuredHighPassHz: Float = 20.0
    private var setupAllocationCount: Int = 0

    /// Test/diagnostic hook: number of vDSP biquad setups created by `configure()`
    /// calls. Used to verify unrelated control changes do not rebuild DSP setups.
    var debugSetupAllocationCount: Int {
        os_unfair_lock_lock(configLock)
        defer { os_unfair_lock_unlock(configLock) }
        return setupAllocationCount
    }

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
        self.configLock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        self.configLock.initialize(to: os_unfair_lock_s())
        configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 0, highPassHz: 20, enabled: true)
    }

    deinit {
        for s in setupsL { if let s { vDSP_biquad_DestroySetup(s) } }
        for s in setupsR { if let s { vDSP_biquad_DestroySetup(s) } }
        if let hpfSetupL { vDSP_biquad_DestroySetup(hpfSetupL) }
        if let hpfSetupR { vDSP_biquad_DestroySetup(hpfSetupR) }
        configLock.deinitialize(count: 1)
        configLock.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    public func consumePeakLevel() -> Float {
        var expected = latestPeakBits.load(ordering: .relaxed)
        while true {
            let value = Float(bitPattern: expected)
            let decayed = (value * 0.72).bitPattern
            let (exchanged, original) = latestPeakBits.compareExchange(
                expected: expected,
                desired: decayed,
                ordering: .relaxed
            )
            if exchanged { return value }
            expected = original
        }
    }

    /// Discards a peak captured while no meter UI was visible so reopening the
    /// panel starts from current audio rather than a stale pre-close spike.
    public func resetPeakLevel() {
        latestPeakBits.store(Float(0.0).bitPattern, ordering: .relaxed)
    }

    public func setGain(_ gain: Float) {
        linearGainBits.store(max(0.0, min(4.0, gain)).bitPattern, ordering: .relaxed)
    }

    public func setBalance(_ newBalance: Float) {
        balanceBits.store(max(-1.0, min(1.0, newBalance)).bitPattern, ordering: .relaxed)
    }

    @inline(__always)
    private func publishPeak(_ blockPeak: Float) {
        guard blockPeak > 0 else { return }
        let clamped = min(1.0, blockPeak)
        var expected = latestPeakBits.load(ordering: .relaxed)
        while true {
            let current = Float(bitPattern: expected)
            if clamped <= current { return }
            let (exchanged, original) = latestPeakBits.compareExchange(
                expected: expected,
                desired: clamped.bitPattern,
                ordering: .relaxed
            )
            if exchanged { return }
            expected = original
        }
    }

    /// Updates processor parameters. Only biquad setups whose coefficients actually
    /// changed (individual EQ bands or the high-pass filter) are recreated; preamp,
    /// Magic Boost, and EQ bypass changes do not allocate or rebuild filter setups.
    ///
    /// `enabled` controls the user EQ filter chain (bands, high-pass, and preamp).
    /// `magicBoost` is an independent gain stage that remains active even when the
    /// user EQ is bypassed.
    public func configure(
        bandsDB: [Float],
        preampDB: Float,
        highPassHz: Float = 20,
        enabled: Bool,
        magicBoost: Bool = false
    ) {
        let clampedPreamp = max(-12.0, min(12.0, preampDB))
        let preampGain = Float(pow(10.0, Double(clampedPreamp) / 20.0))
        let boostGain = magicBoost ? Float(pow(10.0, Double(Self.magicBoostDB) / 20.0)) : 1.0
        let stageGain = (enabled ? preampGain : 1.0) * boostGain
        let clampedBands: [Float] = (0..<Self.frequencies.count).map { idx in
            idx < bandsDB.count ? max(-12.0, min(12.0, bandsDB[idx])) : 0.0
        }

        struct PendingBandUpdate {
            let index: Int
            let newL: vDSP_biquad_Setup?
            let newR: vDSP_biquad_Setup?
        }

        // Serialize control-thread reconfiguration without ever touching the
        // real-time callback's lock during setup construction.
        os_unfair_lock_lock(configLock)

        var pendingBandUpdates: [PendingBandUpdate] = []
        for idx in 0..<Self.frequencies.count where clampedBands[idx] != configuredBandsDB[idx] {
            if clampedBands[idx] == 0 {
                // A 0 dB peaking biquad is the identity transfer function; use nil so
                // the callback skips it entirely without allocating setups.
                pendingBandUpdates.append(PendingBandUpdate(index: idx, newL: nil, newR: nil))
                continue
            }
            let coeffs = Self.peakingCoefficients(
                sampleRate: sampleRate,
                freq: Self.frequencies[idx],
                gainDB: Double(clampedBands[idx]),
                q: Self.peakingQ
            )
            let setupL = vDSP_biquad_CreateSetup(coeffs, 1)
            let setupR = vDSP_biquad_CreateSetup(coeffs, 1)
            if setupL != nil { setupAllocationCount += 1 }
            if setupR != nil { setupAllocationCount += 1 }
            pendingBandUpdates.append(PendingBandUpdate(index: idx, newL: setupL, newR: setupR))
        }

        let useHPF = highPassHz > Self.highPassCutoffThreshold
        let hpfChanged = abs(highPassHz - configuredHighPassHz) > 0.0001
        var newHPFL: vDSP_biquad_Setup?
        var newHPFR: vDSP_biquad_Setup?
        if hpfChanged && useHPF {
            let hpfCoeffs = Self.highPassCoefficients(sampleRate: sampleRate, freq: Double(highPassHz), q: Self.highPassQ)
            newHPFL = vDSP_biquad_CreateSetup(hpfCoeffs, 1)
            newHPFR = vDSP_biquad_CreateSetup(hpfCoeffs, 1)
            if newHPFL != nil { setupAllocationCount += 1 }
            if newHPFR != nil { setupAllocationCount += 1 }
        }

        var oldSetups: [vDSP_biquad_Setup] = []

        os_unfair_lock_lock(lock)
        for update in pendingBandUpdates {
            if let old = setupsL[update.index] { oldSetups.append(old) }
            if let old = setupsR[update.index] { oldSetups.append(old) }
            setupsL[update.index] = update.newL
            setupsR[update.index] = update.newR
        }
        if hpfChanged {
            if let old = hpfSetupL { oldSetups.append(old) }
            if let old = hpfSetupR { oldSetups.append(old) }
            hpfSetupL = newHPFL
            hpfSetupR = newHPFR
        }
        eqEnabled = enabled
        hpfEnabled = useHPF
        preampGainBits.store(stageGain.bitPattern, ordering: .relaxed)
        os_unfair_lock_unlock(lock)

        configuredBandsDB = clampedBands
        configuredHighPassHz = highPassHz
        os_unfair_lock_unlock(configLock)

        // Safe: callback only dereferences setups while holding `lock`, which we held
        // during the swap. Any in-flight callback has finished before the swap.
        for setup in oldSetups {
            vDSP_biquad_DestroySetup(setup)
        }
    }

    /// Processes audio from `input` to `output`. `inputBufferOffset` skips leading
    /// input buffers that are not the source tap (for aggregate devices containing a
    /// bidirectional subdevice, CoreAudio places the subdevice's input buffers before
    /// the appended process-tap buffer).
    public func process(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        inputBufferOffset: Int = 0
    ) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)

        for outBuf in outBuffers {
            if let data = outBuf.mData, outBuf.mDataByteSize > 0 {
                memset(data, 0, Int(outBuf.mDataByteSize))
            }
        }

        guard !outBuffers.isEmpty,
              inputBufferOffset >= 0,
              inputBufferOffset < inBuffers.count else { return }

        let locked = os_unfair_lock_trylock(lock)
        defer {
            if locked { os_unfair_lock_unlock(lock) }
        }

        let linearGain = Float(bitPattern: linearGainBits.load(ordering: .relaxed))
        let preampGain = Float(bitPattern: preampGainBits.load(ordering: .relaxed))
        let balance = Float(bitPattern: balanceBits.load(ordering: .relaxed))
        let gain = linearGain * preampGain
        let leftGain = gain * (balance > 0 ? max(0.0, 1.0 - balance) : 1.0)
        let rightGain = gain * (balance < 0 ? max(0.0, 1.0 + balance) : 1.0)
        var blockPeak: Float = 0.0

        let inCount = inBuffers.count - inputBufferOffset
        let outCount = outBuffers.count

        if inCount == 1 && outCount == 1 {
            let inBuf = inBuffers[inputBufferOffset]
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
                let s = Self.limitSample(outPtr[i])
                outPtr[i] = s
                let a = abs(s)
                if a > blockPeak { blockPeak = a }
            }
            publishPeak(blockPeak)
            return
        }

        let bufferCount = min(inCount, outCount)
        for ch in 0..<bufferCount {
            let inBuf = inBuffers[inputBufferOffset + ch]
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
                let s = Self.limitSample(outPtr[i])
                outPtr[i] = s
                let a = abs(s)
                if a > blockPeak { blockPeak = a }
            }
        }
        publishPeak(blockPeak)
    }

    static func peakingCoefficients(sampleRate: Double, freq: Double, gainDB: Double, q: Double) -> [Double] {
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

    static func highPassCoefficients(sampleRate: Double, freq: Double, q: Double) -> [Double] {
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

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

    public enum ConfigurationResult: Equatable, Sendable {
        case applied
        case setupCreationFailed
    }

    typealias BiquadSetupFactory = ([Double]) -> vDSP_biquad_Setup?

    private let logger = Logger(subsystem: "com.tonetap.macos", category: "EQProcessor")
    private let setupFactory: BiquadSetupFactory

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
    private var setupDestructionCount: Int = 0

    /// Test/diagnostic hook: number of vDSP biquad setups created by `configure()`
    /// calls. Used to verify unrelated control changes do not rebuild DSP setups.
    var debugSetupAllocationCount: Int {
        os_unfair_lock_lock(configLock)
        defer { os_unfair_lock_unlock(configLock) }
        return setupAllocationCount
    }

    /// Test/diagnostic hook: number of vDSP biquad setups destroyed, including
    /// partial setups cleaned up after a failed configuration.
    var debugSetupDestructionCount: Int {
        os_unfair_lock_lock(configLock)
        defer { os_unfair_lock_unlock(configLock) }
        return setupDestructionCount
    }

    private static let biquadDelayLength = 4
    private static let limiterChunkSize = 256

    // Flat, preallocated tables avoid Swift array/bounds/retain traffic in the
    // real-time callback. Contents are swapped under `lock`; the table memory
    // itself never reallocates after init.
    private let setupsL: UnsafeMutablePointer<vDSP_biquad_Setup?>
    private let setupsR: UnsafeMutablePointer<vDSP_biquad_Setup?>
    private var hpfSetupL: vDSP_biquad_Setup?
    private var hpfSetupR: vDSP_biquad_Setup?
    private let delayL: UnsafeMutablePointer<Float>
    private let delayR: UnsafeMutablePointer<Float>
    private let hpfDelayL: UnsafeMutablePointer<Float>
    private let hpfDelayR: UnsafeMutablePointer<Float>
    private let limiterScratchA: UnsafeMutablePointer<Float>
    private let limiterScratchB: UnsafeMutablePointer<Float>

    public convenience init(sampleRate: Double) {
        self.init(sampleRate: sampleRate, setupFactory: Self.makeBiquadSetup)
    }

    init(sampleRate: Double, setupFactory: @escaping BiquadSetupFactory) {
        self.sampleRate = max(8_000, sampleRate)
        self.setupFactory = setupFactory
        self.lock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        self.lock.initialize(to: os_unfair_lock_s())
        self.configLock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        self.configLock.initialize(to: os_unfair_lock_s())

        let bandCount = Self.frequencies.count
        setupsL = .allocate(capacity: bandCount)
        setupsL.initialize(repeating: nil, count: bandCount)
        setupsR = .allocate(capacity: bandCount)
        setupsR.initialize(repeating: nil, count: bandCount)
        delayL = .allocate(capacity: bandCount * Self.biquadDelayLength)
        delayL.initialize(repeating: 0, count: bandCount * Self.biquadDelayLength)
        delayR = .allocate(capacity: bandCount * Self.biquadDelayLength)
        delayR.initialize(repeating: 0, count: bandCount * Self.biquadDelayLength)
        hpfDelayL = .allocate(capacity: Self.biquadDelayLength)
        hpfDelayL.initialize(repeating: 0, count: Self.biquadDelayLength)
        hpfDelayR = .allocate(capacity: Self.biquadDelayLength)
        hpfDelayR.initialize(repeating: 0, count: Self.biquadDelayLength)
        limiterScratchA = .allocate(capacity: Self.limiterChunkSize)
        limiterScratchA.initialize(repeating: 0, count: Self.limiterChunkSize)
        limiterScratchB = .allocate(capacity: Self.limiterChunkSize)
        limiterScratchB.initialize(repeating: 0, count: Self.limiterChunkSize)

        configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 0, highPassHz: 20, enabled: true)
    }

    static func makeBiquadSetup(_ coefficients: [Double]) -> vDSP_biquad_Setup? {
        coefficients.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return nil }
            return vDSP_biquad_CreateSetup(baseAddress, 1)
        }
    }

    deinit {
        let bandCount = Self.frequencies.count
        for index in 0..<bandCount {
            if let setup = setupsL[index] { vDSP_biquad_DestroySetup(setup) }
            if let setup = setupsR[index] { vDSP_biquad_DestroySetup(setup) }
        }
        if let hpfSetupL { vDSP_biquad_DestroySetup(hpfSetupL) }
        if let hpfSetupR { vDSP_biquad_DestroySetup(hpfSetupR) }
        setupsL.deinitialize(count: bandCount)
        setupsL.deallocate()
        setupsR.deinitialize(count: bandCount)
        setupsR.deallocate()
        delayL.deinitialize(count: bandCount * Self.biquadDelayLength)
        delayL.deallocate()
        delayR.deinitialize(count: bandCount * Self.biquadDelayLength)
        delayR.deallocate()
        hpfDelayL.deinitialize(count: Self.biquadDelayLength)
        hpfDelayL.deallocate()
        hpfDelayR.deinitialize(count: Self.biquadDelayLength)
        hpfDelayR.deallocate()
        limiterScratchA.deinitialize(count: Self.limiterChunkSize)
        limiterScratchA.deallocate()
        limiterScratchB.deinitialize(count: Self.limiterChunkSize)
        limiterScratchB.deallocate()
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
    ///
    /// Configuration is all-or-nothing: if any required setup allocation fails,
    /// newly created setups are destroyed and the previously valid filter state,
    /// gain/enable flags, and configured parameters remain untouched. The failure
    /// is logged outside the render callback and returned so callers do not record
    /// the desired DSP state as applied; the next reconciliation pass retries.
    @discardableResult
    public func configure(
        bandsDB: [Float],
        preampDB: Float,
        highPassHz: Float = 20,
        enabled: Bool,
        magicBoost: Bool = false
    ) -> ConfigurationResult {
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
        defer { os_unfair_lock_unlock(configLock) }

        var pendingBandUpdates: [PendingBandUpdate] = []
        var createdSetups: [vDSP_biquad_Setup] = []

        func makeTrackedSetup(_ coefficients: [Double]) -> vDSP_biquad_Setup? {
            guard let setup = setupFactory(coefficients) else { return nil }
            setupAllocationCount += 1
            createdSetups.append(setup)
            return setup
        }

        func failConfiguration() -> ConfigurationResult {
            for setup in createdSetups {
                destroySetup(setup)
            }
            logger.error("EQ configuration failed: unable to allocate biquad setups; retaining previous valid filter state.")
            return .setupCreationFailed
        }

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
            guard let setupL = makeTrackedSetup(coeffs),
                  let setupR = makeTrackedSetup(coeffs) else {
                return failConfiguration()
            }
            pendingBandUpdates.append(PendingBandUpdate(index: idx, newL: setupL, newR: setupR))
        }

        let useHPF = highPassHz > Self.highPassCutoffThreshold
        let hpfChanged = abs(highPassHz - configuredHighPassHz) > 0.0001
        var newHPFL: vDSP_biquad_Setup?
        var newHPFR: vDSP_biquad_Setup?
        if hpfChanged && useHPF {
            let hpfCoeffs = Self.highPassCoefficients(sampleRate: sampleRate, freq: Double(highPassHz), q: Self.highPassQ)
            guard let setupL = makeTrackedSetup(hpfCoeffs),
                  let setupR = makeTrackedSetup(hpfCoeffs) else {
                return failConfiguration()
            }
            newHPFL = setupL
            newHPFR = setupR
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

        // Safe: callback only dereferences setups while holding `lock`, which we held
        // during the swap. Any in-flight callback has finished before the swap.
        for setup in oldSetups {
            destroySetup(setup)
        }
        return .applied
    }

    /// Destroys a setup that is no longer reachable by the render callback.
    /// Callers hold `configLock` (control-thread serialization).
    private func destroySetup(_ setup: vDSP_biquad_Setup) {
        vDSP_biquad_DestroySetup(setup)
        setupDestructionCount += 1
    }

    /// Returns whether a tap's stream format matches the Float32 linear-PCM
    /// contract assumed by `process`. Layout (interleaved vs planar) is validated
    /// from the actual `AudioBufferList` geometry at callback time.
    nonisolated static func isSupportedTapFormat(_ format: AudioStreamBasicDescription) -> Bool {
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32,
              format.mChannelsPerFrame >= 1,
              format.mChannelsPerFrame <= 2 else {
            return false
        }
        return format.mSampleRate.isFinite && format.mSampleRate > 0
    }

    /// Validates discoverable stream formats before the IOProc is installed.
    /// Returns nil if the property cannot be queried (callers rely on defensive
    /// buffer-geometry validation in `process`); otherwise returns an error message.
    static func tapFormatValidationError(for tapID: AudioObjectID) -> String? {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else { return nil }
        guard isSupportedTapFormat(format) else {
            return "Unsupported tap audio format (requires 32-bit float PCM, mono or stereo)."
        }
        return nil
    }

    /// Processes audio from `input` to `output`. `inputBufferOffset` skips leading
    /// input buffers that are not the source tap (for aggregate devices containing a
    /// bidirectional subdevice, CoreAudio places the subdevice's input buffers before
    /// the appended process-tap buffer).
    ///
    /// Supported buffer layouts (Float32 samples):
    /// - Interleaved input ↔ interleaved output. Mono input is routed to output
    ///   channels 1 and (when present) 2; stereo input requires at least two output
    ///   channels. Output channels beyond the first two are intentionally silent.
    /// - Planar input ↔ planar output (one mono buffer per channel). Mono input is
    ///   duplicated to the first two output channels when present; stereo input needs
    ///   at least two output buffers. Extra output channels remain silent.
    /// - A single mono input buffer is layout-agnostic: it can feed either an
    ///   interleaved or planar output layout.
    /// Stereo interleaved and stereo planar layouts are never converted into each
    /// other. Any mixed/unsupported layout, channel mismatch, missing buffer, or
    /// zero-frame block leaves every output buffer zeroed rather than partially
    /// processed. In-place processing (input and output aliasing) is not supported
    /// and safely yields silence because outputs are cleared before copying.
    public func process(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        inputBufferOffset: Int = 0
    ) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)

        guard !outBuffers.isEmpty,
              inputBufferOffset >= 0,
              inputBufferOffset < inBuffers.count else {
            zeroOutputs(outBuffers)
            return
        }

        let outCount = outBuffers.count
        let inCount = inBuffers.count - inputBufferOffset
        guard inCount > 0 else {
            zeroOutputs(outBuffers)
            return
        }

        // Determine input layout/channels without assuming buffer index == channel.
        // A single buffer is interleaved (or mono); multiple buffers must be
        // non-interleaved with exactly one channel each. A single mono buffer is
        // layout-agnostic and may feed either interleaved or planar output.
        let inputIsPlanar: Bool
        let inputChannels: Int
        if inCount == 1 {
            let channels = Int(inBuffers[inputBufferOffset].mNumberChannels)
            guard channels >= 1, channels <= 2 else {
                zeroOutputs(outBuffers)
                return
            }
            inputIsPlanar = false
            inputChannels = channels
        } else {
            guard inCount == 2 else {
                zeroOutputs(outBuffers)
                return
            }
            for index in inputBufferOffset..<inBuffers.count {
                guard inBuffers[index].mNumberChannels == 1 else {
                    zeroOutputs(outBuffers)
                    return
                }
            }
            inputIsPlanar = true
            inputChannels = 2
        }

        let outputIsPlanar: Bool
        let outputChannels: Int
        if outCount == 1 {
            let channels = Int(outBuffers[0].mNumberChannels)
            guard channels >= 1 else {
                zeroOutputs(outBuffers)
                return
            }
            outputIsPlanar = false
            outputChannels = channels
        } else {
            for index in 0..<outCount {
                guard outBuffers[index].mNumberChannels == 1 else {
                    zeroOutputs(outBuffers)
                    return
                }
            }
            outputIsPlanar = true
            outputChannels = outCount
        }

        // Stereo input cannot be mapped into a single output channel.
        if inputChannels == 2 && outputChannels < 2 {
            zeroOutputs(outBuffers)
            return
        }
        // Stereo interleaved and planar layouts are not converted; fall back to
        // silence. Mono input is compatible with either output layout.
        if inputChannels == 2 && inputIsPlanar != outputIsPlanar {
            zeroOutputs(outBuffers)
            return
        }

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

        if !outputIsPlanar {
            let inBuf = inBuffers[inputBufferOffset]
            let outBuf = outBuffers[0]
            guard let inRaw = inBuf.mData,
                  let outRaw = outBuf.mData,
                  inBuf.mDataByteSize > 0,
                  outBuf.mDataByteSize > 0 else {
                zeroOutputs(outBuffers)
                return
            }
            if inRaw == outRaw {
                // In-place processing is unsupported; preserve defined silence.
                zeroOutputs(outBuffers)
                return
            }

            let inFrames = Int(inBuf.mDataByteSize) / (MemoryLayout<Float>.size * inputChannels)
            let outFrames = Int(outBuf.mDataByteSize) / (MemoryLayout<Float>.size * outputChannels)
            let frameCount = min(inFrames, outFrames)
            guard frameCount > 0 else {
                zeroOutputs(outBuffers)
                return
            }

            let outBytesExact = outFrames * outputChannels * MemoryLayout<Float>.size == Int(outBuf.mDataByteSize)
            let fullyWritten = outputChannels <= 2
                && (inputChannels == outputChannels || inputChannels == 1)
                && frameCount == outFrames
                && outBytesExact
            if !fullyWritten {
                zeroOutputs(outBuffers)
            }

            let inPtr = inRaw.assumingMemoryBound(to: Float.self)
            let outPtr = outRaw.assumingMemoryBound(to: Float.self)
            if inputChannels == outputChannels {
                memcpy(outPtr, inPtr, frameCount * outputChannels * MemoryLayout<Float>.size)
            } else if inputChannels == 1 {
                // Mono source duplicated to the first two output channels; any
                // additional channels stay zeroed.
                for frame in 0..<frameCount {
                    let sample = inPtr[frame]
                    let base = frame * outputChannels
                    outPtr[base] = sample
                    if outputChannels >= 2 {
                        outPtr[base + 1] = sample
                    }
                }
            } else {
                // Stereo source mapped onto the first two of >=3 output channels.
                for frame in 0..<frameCount {
                    let inBase = frame * inputChannels
                    let outBase = frame * outputChannels
                    outPtr[outBase] = inPtr[inBase]
                    outPtr[outBase + 1] = inPtr[inBase + 1]
                }
            }

            let stride = vDSP_Stride(outputChannels)
            let hasRightChannel = outputChannels >= 2
            let rightPtr = outPtr.advanced(by: 1)
            if locked && eqEnabled {
                if hpfEnabled, let hpfL = hpfSetupL {
                    vDSP_biquad(hpfL, hpfDelayL, outPtr, stride, outPtr, stride, vDSP_Length(frameCount))
                }
                for band in 0..<Self.frequencies.count {
                    if let setup = setupsL[band] {
                        vDSP_biquad(
                            setup,
                            delayL.advanced(by: band * Self.biquadDelayLength),
                            outPtr,
                            stride,
                            outPtr,
                            stride,
                            vDSP_Length(frameCount)
                        )
                    }
                }
                if hasRightChannel {
                    if hpfEnabled, let hpfR = hpfSetupR {
                        vDSP_biquad(hpfR, hpfDelayR, rightPtr, stride, rightPtr, stride, vDSP_Length(frameCount))
                    }
                    for band in 0..<Self.frequencies.count {
                        if let setup = setupsR[band] {
                            vDSP_biquad(
                                setup,
                                delayR.advanced(by: band * Self.biquadDelayLength),
                                rightPtr,
                                stride,
                                rightPtr,
                                stride,
                                vDSP_Length(frameCount)
                            )
                        }
                    }
                }
            }

            var lg = leftGain
            vDSP_vsmul(outPtr, stride, &lg, outPtr, stride, vDSP_Length(frameCount))
            if hasRightChannel {
                var rg = rightGain
                vDSP_vsmul(rightPtr, stride, &rg, rightPtr, stride, vDSP_Length(frameCount))
            }

            let peak = applyLimiter(to: outPtr, count: frameCount * outputChannels)
            publishPeak(peak)
            return
        }

        // Planar (non-interleaved) path: one mono buffer per channel.
        let channelsToWrite = (inputChannels == 1 && outCount >= 2) ? 2 : inputChannels
        guard channelsToWrite <= outCount else {
            zeroOutputs(outBuffers)
            return
        }

        var frameCount = Int.max
        var in0Data: UnsafeMutableRawPointer?
        var in1Data: UnsafeMutableRawPointer?
        for index in 0..<inCount {
            let buf = inBuffers[inputBufferOffset + index]
            guard let data = buf.mData, buf.mDataByteSize > 0 else {
                zeroOutputs(outBuffers)
                return
            }
            let frames = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            frameCount = min(frameCount, frames)
            if index == 0 { in0Data = data }
            if index == 1 { in1Data = data }
        }
        var out0Data: UnsafeMutableRawPointer?
        var out1Data: UnsafeMutableRawPointer?
        for channel in 0..<channelsToWrite {
            let buf = outBuffers[channel]
            guard let data = buf.mData, buf.mDataByteSize > 0 else {
                zeroOutputs(outBuffers)
                return
            }
            let frames = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            frameCount = min(frameCount, frames)
            if channel == 0 { out0Data = data }
            if channel == 1 { out1Data = data }
        }
        guard frameCount > 0,
              let in0 = in0Data,
              let out0 = out0Data else {
            zeroOutputs(outBuffers)
            return
        }
        let in1Source = inputChannels == 2 ? in1Data : in0
        guard let in1Source,
              channelsToWrite == 1 || out1Data != nil else {
            zeroOutputs(outBuffers)
            return
        }
        if in0 == out0 || in0 == out1Data || in1Source == out0 || in1Source == out1Data {
            zeroOutputs(outBuffers)
            return
        }

        var fullyWritten = outCount == channelsToWrite
        if fullyWritten {
            let exactBytes = frameCount * MemoryLayout<Float>.size
            for channel in 0..<outCount {
                if Int(outBuffers[channel].mDataByteSize) != exactBytes {
                    fullyWritten = false
                    break
                }
            }
        }
        if !fullyWritten {
            zeroOutputs(outBuffers)
        }

        let in0Ptr = in0.assumingMemoryBound(to: Float.self)
        let in1Ptr = in1Source.assumingMemoryBound(to: Float.self)
        let out0Ptr = out0.assumingMemoryBound(to: Float.self)
        memcpy(out0Ptr, in0Ptr, frameCount * MemoryLayout<Float>.size)
        var out1Ptr: UnsafeMutablePointer<Float>?
        if channelsToWrite == 2, let out1 = out1Data {
            let dst = out1.assumingMemoryBound(to: Float.self)
            memcpy(dst, in1Ptr, frameCount * MemoryLayout<Float>.size)
            out1Ptr = dst
        }

        var blockPeak: Float = 0
        for channel in 0..<channelsToWrite {
            let outPtr = channel == 0 ? out0Ptr : out1Ptr!
            if locked && eqEnabled {
                if channel == 0 {
                    if hpfEnabled, let hpfL = hpfSetupL {
                        vDSP_biquad(hpfL, hpfDelayL, outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                    }
                    for band in 0..<Self.frequencies.count {
                        if let setup = setupsL[band] {
                            vDSP_biquad(
                                setup,
                                delayL.advanced(by: band * Self.biquadDelayLength),
                                outPtr,
                                1,
                                outPtr,
                                1,
                                vDSP_Length(frameCount)
                            )
                        }
                    }
                } else {
                    if hpfEnabled, let hpfR = hpfSetupR {
                        vDSP_biquad(hpfR, hpfDelayR, outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                    }
                    for band in 0..<Self.frequencies.count {
                        if let setup = setupsR[band] {
                            vDSP_biquad(
                                setup,
                                delayR.advanced(by: band * Self.biquadDelayLength),
                                outPtr,
                                1,
                                outPtr,
                                1,
                                vDSP_Length(frameCount)
                            )
                        }
                    }
                }
            }

            var chGain: Float = (channel == 0) ? leftGain : rightGain
            vDSP_vsmul(outPtr, 1, &chGain, outPtr, 1, vDSP_Length(frameCount))

            let peak = applyLimiter(to: outPtr, count: frameCount)
            if peak > blockPeak { blockPeak = peak }
        }
        publishPeak(blockPeak)
    }

    @inline(__always)
    private func zeroOutputs(_ outBuffers: UnsafeMutableAudioBufferListPointer) {
        for outBuf in outBuffers {
            if let data = outBuf.mData, outBuf.mDataByteSize > 0 {
                memset(data, 0, Int(outBuf.mDataByteSize))
            }
        }
    }

    /// Peak-measured soft limiter: below the threshold no per-sample work runs,
    /// and over-threshold chunks use vForce/vDSP plus a cheap sign restore.
    @inline(__always)
    private func applyLimiter(to samples: UnsafeMutablePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(count))
        if peak <= Self.limiterThreshold {
            return peak
        }
        var finalPeak: Float = 0
        var offset = 0
        while offset < count {
            let chunkCount = min(Self.limiterChunkSize, count - offset)
            let chunk = samples.advanced(by: offset)
            var chunkPeak: Float = 0
            vDSP_maxmgv(chunk, 1, &chunkPeak, vDSP_Length(chunkCount))
            if chunkPeak > Self.limiterThreshold {
                applyLimiterChunk(chunk, count: chunkCount)
                vDSP_maxmgv(chunk, 1, &chunkPeak, vDSP_Length(chunkCount))
            }
            if chunkPeak > finalPeak { finalPeak = chunkPeak }
            offset += chunkCount
        }
        return finalPeak
    }

    private func applyLimiterChunk(_ samples: UnsafeMutablePointer<Float>, count: Int) {
        let threshold = Self.limiterThreshold
        let kneeWidth = Self.limiterCeiling - threshold
        var count32 = Int32(count)
        var negativeThreshold = -threshold
        var zero: Float = 0
        var inverseKnee = 1.0 / kneeWidth
        var knee = kneeWidth
        var thresholdValue = threshold

        vDSP_vabs(samples, 1, limiterScratchA, 1, vDSP_Length(count))
        vDSP_vsadd(limiterScratchA, 1, &negativeThreshold, limiterScratchA, 1, vDSP_Length(count))
        vDSP_vthr(limiterScratchA, 1, &zero, limiterScratchA, 1, vDSP_Length(count))
        vDSP_vsmul(limiterScratchA, 1, &inverseKnee, limiterScratchA, 1, vDSP_Length(count))
        vvtanhf(limiterScratchB, limiterScratchA, &count32)
        vDSP_vsmul(limiterScratchB, 1, &knee, limiterScratchB, 1, vDSP_Length(count))
        vDSP_vsadd(limiterScratchB, 1, &thresholdValue, limiterScratchB, 1, vDSP_Length(count))
        vDSP_vabs(samples, 1, limiterScratchA, 1, vDSP_Length(count))
        vDSP_vmin(limiterScratchA, 1, limiterScratchB, 1, limiterScratchB, 1, vDSP_Length(count))
        for index in 0..<count {
            let magnitude = limiterScratchB[index]
            let original = samples[index]
            samples[index] = original < 0 ? -magnitude : magnitude
        }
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

import CoreAudio
import Foundation

public enum MasterOutputAction: Equatable, Sendable {
    case noDevice
    case hardwareVolume
    case softwareVolume
}

/// Pure policy deciding whether master volume/mute/balance must run through the
/// global software-volume tap or the device's hardware volume property.
public enum SoftwareVolumePolicy {
    public static let balanceThreshold: Float = 0.01

    public static func requiresSoftwareVolume(
        hasHardwareVolume: Bool,
        forced: Bool,
        balance: Float
    ) -> Bool {
        forced || !hasHardwareVolume || abs(balance) >= balanceThreshold
    }

    public static func action(
        deviceAvailable: Bool,
        hasHardwareVolume: Bool,
        forced: Bool,
        balance: Float
    ) -> MasterOutputAction {
        guard deviceAvailable else { return .noDevice }
        return requiresSoftwareVolume(hasHardwareVolume: hasHardwareVolume, forced: forced, balance: balance)
            ? .softwareVolume
            : .hardwareVolume
    }
}

/// Final gain and balance passed to an app tap's `EQProcessor`. Per-app gain/pan
/// and master software volume/balance are composed into the processor's single
/// gain + one-sided balance representation so an app tap does not also need a
/// duplicate global-tap copy of the same audio.
public struct TapProcessorGain: Equatable, Sendable {
    public let gain: Float
    public let balance: Float

    public init(gain: Float, balance: Float) {
        self.gain = gain
        self.balance = balance
    }
}

public enum TapOutputComposer {
    public static func compose(
        appGain: Float,
        appPan: Float,
        masterGain: Float,
        masterBalance: Float
    ) -> TapProcessorGain {
        let app = max(0, min(4, appGain))
        let pan = max(-1, min(1, appPan))
        let master = max(0, min(1, masterGain))
        let balance = max(-1, min(1, masterBalance))

        let appLeft = app * (pan > 0 ? max(0, 1 - pan) : 1)
        let appRight = app * (pan < 0 ? max(0, 1 + pan) : 1)
        let masterLeft = master * (balance > 0 ? max(0, 1 - balance) : 1)
        let masterRight = master * (balance < 0 ? max(0, 1 + balance) : 1)

        return combine(left: appLeft * masterLeft, right: appRight * masterRight)
    }

    /// Expresses arbitrary independent L/R channel gains using `EQProcessor`'s
    /// `gain * (balance attenuates one side)` model. The larger channel becomes
    /// the linear gain and the smaller channel is attenuated via balance.
    public static func combine(left: Float, right: Float) -> TapProcessorGain {
        let l = max(0, min(4, left))
        let r = max(0, min(4, right))
        let peak = max(l, r)
        guard peak > 0 else { return TapProcessorGain(gain: 0, balance: 0) }
        if l < r {
            return TapProcessorGain(gain: peak, balance: max(0, min(1, 1 - l / r)))
        }
        if r < l {
            return TapProcessorGain(gain: peak, balance: max(-1, min(0, -(1 - r / l))))
        }
        return TapProcessorGain(gain: peak, balance: 0)
    }
}

/// Computes the process objects excluded from the global software-volume tap.
/// ToneTap's own process is always excluded, and apps with active per-app taps
/// are excluded so their audio is not emitted twice (once by the per-app tap and
/// once by the global tap).
public enum GlobalTapExclusionPolicy {
    public static func exclusions(
        ownProcessID: AudioObjectID?,
        tapProcessIDs: [[AudioObjectID]]
    ) -> [AudioObjectID] {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        var all: [AudioObjectID] = []
        if let ownProcessID, ownProcessID != unknown {
            all.append(ownProcessID)
        }
        for ids in tapProcessIDs {
            all.append(contentsOf: ids)
        }
        return ProcessObjectResolution.normalizedTapProcessIDs(all)
    }
}

/// Describes a CoreAudio tap/aggregate setup failure with a human-readable message.
public struct AudioTapFailure: LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Coordinates the selected master-output mode with injectable tap/hardware
/// operations so startup, device changes, idempotency, and failure fallback can
/// be tested without real audio hardware. Used only on the main actor by the engine.
@MainActor
public final class MasterOutputController {
    public private(set) var softwareVolumeActive: Bool = false
    public private(set) var activeAction: MasterOutputAction = .noDevice
    public private(set) var lastError: String?

    private let startTap: @MainActor (OutputAudioDevice) throws -> Void
    private let stopTap: @MainActor () -> Void
    private let updateTapParameters: @MainActor (Float, Float) -> Void
    private let runningTapDeviceUID: @MainActor () -> String?
    private let writeHardwareState: @MainActor (HardwareOutputWriteState, OutputAudioDevice) -> Bool

    /// Remembers a device whose hardware write failed so repeated control updates
    /// keep using the running software tap instead of retrying/thrashing the tap.
    private var hardwareFallbackUID: String?
    private var lastDeviceUID: String?
    /// Device UID whose hardware attenuation has already been neutralized for the
    /// current software-volume session. Reset whenever we leave software mode or
    /// change devices so returning to hardware mode can write the real state again.
    private var hardwareNeutralizedUID: String?

    public init(
        startTap: @escaping @MainActor (OutputAudioDevice) throws -> Void,
        stopTap: @escaping @MainActor () -> Void,
        updateTapParameters: @escaping @MainActor (Float, Float) -> Void,
        runningTapDeviceUID: @escaping @MainActor () -> String?,
        writeHardwareState: @escaping @MainActor (HardwareOutputWriteState, OutputAudioDevice) -> Bool
    ) {
        self.startTap = startTap
        self.stopTap = stopTap
        self.updateTapParameters = updateTapParameters
        self.runningTapDeviceUID = runningTapDeviceUID
        self.writeHardwareState = writeHardwareState
    }

    public func apply(
        device: OutputAudioDevice?,
        masterVolume: Float,
        masterMuted: Bool,
        masterBalance: Float,
        forced: Bool
    ) {
        if device?.uid != lastDeviceUID {
            hardwareFallbackUID = nil
            hardwareNeutralizedUID = nil
            lastDeviceUID = device?.uid
        }

        guard let device else {
            stopSoftwareTapIfRunning()
            softwareVolumeActive = false
            activeAction = .noDevice
            lastError = nil
            return
        }

        let effectiveForced = forced || hardwareFallbackUID == device.uid
        switch SoftwareVolumePolicy.action(
            deviceAvailable: true,
            hasHardwareVolume: device.hasHardwareVolume,
            forced: effectiveForced,
            balance: masterBalance
        ) {
        case .hardwareVolume:
            stopSoftwareTapIfRunning()
            softwareVolumeActive = false
            hardwareNeutralizedUID = nil
            let writeState = HardwareOutputWriteState(
                volume: masterVolume,
                muted: masterMuted,
                usesHardwareMute: device.hardwareMuteElement != nil
            )
            if writeHardwareState(writeState, device) {
                activeAction = .hardwareVolume
                lastError = nil
            } else {
                // The selected hardware write path is not usable at runtime; fall
                // back to software volume and keep using it for this device.
                hardwareFallbackUID = device.uid
                activeAction = .softwareVolume
                ensureSoftwareTap(
                    on: device,
                    masterVolume: masterVolume,
                    masterMuted: masterMuted,
                    masterBalance: masterBalance
                )
                neutralizeHardwareIfNeeded(on: device)
            }

        case .softwareVolume:
            activeAction = .softwareVolume
            ensureSoftwareTap(
                on: device,
                masterVolume: masterVolume,
                masterMuted: masterMuted,
                masterBalance: masterBalance
            )
            neutralizeHardwareIfNeeded(on: device)

        case .noDevice:
            activeAction = .noDevice
            stopSoftwareTapIfRunning()
            softwareVolumeActive = false
        }
    }

    /// Once the software tap is actually running it supplies all master
    /// attenuation. Any hardware volume/mute left over from hardware mode would be
    /// applied a second time (or silence output), so reset hardware to unity and
    /// unmuted. Only done when the tap is active and only once per device/software
    /// session; tap failures leave the hardware state untouched.
    private func neutralizeHardwareIfNeeded(on device: OutputAudioDevice) {
        guard softwareVolumeActive, device.hasHardwareVolume else { return }
        guard hardwareNeutralizedUID != device.uid else { return }
        let state = HardwareOutputWriteState(
            volume: 1.0,
            muted: false,
            usesHardwareMute: device.hardwareMuteElement != nil
        )
        _ = writeHardwareState(state, device)
        hardwareNeutralizedUID = device.uid
    }

    private func ensureSoftwareTap(
        on device: OutputAudioDevice,
        masterVolume: Float,
        masterMuted: Bool,
        masterBalance: Float
    ) {
        let gain = masterMuted ? 0.0 : masterVolume
        if runningTapDeviceUID() == device.uid {
            updateTapParameters(gain, masterBalance)
            softwareVolumeActive = true
            lastError = nil
            return
        }

        stopSoftwareTapIfRunning()
        do {
            try startTap(device)
            if runningTapDeviceUID() == device.uid {
                updateTapParameters(gain, masterBalance)
                softwareVolumeActive = true
                lastError = nil
            } else {
                softwareVolumeActive = false
                lastError = "Software volume tap did not start."
            }
        } catch {
            softwareVolumeActive = false
            lastError = error.localizedDescription
        }
    }

    private func stopSoftwareTapIfRunning() {
        if runningTapDeviceUID() != nil {
            stopTap()
        }
    }
}

import CoreAudio
import Foundation

/// Shared element-fallback and state rules for the default input device.
/// Input volume and mute use the main element first and channel element 1 as
/// the fallback, matching the asymmetry previously present only on writes.
public enum InputVolumeControl {
    public static let elementFallbackOrder: [UInt32] = [
        kAudioObjectPropertyElementMain,
        1
    ]

    public static func attemptRead<T>(
        elements: [UInt32],
        read: (UInt32) -> T?
    ) -> (value: T, element: UInt32)? {
        for element in elements {
            if let value = read(element) {
                return (value, element)
            }
        }
        return nil
    }

    @discardableResult
    public static func attemptWrite(
        elements: [UInt32],
        write: (UInt32) -> Bool
    ) -> UInt32? {
        for element in elements where write(element) {
            return element
        }
        return nil
    }
}

public struct InputResolvedState: Equatable, Sendable {
    public let volume: Float
    public let muted: Bool

    public init(volume: Float, muted: Bool) {
        self.volume = volume
        self.muted = muted
    }
}

/// Pure reconciliation and write-planning rules for input volume/mute.
public enum InputStateReconciliation {
    public static let defaultVolume: Float = 0.8

    private static func clampedVolume(_ value: Float, fallback: Float) -> Float {
        guard value.isFinite else { return fallback }
        return max(0, min(1, value))
    }

    /// Resolves hardware readings against stored state without clobbering the
    /// stored volume with zero while muted.
    ///
    /// - `hardwareMuted != nil` means the device has a hardware mute property.
    /// - `hardwareMuted == nil` means mute is encoded as volume zero, so a zero
    ///   reading implies muted and retains the stored volume for unmute.
    public static func resolve(
        hardwareVolume: Float?,
        hardwareMuted: Bool?,
        storedVolume: Float,
        storedMuted: Bool
    ) -> InputResolvedState {
        let stored = clampedVolume(storedVolume, fallback: defaultVolume)
        let hardware = hardwareVolume.map { clampedVolume($0, fallback: stored) }

        if let hardwareMuted {
            guard let hardware else {
                return InputResolvedState(volume: stored, muted: hardwareMuted)
            }
            if hardwareMuted && hardware <= 0.0001 {
                // Keep the pre-mute volume so unmuting via software restores it.
                return InputResolvedState(volume: stored, muted: true)
            }
            return InputResolvedState(volume: hardware, muted: hardwareMuted)
        }

        guard let hardware else {
            return InputResolvedState(
                volume: stored,
                muted: storedMuted
            )
        }
        if hardware <= 0.0001 {
            return InputResolvedState(volume: stored, muted: true)
        }
        return InputResolvedState(volume: hardware, muted: false)
    }

    /// Volume value to write. When a hardware mute property was successfully
    /// applied, the stored volume is written as-is; otherwise mute is encoded
    /// as zero volume.
    public static func volumeToWrite(
        volume: Float,
        muted: Bool,
        hardwareMuteApplied: Bool
    ) -> Float {
        if muted && !hardwareMuteApplied {
            return 0
        }
        return clampedVolume(volume, fallback: defaultVolume)
    }
}

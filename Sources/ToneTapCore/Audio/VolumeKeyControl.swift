import Foundation

/// Semantic action produced by a hardware system volume key.
public enum VolumeKeyAction: Equatable, Sendable {
    case volumeUp
    case volumeDown
    case toggleMute
}

public enum VolumeKeyPhase: Equatable, Sendable {
    case down
    case up
    case repeatKey
}

public struct VolumeKeyEvent: Equatable, Sendable {
    public let action: VolumeKeyAction
    public let phase: VolumeKeyPhase

    public init(action: VolumeKeyAction, phase: VolumeKeyPhase) {
        self.action = action
        self.phase = phase
    }
}

public struct VolumeKeyState: Equatable, Sendable {
    public let volume: Float
    public let muted: Bool

    public init(volume: Float, muted: Bool) {
        self.volume = volume
        self.muted = muted
    }
}

/// Pure mapping between macOS NX_SYSDEFINED aux-control events and ToneTap's
/// master software volume state. Used by the app's CGEventTap monitor and unit
/// tests without requiring physical media keys.
public enum VolumeKeyPolicy {
    public static let step: Float = 1.0 / 16.0
    public static let auxControlButtonSubtype = 8

    // NX_KEYTYPE_SOUND_UP / NX_KEYTYPE_SOUND_DOWN / NX_KEYTYPE_MUTE
    public static let soundUpKeyCode = 0
    public static let soundDownKeyCode = 1
    public static let muteKeyCode = 7

    // NX_KEYDOWN / NX_KEYUP / NX_KEYREPEAT from IOKit ev_keymap.h.
    public static let keyDownState = 0x0A
    public static let keyUpState = 0x0B
    public static let keyRepeatState = 0x0C

    public static func action(forKeyCode keyCode: Int) -> VolumeKeyAction? {
        switch keyCode {
        case soundUpKeyCode:
            return .volumeUp
        case soundDownKeyCode:
            return .volumeDown
        case muteKeyCode:
            return .toggleMute
        default:
            return nil
        }
    }

    /// Parses the low 16 bits of an NX_SYSDEFINED event's `data1` field, which
    /// store the key state in bits 8...15 and key flags below.
    public static func event(keyCode: Int, flags: Int) -> VolumeKeyEvent? {
        guard let action = action(forKeyCode: keyCode) else { return nil }
        let state = (flags >> 8) & 0xFF
        let phase: VolumeKeyPhase
        switch state {
        case keyDownState:
            phase = .down
        case keyUpState:
            phase = .up
        case keyRepeatState:
            phase = .repeatKey
        default:
            return nil
        }
        return VolumeKeyEvent(action: action, phase: phase)
    }

    /// Hotkey key-up events are never applied. Mute-key repeats must also be
    /// ignored so holding mute does not rapidly toggle state; the event is still
    /// consumed by the monitor so macOS does not show its own HUD.
    public static func shouldApply(_ event: VolumeKeyEvent) -> Bool {
        guard event.phase != .up else { return false }
        if event.action == .toggleMute && event.phase == .repeatKey {
            return false
        }
        return true
    }

    public static func apply(_ action: VolumeKeyAction, to state: VolumeKeyState) -> VolumeKeyState {
        let current = max(0, min(1, state.volume))
        switch action {
        case .volumeUp:
            return VolumeKeyState(volume: min(1, current + step), muted: false)
        case .volumeDown:
            let next = max(0, current - step)
            return VolumeKeyState(volume: next, muted: next > 0 ? false : state.muted)
        case .toggleMute:
            return VolumeKeyState(volume: current, muted: !state.muted)
        }
    }
}

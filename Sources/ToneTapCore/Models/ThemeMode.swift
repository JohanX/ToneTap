import Foundation

/// User-selectable appearance override. `system` follows the current macOS
/// appearance instead of forcing a color scheme on the panels.
public enum ThemeMode: String, CaseIterable, Sendable {
    case dark
    case light
    case system

    public func isDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .dark: return true
        case .light: return false
        case .system: return systemIsDark
        }
    }

    public static func resolveIsDark(override: String, systemIsDark: Bool) -> Bool {
        (ThemeMode(rawValue: override) ?? .system).isDark(systemIsDark: systemIsDark)
    }
}

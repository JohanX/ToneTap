import AppKit
import Combine
import Foundation
import ToneTapCore

enum SideDrawerMode: Equatable {
    case none
    case app(String) // bundleID
    case interfaces
    case system
}

// MARK: - Shared Floating Panel State

@MainActor
final class PopoverState: ObservableObject {
    @Published var drawer: SideDrawerMode = .none
    @Published var showSystemDetails: Bool = false
    @Published var showAllApps: Bool = false
    @Published var themeOverride: String = UserDefaults.standard.string(forKey: "tonetap.themeOverride") ?? "dark" {
        didSet {
            UserDefaults.standard.set(themeOverride, forKey: "tonetap.themeOverride")
        }
    }
    @Published private(set) var systemIsDark: Bool = false

    init() {
        refreshSystemAppearance()
    }

    /// Resolved theme used directly by both SwiftUI views. For "system" this is
    /// backed by AppKit's effective system appearance rather than SwiftUI's
    /// `colorScheme` environment, which can stay stale when removing a previous
    /// `preferredColorScheme` override.
    var resolvedIsDark: Bool {
        ThemeMode.resolveIsDark(override: themeOverride, systemIsDark: systemIsDark)
    }

    func refreshSystemAppearance() {
        let isDark = NSApplication.shared.effectiveAppearance
            .bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if systemIsDark != isDark {
            systemIsDark = isDark
        }
    }

    var sidePanelWidth: CGFloat {
        switch drawer {
        case .app: return 480
        case .interfaces: return 420
        case .system: return 340
        case .none: return 0
        }
    }
}

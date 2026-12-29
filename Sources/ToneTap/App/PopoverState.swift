import Combine
import Foundation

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

    var sidePanelWidth: CGFloat {
        switch drawer {
        case .app: return 480
        case .interfaces: return 420
        case .system: return 340
        case .none: return 0
        }
    }
}

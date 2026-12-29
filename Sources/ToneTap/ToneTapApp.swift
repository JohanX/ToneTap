import AppKit
import Combine
import SwiftUI

@main
struct ToneTapApp: App {
    @NSApplicationDelegateAdaptor(ToneTapAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

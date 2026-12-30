import AppKit
import SwiftUI

final class ToneTapPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosting view used by both floating panels. `acceptsFirstMouse` makes controls
/// respond on the first click even when the other panel is currently key; without
/// it AppKit consumes that click to focus the panel instead of invoking the control.
final class ToneTapHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

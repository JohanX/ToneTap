import AppKit
import SwiftUI

private final class VolumeHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Owns the floating, click-through volume HUD panel. In software-volume mode
/// ToneTap consumes the hardware volume keys, so macOS no longer displays its
/// native OSD; this HUD supplies equivalent visual feedback for those keys.
@MainActor
final class VolumeHUDController {
    private static let panelSize = NSSize(width: 264, height: 92)

    private let model = VolumeHUDModel()
    private let panel: NSPanel
    private var hideTask: Task<Void, Never>?

    init() {
        let panel = VolumeHUDPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true

        let host = NSHostingView(rootView: VolumeHUDView(model: model))
        host.frame = NSRect(origin: .zero, size: Self.panelSize)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        self.panel = panel
    }

    func show(volume: Float, muted: Bool) {
        hideTask?.cancel()
        hideTask = nil

        model.volume = volume
        model.muted = muted

        if !panel.isVisible || panel.alphaValue < 1 {
            positionPanel()
            panel.alphaValue = panel.isVisible ? panel.alphaValue : 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.10
                panel.animator().alphaValue = 1
            }
        }

        hideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1150))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func invalidate() {
        hideTask?.cancel()
        hideTask = nil
        panel.orderOut(nil)
    }

    private func hide() {
        hideTask = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.hideTask == nil else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: visible.midX - Self.panelSize.width / 2,
            y: visible.minY + 84
        )
        panel.setFrameOrigin(origin)
    }
}

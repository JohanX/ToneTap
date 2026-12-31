import AppKit
import ApplicationServices
import CoreGraphics
import QuartzCore
import SwiftUI
import ToneTapCore

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

private final class VolumeHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Owns the floating, click-through volume HUD panel. In software-volume mode
/// ToneTap consumes the hardware volume keys, so macOS no longer displays its
/// native OSD; this HUD mirrors the native design for the running OS version.
@MainActor
final class VolumeHUDController {
    /// Transparent margin around the capsule inside the panel so the glass
    /// view's edge treatment is not clipped by the window bounds.
    private static let panelPadding: CGFloat = 20

    private let appearance: VolumeHUDAppearance
    private let model = VolumeHUDModel()
    private let panel: NSPanel

    private var hideTask: Task<Void, Never>?
    private var isHiding = false
    private var transitionToken = 0

    private struct AnchorCacheEntry {
        let midX: CGFloat?
        let resolvedAt: Date
    }

    private var anchorCache: [CGDirectDisplayID: AnchorCacheEntry] = [:]
    private var positionedDisplayID: CGDirectDisplayID?
    private var anchorsInvalidated = true

    init() {
        let appearance = VolumeHUDAppearance.current
        self.appearance = appearance
        let capsuleSize = appearance.capsuleSize
        let padding = Self.panelPadding
        let panelSize = NSSize(
            width: capsuleSize.width + padding * 2,
            height: capsuleSize.height + padding * 2
        )

        let panel = VolumeHUDPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0

        let root = NSView(frame: NSRect(origin: .zero, size: panelSize))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor

        let glass = NSGlassEffectView(
            frame: NSRect(
                x: padding,
                y: padding,
                width: capsuleSize.width,
                height: capsuleSize.height
            )
        )
        glass.style = .regular
        glass.cornerRadius = appearance.cornerRadius
        glass.appearance = NSAppearance(named: .darkAqua)
        Self.configureGlass(glass, for: appearance)

        model.appearance = appearance
        let hosting = NSHostingView(rootView: VolumeHUDView(model: model))
        hosting.frame = NSRect(origin: .zero, size: capsuleSize)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        glass.contentView = hosting
        root.addSubview(glass)

        panel.contentView = root
        self.panel = panel

        // Screen geometry/menu bar changes invalidate the cached AX anchor and
        // panel placement. Becoming active invalidates the anchor because the
        // user may have just granted Accessibility permission in System Settings.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppBecameActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleScreenParametersChanged() {
        invalidateLayoutCache()
        if panel.isVisible && !isHiding {
            positionPanel(force: true)
        }
    }

    @objc private func handleAppBecameActive() {
        // Re-resolve the menu-bar anchor lazily on the next show, since the
        // Control Center item may have moved or Accessibility may now be granted.
        invalidateLayoutCache()
    }

    private func invalidateLayoutCache() {
        anchorCache.removeAll(keepingCapacity: true)
        positionedDisplayID = nil
        anchorsInvalidated = true
    }

    /// Shows the HUD for the current software volume state.
    /// - Parameters:
    ///   - volume: Master volume, 0...1.
    ///   - muted: Whether master mute is active.
    ///   - deviceName: Selected output device name (shown in the labelled
    ///     styles and used to select the native device glyph on 27.2+).
    func show(volume: Float, muted: Bool, deviceName: String) {
        let newVolume = max(0, min(1, volume))
        let wasVisible = panel.isVisible && !isHiding && panel.alphaValue > 0.01

        hideTask?.cancel()
        hideTask = nil
        isHiding = false
        transitionToken += 1

        let previousVolume = model.volume
        let previousMuted = model.muted
        let targetDisplayLevel = muted ? 0.0 : Double(newVolume)
        model.title = deviceName

        if wasVisible && appearance == .segmented {
            // The glyph switches at once while the bar's fill slides to its new
            // level. First appearance jumps straight to the new level.
            model.volume = newVolume
            model.muted = muted
            if VolumeHUDMotion.shouldSlideFill(wasVisible: wasVisible)
                && (previousVolume != newVolume || previousMuted != muted) {
                withAnimation(.easeInOut(duration: VolumeHUDMotion.fillSlideDuration)) {
                    model.displayLevel = targetDisplayLevel
                }
            } else {
                model.displayLevel = targetDisplayLevel
            }
        } else {
            model.volume = newVolume
            model.muted = muted
            model.displayLevel = targetDisplayLevel
        }

        if appearance == .segmented,
           VolumeHUDMotion.shouldBounce(
               wasVisible: wasVisible,
               previousVolume: previousVolume,
               previousMuted: previousMuted,
               newVolume: newVolume,
               newMuted: muted
           ) {
            model.bounce += 1
        }

        if !wasVisible {
            positionPanel(force: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = VolumeHUDMotion.entryDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            // Keep the panel where it is during a visible key-repeat sequence;
            // only re-run layout when the display changed or the cache was reset.
            let displayID = presentationScreen()?.displayID
            if anchoredDisplayChanged(displayID) {
                positionPanel(force: true)
            }
            panel.alphaValue = 1
        }

        hideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int(VolumeHUDMotion.holdDuration * 1000)))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.beginHide()
        }
    }

    func invalidate() {
        hideTask?.cancel()
        hideTask = nil
        isHiding = false
        transitionToken += 1
        panel.orderOut(nil)
        panel.alphaValue = 0
    }

    // MARK: - Glass

    private static func configureGlass(_ glass: NSGlassEffectView, for appearance: VolumeHUDAppearance) {
        // Match the native HUD's glass: regular variant 9, no adaptive/scrim
        // states, fresh dark appearance. macOS 26 needs a tiny white tint to
        // match the native brightness; macOS 27's glass is already lighter and
        // uses no tint.
        let settings: [(key: String, selector: String, value: NSNumber)] = [
            ("_variant", "set_variant:", 9),
            ("_scrimState", "set_scrimState:", 0),
            ("_subduedState", "set_subduedState:", 0),
            ("_adaptiveAppearance", "set_adaptiveAppearance:", 0),
            ("_contentLensing", "set_contentLensing:", 0),
            ("_useReducedShadowRadius", "set_useReducedShadowRadius:", 1)
        ]
        for setting in settings where glass.responds(to: NSSelectorFromString(setting.selector)) {
            glass.setValue(setting.value, forKey: setting.key)
        }

        if appearance == .labelledTahoe {
            glass.tintColor = NSColor(calibratedWhite: 1, alpha: 0.03)
        } else {
            glass.tintColor = nil
        }
    }

    // MARK: - Hide / position

    private func beginHide() {
        hideTask = nil
        isHiding = true
        transitionToken += 1
        let token = transitionToken
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = VolumeHUDMotion.exitDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isHiding, self.transitionToken == token else { return }
                self.isHiding = false
                self.panel.alphaValue = 0
                self.panel.orderOut(nil)
            }
        })
    }

    private func anchoredDisplayChanged(_ displayID: CGDirectDisplayID?) -> Bool {
        if anchorsInvalidated { return true }
        if let displayID {
            return positionedDisplayID != displayID
        }
        return positionedDisplayID != nil
    }

    private func positionPanel(force: Bool) {
        guard let screen = presentationScreen() else { return }
        let displayID = screen.displayID
        if !force, !anchorsInvalidated, positionedDisplayID == displayID { return }
        let capsuleSize = appearance.capsuleSize
        let padding = Self.panelPadding
        let screenFrame = screen.frame
        let menuBarHeight = max(0, screenFrame.maxY - screen.visibleFrame.maxY)
        let usableMenuBarHeight = menuBarHeight <= 80 ? menuBarHeight : 0

        let pillTopY = screenFrame.maxY - usableMenuBarHeight - appearance.topInset
        let pillBottomY = pillTopY - capsuleSize.height

        let pillOriginX: CGFloat
        if let anchorMidX = menuBarAnchorMidX(on: screen) {
            let minX = screenFrame.minX + appearance.trailingInset
            let maxX = screenFrame.maxX - appearance.trailingInset - capsuleSize.width
            let idealX = anchorMidX - capsuleSize.width / 2
            if maxX >= minX {
                pillOriginX = min(max(idealX, minX), maxX)
            } else {
                pillOriginX = screenFrame.midX - capsuleSize.width / 2
            }
        } else {
            // No Accessibility / no menu-bar item: center at the top of the screen.
            pillOriginX = screenFrame.midX - capsuleSize.width / 2
        }

        let panelOrigin = NSPoint(
            x: pillOriginX - padding,
            y: pillBottomY - padding
        )
        panel.setFrameOrigin(panelOrigin)
        positionedDisplayID = displayID
        anchorsInvalidated = false
    }

    private func presentationScreen() -> NSScreen? {
        if let main = NSScreen.main {
            return main
        }
        let mouse = NSEvent.mouseLocation
        if let pointerScreen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return pointerScreen
        }
        return NSScreen.screens.first
    }

    // MARK: - Menu bar anchoring

    private static let anchorCacheLifetime: TimeInterval = 60

    private func menuBarAnchorMidX(on screen: NSScreen) -> CGFloat? {
        guard AXIsProcessTrusted() else {
            // Do not cache the untrusted state: permission may be granted while
            // ToneTap keeps running.
            if let displayID = screen.displayID {
                anchorCache.removeValue(forKey: displayID)
            } else {
                anchorCache.removeAll(keepingCapacity: true)
            }
            return nil
        }

        guard let displayID = screen.displayID else {
            return resolveMenuBarAnchorMidX(on: screen)
        }
        if let cached = anchorCache[displayID],
           Date().timeIntervalSince(cached.resolvedAt) < Self.anchorCacheLifetime {
            return cached.midX
        }

        let midX = resolveMenuBarAnchorMidX(on: screen)
        anchorCache[displayID] = AnchorCacheEntry(midX: midX, resolvedAt: Date())
        return midX
    }

    private func resolveMenuBarAnchorMidX(on screen: NSScreen) -> CGFloat? {
        // Only trust Apple's Control Center at its system path; another local
        // process can claim the bundle identifier but not the system location.
        let controlCenter = NSWorkspace.shared.runningApplications.first(where: {
            guard $0.bundleIdentifier == "com.apple.controlcenter",
                  let bundlePath = $0.bundleURL?.standardizedFileURL.path else {
                return false
            }
            return bundlePath == "/System/Library/CoreServices/ControlCenter.app"
        })
        guard let controlCenter else { return nil }

        let appElement = AXUIElementCreateApplication(controlCenter.processIdentifier)
        guard let extrasValue = axValue(appElement, "AXExtrasMenuBar"),
              CFGetTypeID(extrasValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let extras = unsafeDowncast(extrasValue, to: AXUIElement.self)
        guard let children = axValue(extras, kAXChildrenAttribute) as? [AXUIElement] else {
            return nil
        }

        var soundMidX: CGFloat?
        var controlCenterMidX: CGFloat?
        for child in children {
            guard let frame = axFrame(child), frame.width > 0, frame.height > 0 else { continue }
            let identifier = (axValue(child, "AXIdentifier") as? String ?? "").lowercased()
            let description = (axValue(child, kAXDescriptionAttribute) as? String ?? "").lowercased()
            let title = (axValue(child, kAXTitleAttribute) as? String ?? "").lowercased()

            let isSound = identifier == "com.apple.menuextra.sound"
                || identifier.hasSuffix(".sound")
                || description == "sound"
                || title == "sound"
                || identifier.contains("volume")
            if isSound {
                soundMidX = frame.midX
            }

            let isControlCenter = identifier == "com.apple.menuextra.controlcenter"
                || description == "control center"
                || title == "control center"
            if isControlCenter {
                controlCenterMidX = frame.midX
            }
        }

        guard let midX = soundMidX ?? controlCenterMidX else { return nil }
        // Only anchor when the item is on the screen showing the HUD.
        let frame = screen.frame
        guard midX >= frame.minX && midX <= frame.maxX else { return nil }
        return midX
    }

    private func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return result == .success ? value : nil
    }

    private func axFrame(_ element: AXUIElement) -> CGRect? {
        guard let positionValue = axValue(element, kAXPositionAttribute),
              let sizeValue = axValue(element, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        let position = unsafeDowncast(positionValue, to: AXValue.self)
        let size = unsafeDowncast(sizeValue, to: AXValue.self)
        var origin = CGPoint.zero
        var sizeValueOut = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin),
              AXValueGetValue(size, .cgSize, &sizeValueOut) else {
            return nil
        }
        return CGRect(origin: origin, size: sizeValueOut)
    }
}

import AppKit
import Combine
import SwiftUI
import ToneTapCore

// MARK: - AppDelegate

@MainActor
final class ToneTapAppDelegate: NSObject, NSApplicationDelegate {
    private let engine = AudioTapEngine()
    private let popoverState = PopoverState()

    private var statusItem: NSStatusItem?
    private var displayedStatusPresentation: StatusItemPresentation?
    private static let statusTitleFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static let statusSymbolConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    private lazy var statusSymbolImages: [String: NSImage] = {
        var images: [String: NSImage] = [:]
        for name in ["speaker.slash.fill", "slider.horizontal.3"] {
            images[name] = NSImage(systemSymbolName: name, accessibilityDescription: "ToneTap")?
                .withSymbolConfiguration(Self.statusSymbolConfig)
        }
        return images
    }()
    private var mainPanel: ToneTapPanel?
    private var sidePanel: ToneTapPanel?
    private var mainHost: NSHostingView<ToneTapMainWindowView>?
    private var sideHost: NSHostingView<ToneTapSideWindowView>?

    private var mainAnchorTop: CGFloat = 0
    private var mainAnchorRight: CGFloat = 0
    private let mainCardWidth: CGFloat = 336
    private let cardGap: CGFloat = 10
    private let shadowPad: CGFloat = 18

    private var isOpen: Bool = false
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var mediaKeyMonitor: MediaKeyMonitor?
    private var volumeHUDController: VolumeHUDController?
    private var systemAppearanceObserver: NSObjectProtocol?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        // Panels and SwiftUI hosting views are created only when the menu is
        // opened. Closed/idle ToneTap therefore has no hidden view graph to
        // invalidate, and closing a panel releases its hosting view entirely.
        applyAppearance(popoverState.themeOverride)
        updateStatusItem(volume: engine.masterVolume, muted: engine.masterMuted)
        bindState()
        bindMediaKeys()

        systemAppearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.popoverState.refreshSystemAppearance()
                guard self.popoverState.themeOverride == "system" else { return }
                self.applyAppearance("system")
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isOpen else { return false }
                if self.popoverState.drawer != .none {
                    self.popoverState.drawer = .none
                } else {
                    self.closePanels()
                }
                return true
            }
            return handled ? nil : event
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        mediaKeyMonitor?.retryPermissionIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeGlobalClickMonitor()
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let systemAppearanceObserver {
            DistributedNotificationCenter.default().removeObserver(systemAppearanceObserver)
            self.systemAppearanceObserver = nil
        }
        mediaKeyMonitor?.invalidate()
        mediaKeyMonitor = nil
        volumeHUDController?.invalidate()
        volumeHUDController = nil
        engine.shutdownAllTaps()
    }

    private func makeFloatingPanel() -> ToneTapPanel {
        let panel = ToneTapPanel(
            contentRect: NSRect(x: 0, y: 0, width: 372, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        // Keep the popover above normal windows but below system permission dialogs.
        // .statusBar would cover the TCC System Audio Recording prompt while CoreAudio
        // blocks the main thread waiting for the user to respond.
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        return panel
    }

    private func bindState() {
        engine.$masterVolume
            .combineLatest(engine.$masterMuted)
            .sink { [weak self] volume, muted in
                // Use the emitted values: @Published sends in willSet, so reading
                // engine.masterVolume/masterMuted synchronously here sees the
                // previous state and leaves the status item one update behind.
                self?.updateStatusItem(volume: volume, muted: muted)
            }
            .store(in: &cancellables)

        popoverState.$themeOverride
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                self?.applyAppearance(mode)
            }
            .store(in: &cancellables)

        popoverState.$drawer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.syncSidePanelVisibilityAndFrame()
                }
            }
            .store(in: &cancellables)

        popoverState.$showSystemDetails
            .merge(with: popoverState.$showAllApps)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.updateMainPanelFrame()
                    self?.syncSidePanelVisibilityAndFrame()
                }
            }
            .store(in: &cancellables)

        engine.$runningApps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.handleRunningAppsChanged()
                }
            }
            .store(in: &cancellables)

        engine.$lastError
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.updateMainPanelFrame()
                }
            }
            .store(in: &cancellables)

        engine.$showOnlyPlayingApps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.updateMainPanelFrame()
                }
            }
            .store(in: &cancellables)

        engine.$outputDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isOpen else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.syncSidePanelVisibilityAndFrame()
                }
            }
            .store(in: &cancellables)
    }

    /// Creates the HUD panel/controller only when it is first needed: either a
    /// media-key action must show it or software-volume mode becomes active.
    private func ensureVolumeHUDController() -> VolumeHUDController {
        if let volumeHUDController {
            return volumeHUDController
        }
        let controller = VolumeHUDController()
        volumeHUDController = controller
        return controller
    }

    private func bindMediaKeys() {
        let monitor = MediaKeyMonitor(
            onActions: { [weak self] actions in
                guard let self else { return }
                for action in actions {
                    self.engine.handleVolumeKey(action)
                }
                self.ensureVolumeHUDController().show(
                    volume: self.engine.masterVolume,
                    muted: self.engine.masterMuted,
                    deviceName: self.engine.defaultOutputDevice?.name ?? "Volume"
                )
            },
            onStatusChange: { [weak self] active, permissionRequired in
                self?.engine.setVolumeKeyControlStatus(
                    active: active,
                    permissionRequired: permissionRequired
                )
            }
        )
        mediaKeyMonitor = monitor

        engine.$softwareVolumeActive
            .sink { [weak self] active in
                guard let self else { return }
                if active {
                    _ = self.ensureVolumeHUDController()
                }
                self.mediaKeyMonitor?.setIntercepting(active)
            }
            .store(in: &cancellables)
    }

    private func updateStatusItem(volume: Float, muted: Bool) {
        guard let button = statusItem?.button else { return }
        let presentation = StatusItemPresentation.make(
            volume: volume,
            muted: muted
        )
        guard presentation != displayedStatusPresentation else { return }
        displayedStatusPresentation = presentation
        button.image = statusSymbolImages[presentation.symbolName]
        button.attributedTitle = NSAttributedString(
            string: presentation.title,
            attributes: [.font: Self.statusTitleFont]
        )
    }

    private func applyAppearance(_ mode: String) {
        if mode == "system" {
            popoverState.refreshSystemAppearance()
        }
        let appearance = NSAppearance(named: popoverState.resolvedIsDark ? .darkAqua : .aqua)
        mainPanel?.appearance = appearance
        sidePanel?.appearance = appearance
    }

    @objc private func togglePopover(_ sender: Any?) {
        if isOpen {
            closePanels()
        } else {
            openPanels()
        }
    }

    private func ensurePanelsCreated() {
        if mainPanel == nil {
            mainPanel = makeFloatingPanel()
        }
        if mainHost == nil, let mainPanel {
            let hosting = ToneTapHostingView(
                rootView: ToneTapMainWindowView(engine: engine, state: popoverState)
            )
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            mainPanel.contentView = hosting
            mainHost = hosting
        }

        if sidePanel == nil {
            sidePanel = makeFloatingPanel()
        }
        if sideHost == nil, let sidePanel {
            let hosting = ToneTapHostingView(
                rootView: ToneTapSideWindowView(engine: engine, state: popoverState) { [weak self] in
                    DispatchQueue.main.async { [weak self] in
                        self?.syncSidePanelVisibilityAndFrame()
                    }
                }
            )
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            sidePanel.contentView = hosting
            sideHost = hosting
        }
        applyAppearance(popoverState.themeOverride)
    }

    private func openPanels() {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        ensurePanelsCreated()
        guard let mainPanel else { return }

        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // Anchor the main 336px card's top-right edge cleanly beneath the menu bar icon.
        // Because the side panel is a separate NSPanel, this anchor NEVER shifts when apps or tabs open.
        mainAnchorTop = min(buttonScreenRect.minY - 6, visibleFrame.maxY - 6)
        var rightEdge = min(buttonScreenRect.maxX, visibleFrame.maxX - 8)
        rightEdge = max(rightEdge, visibleFrame.minX + mainCardWidth + 8)
        mainAnchorRight = rightEdge

        isOpen = true
        applyAppearance(popoverState.themeOverride)
        engine.setMeteringActive(true)
        engine.refreshRunningApps()
        updateMainPanelFrame()
        mainPanel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        syncSidePanelVisibilityAndFrame()
        installGlobalClickMonitor()
        mediaKeyMonitor?.retryPermissionIfNeeded()
    }

    private func closePanels() {
        isOpen = false
        removeGlobalClickMonitor()
        engine.setMeteringActive(false)
        sidePanel?.orderOut(nil)
        mainPanel?.orderOut(nil)
        popoverState.drawer = .none
        // Release hidden SwiftUI hosting views so they cannot observe or redraw
        // while the panels are closed.
        mainPanel?.contentView = nil
        sidePanel?.contentView = nil
        mainHost = nil
        sideHost = nil
    }

    private func updateMainPanelFrame() {
        guard isOpen, let mainPanel, let mainHost else { return }
        mainHost.layoutSubtreeIfNeeded()
        let fitting = mainHost.fittingSize
        let panelW = mainCardWidth + shadowPad * 2
        let panelH = max(200, ceil(fitting.height))
        let screenMinY = (mainPanel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.minY ?? 0

        let originX = mainAnchorRight + shadowPad - panelW
        let originY = max(screenMinY + 4, (mainAnchorTop + shadowPad) - panelH)
        let nextFrame = NSRect(x: originX, y: originY, width: panelW, height: panelH)
        if mainPanel.frame != nextFrame {
            mainPanel.setFrame(nextFrame, display: true, animate: false)
        }
    }

    private func handleRunningAppsChanged() {
        if case .app(let bundleID) = popoverState.drawer,
           !engine.runningApps.contains(where: { $0.bundleID == bundleID }) {
            // The selected app exited; close the stale drawer so the side panel
            // never lingers blank and uncloseable.
            popoverState.drawer = .none
        }
        updateMainPanelFrame()
        syncSidePanelVisibilityAndFrame()
    }

    private func syncSidePanelVisibilityAndFrame() {
        guard isOpen, let sidePanel, let sideHost, let mainPanel else {
            self.sidePanel?.orderOut(nil)
            return
        }
        guard popoverState.drawer != .none else {
            sidePanel.orderOut(nil)
            return
        }

        sideHost.layoutSubtreeIfNeeded()
        let fitting = sideHost.fittingSize
        let cardW = popoverState.sidePanelWidth
        let panelW = cardW + shadowPad * 2
        let panelH = max(140, ceil(fitting.height))

        let screenVisible = (mainPanel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let mainCardVisibleLeft = mainPanel.frame.minX + shadowPad
        let mainCardVisibleRight = mainPanel.frame.maxX - shadowPad

        // Prefer opening immediately to the LEFT of the stationary main panel.
        // Only flip to the right if the status icon is near the far-left edge of the screen.
        var sideVisibleRight = mainCardVisibleLeft - cardGap
        if sideVisibleRight - cardW < screenVisible.minX + 8 {
            let sideVisibleLeft = mainCardVisibleRight + cardGap
            sideVisibleRight = min(sideVisibleLeft + cardW, screenVisible.maxX - 8)
        }

        let originX = sideVisibleRight + shadowPad - panelW
        let originY = max(screenVisible.minY + 4, (mainAnchorTop + shadowPad) - panelH)
        sidePanel.setFrame(NSRect(x: originX, y: originY, width: panelW, height: panelH), display: true, animate: false)
        if !sidePanel.isVisible {
            sidePanel.orderFront(nil)
        }
    }

    private func installGlobalClickMonitor() {
        removeGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePanels()
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }
}

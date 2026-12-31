import AppKit
import ApplicationServices
import CoreGraphics
import ToneTapCore

/// Intercepts the keyboard's hardware volume up/down/mute keys only while ToneTap
/// is actively providing software master volume for the default output device.
/// On hardware-volume devices events pass straight through to macOS; on devices
/// without hardware volume controls they control ToneTap's software master volume.
/// Consuming media-key events requires Accessibility permission.
final class MediaKeyMonitor: @unchecked Sendable {
    // NSEventTypeSystemDefined / kCGEventSystemDefined = 14. CoreGraphics does
    // not expose the enum case in Swift, so use the documented raw value.
    private static let systemDefinedEventType = CGEventType(rawValue: 14)!

    private let onActions: @MainActor @Sendable ([VolumeKeyAction]) -> Void
    private let onStatusChange: @MainActor @Sendable (_ active: Bool, _ permissionRequired: Bool) -> Void

    private let lock = NSLock()
    private var intercepting = false
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var promptedForAccessibility = false
    private var retryTask: Task<Void, Never>?
    private var pendingActions: [VolumeKeyAction] = []
    private var drainScheduled = false

    init(
        onActions: @escaping @MainActor @Sendable ([VolumeKeyAction]) -> Void,
        onStatusChange: @escaping @MainActor @Sendable (_ active: Bool, _ permissionRequired: Bool) -> Void
    ) {
        self.onActions = onActions
        self.onStatusChange = onStatusChange
    }

    @MainActor
    func setIntercepting(_ enabled: Bool) {
        lock.withLock { intercepting = enabled }

        if !enabled {
            retryTask?.cancel()
            retryTask = nil
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            publishStatus(active: false, permissionRequired: false)
            return
        }

        if installOrEnableTap() {
            retryTask?.cancel()
            retryTask = nil
            publishStatus(active: true, permissionRequired: false)
        } else {
            publishStatus(active: false, permissionRequired: true)
            startRetryLoopIfNeeded()
        }
    }

    @MainActor
    func invalidate() {
        retryTask?.cancel()
        retryTask = nil
        lock.withLock {
            intercepting = false
        }
        teardownTapResources()
    }

    deinit {
        retryTask?.cancel()
        teardownTapResources()
    }

    /// Idempotent teardown: disable delivery first, remove the run-loop source,
    /// then invalidate the mach port. Clearing locked state before the CoreGraphics
    /// calls guarantees a second invalidate/deinit cannot double-release, and no
    /// callback can run after this returns because the callback context is an
    /// unretained reference to `self`. Called on the main thread from `deinit`
    /// when the owner deallocates without explicitly invalidating.
    private func teardownTapResources() {
        let (existingTap, existingSource): (CFMachPort?, CFRunLoopSource?) = lock.withLock {
            let pair = (tap, runLoopSource)
            tap = nil
            runLoopSource = nil
            pendingActions.removeAll()
            drainScheduled = false
            return pair
        }
        if let existingTap {
            CGEvent.tapEnable(tap: existingTap, enable: false)
        }
        if let existingSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), existingSource, .commonModes)
        }
        if let existingTap {
            CFMachPortInvalidate(existingTap)
        }
    }

    @MainActor
    private func installOrEnableTap() -> Bool {
        if let tap = lock.withLock({ tap }) {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }

        guard AXIsProcessTrusted() else {
            requestAccessibilityPermissionIfNeeded()
            return false
        }

        let mask = CGEventMask(1) << Self.systemDefinedEventType.rawValue
        guard let newTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else {
            return false
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        lock.withLock {
            tap = newTap
            runLoopSource = source
        }
        return true
    }

    @MainActor
    private func requestAccessibilityPermissionIfNeeded() {
        guard !promptedForAccessibility else { return }
        promptedForAccessibility = true
        // The public AXUIElement.h constant is a mutable C global that Swift 6
        // rejects referencing from a main-actor method; its documented value is
        // the stable string "AXTrustedCheckOptionPrompt".
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Called when ToneTap becomes active again (e.g. returning from System
    /// Settings after granting Accessibility) so permission is detected
    /// immediately instead of waiting for the backoff timer.
    @MainActor
    func retryPermissionIfNeeded() {
        guard lock.withLock({ intercepting }) else { return }
        if installOrEnableTap() {
            retryTask?.cancel()
            retryTask = nil
            publishStatus(active: true, permissionRequired: false)
        } else if retryTask == nil {
            startRetryLoopIfNeeded()
        }
    }

    @MainActor
    private func startRetryLoopIfNeeded() {
        guard retryTask == nil else { return }
        retryTask = Task { @MainActor [weak self] in
            let delays: [Duration] = [
                .seconds(1),
                .seconds(2),
                .seconds(5),
                .seconds(10),
                .seconds(30)
            ]
            var attempt = 0
            while !Task.isCancelled {
                let delay = delays[min(attempt, delays.count - 1)]
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                let shouldIntercept = self.lock.withLock { self.intercepting }
                guard shouldIntercept else { return }
                if self.installOrEnableTap() {
                    self.publishStatus(active: true, permissionRequired: false)
                    self.retryTask = nil
                    return
                }
                attempt += 1
            }
        }
    }

    @MainActor
    private func publishStatus(active: Bool, permissionRequired: Bool) {
        onStatusChange(active, permissionRequired)
    }

    /// Key-repeat events can arrive before the main actor drains the previous
    /// batch. Apply them in order as one batch so the HUD is shown once per
    /// batch rather than once per physical key event.
    @MainActor
    private func drainPendingActions() {
        let actions = lock.withLock { () -> [VolumeKeyAction] in
            let batch = pendingActions
            pendingActions.removeAll(keepingCapacity: true)
            drainScheduled = false
            return batch
        }
        guard !actions.isEmpty else { return }
        onActions(actions)
    }

    private func reenableIfIntercepting() {
        let shouldIntercept = lock.withLock { intercepting }
        guard shouldIntercept, let tap = lock.withLock({ tap }) else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handleSystemDefinedEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let shouldIntercept = lock.withLock { intercepting }
        guard shouldIntercept else { return Unmanaged.passUnretained(event) }

        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == VolumeKeyPolicy.auxControlButtonSubtype else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 >> 16) & 0xFFFF
        let flags = data1 & 0xFFFF
        guard let parsed = VolumeKeyPolicy.event(keyCode: keyCode, flags: flags) else {
            return Unmanaged.passUnretained(event)
        }

        if VolumeKeyPolicy.shouldApply(parsed) {
            let action = parsed.action
            let shouldSchedule = lock.withLock { () -> Bool in
                pendingActions.append(action)
                guard !drainScheduled else { return false }
                drainScheduled = true
                return true
            }
            if shouldSchedule {
                Task { @MainActor [weak self] in
                    self?.drainPendingActions()
                }
            }
        }
        // Consume both key-down, repeat, and key-up so macOS does not also show
        // its own no-op volume HUD or mutate a device whose volume is
        // software-controlled. Ignored mute repeats are still consumed.
        return nil
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let monitor = Unmanaged<MediaKeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            monitor.reenableIfIntercepting()
            return Unmanaged.passUnretained(event)
        }

        guard type.rawValue == MediaKeyMonitor.systemDefinedEventType.rawValue else {
            return Unmanaged.passUnretained(event)
        }
        return monitor.handleSystemDefinedEvent(event)
    }
}

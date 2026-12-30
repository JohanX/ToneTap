import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Listeners, Polling & Live Peak Metering

extension AudioTapEngine {
    // MARK: - Listeners, Polling & Live Peak Metering

    func installListeners() {
        let systemObj = AudioObjectID(kAudioObjectSystemObject)

        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.handleDeviceListChanged()
            }
        }
        hardwareListenerBlock = devBlock
        AudioObjectAddPropertyListenerBlock(systemObj, &devAddr, DispatchQueue.main, devBlock)

        var defOutAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defOutBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.handleDefaultOutputChanged()
            }
        }
        defaultOutputListenerBlock = defOutBlock
        AudioObjectAddPropertyListenerBlock(systemObj, &defOutAddr, DispatchQueue.main, defOutBlock)

        var defInAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defInBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshDevices()
                self?.syncInputStateFromHardware()
            }
        }
        defaultInputListenerBlock = defInBlock
        AudioObjectAddPropertyListenerBlock(systemObj, &defInAddr, DispatchQueue.main, defInBlock)

        var procAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let procBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshRunningApps()
            }
        }
        processListListenerBlock = procBlock
        AudioObjectAddPropertyListenerBlock(systemObj, &procAddr, DispatchQueue.main, procBlock)

        let nc = NSWorkspace.shared.notificationCenter
        let launchObs = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRunningApps()
            }
        }
        let termObs = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRunningApps()
            }
        }
        workspaceObservers = [launchObs, termObs]
    }

    // MARK: - Hardware Output Property Observation

    /// Keeps CoreAudio listeners registered only for the property actually used
    /// by the active hardware-output mode. Device, mechanism, mute-capability, and
    /// hardware/software mode changes all flow through the pure diff planner.
    func updateHardwareOutputObservers() {
        let target: HardwareOutputObservationTarget?
        if masterOutputController.activeAction == .hardwareVolume,
           let device = defaultOutputDevice,
           let mechanism = selectedVolumeMechanism(for: device) {
            target = HardwareOutputObservationTarget(
                deviceObjectID: device.objectID,
                deviceUID: device.uid,
                volumeMechanism: mechanism,
                muteElement: device.hardwareMuteElement
            )
        } else {
            target = nil
        }

        let delta = hardwareObservationPlanner.update(target: target)
        for key in delta.removed {
            removeHardwareOutputListener(for: key)
        }
        for key in delta.added {
            addHardwareOutputListener(for: key)
        }
        if target == nil {
            hardwareEchoSuppressor.reset()
        }
    }

    func addHardwareOutputListener(for key: HardwareOutputListenerKey) {
        guard hardwareOutputListenerBlocks[key] == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.handleHardwareOutputPropertyChanged(key)
            }
        }
        var address = AudioObjectPropertyAddress(
            mSelector: key.selector,
            mScope: key.scope,
            mElement: key.element
        )
        let status = AudioObjectAddPropertyListenerBlock(
            key.deviceObjectID,
            &address,
            DispatchQueue.main,
            block
        )
        if status == noErr {
            hardwareOutputListenerBlocks[key] = block
        } else {
            logger.error("Failed to install hardware output listener (OSStatus \(status))")
        }
    }

    func removeHardwareOutputListener(for key: HardwareOutputListenerKey) {
        guard let block = hardwareOutputListenerBlocks.removeValue(forKey: key) else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: key.selector,
            mScope: key.scope,
            mElement: key.element
        )
        AudioObjectRemovePropertyListenerBlock(key.deviceObjectID, &address, DispatchQueue.main, block)
    }

    func handleHardwareOutputPropertyChanged(_ key: HardwareOutputListenerKey) {
        guard hardwareObservationPlanner.activeKeys.contains(key),
              let target = hardwareObservationPlanner.currentTarget,
              let device = defaultOutputDevice,
              device.objectID == target.deviceObjectID,
              device.uid == target.deviceUID else {
            return
        }

        switch key.kind {
        case .volume:
            guard let hardwareVolume = readHardwareVolume(
                mechanism: target.volumeMechanism,
                deviceID: device.objectID
            ) else { return }
            if hardwareEchoSuppressor.isVolumeEcho(hardwareVolume) { return }
            let update = HardwareOutputSyncPolicy.volumeChange(
                hardwareVolume: hardwareVolume,
                currentVolume: masterVolume,
                currentMuted: masterMuted,
                hardwareMuteSupported: device.hardwareMuteSupported
            )
            guard let update else { return }
            if let volume = update.volume {
                masterVolume = volume
            }
            if let muted = update.muted {
                masterMuted = muted
            }
            schedulePersistState()

        case .mute:
            guard let muteElement = device.hardwareMuteElement,
                  let hardwareMuted = readHardwareMute(element: muteElement, deviceID: device.objectID) else {
                return
            }
            if hardwareEchoSuppressor.isMuteEcho(hardwareMuted) { return }
            guard let muted = HardwareOutputSyncPolicy.muteChange(
                hardwareMuted: hardwareMuted,
                currentMuted: masterMuted
            ) else { return }
            masterMuted = muted
            schedulePersistState()
        }
    }

    // MARK: - Centralized Device Change Reconciliation

    /// Reconciles device-dependent state whenever the device list changes. Property
    /// listeners already dispatch here on the main actor; `setDefaultOutputDevice`
    /// uses the same path so manual and system changes cannot diverge.
    func handleDeviceListChanged() {
        let previousDefault = defaultOutputDevice
        refreshDevices()
        if hardwareIdentityChanged(from: previousDefault, to: defaultOutputDevice) {
            syncMasterStateFromHardwareIfApplicable()
        }
        applyMasterOutputState()
        reconcileActiveTapsForDeviceChange()
    }

    func handleDefaultOutputChanged() {
        refreshDevices()
        syncMasterStateFromHardwareIfApplicable()
        applyMasterOutputState()
        reconcileActiveTapsForDeviceChange()
    }

    /// Reconciles only taps whose effective destination or process validity changed:
    /// default-routed taps follow the new default, explicit routes stay on their
    /// device while available, and taps fall back to default when an explicit device
    /// disappears. Repeated notifications are idempotent because `reconcileTap`
    /// keeps an existing tap when target and process objects are unchanged.
    func reconcileActiveTapsForDeviceChange() {
        let liveBundleIDs = Set(runningApps.map(\.bundleID))
        for bundleID in Array(activeTaps.keys) where !liveBundleIDs.contains(bundleID) {
            stopTap(for: bundleID, refreshGlobalExclusions: false)
        }

        for app in runningApps {
            let s = settings(for: app.bundleID)
            let hasTap = activeTaps[app.bundleID] != nil
            guard hasTap || (app.isPlayingAudio && !s.isUnityPassThrough) else { continue }
            reconcileTap(for: app)
        }
        refreshGlobalTapExclusionsIfNeeded()
    }

    func startPollingPlayingState() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { break }
                self.refreshRunningApps()
                for app in self.runningApps {
                    let s = self.settings(for: app.bundleID)
                    let hasTap = self.activeTaps[app.bundleID] != nil
                    if hasTap || (app.isPlayingAudio && !s.isUnityPassThrough) {
                        self.reconcileTap(for: app)
                    }
                }
            }
        }
    }

    func startMeteringLoop() {
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(90))
                guard let self else { break }
                var next: [String: Float] = [:]
                for app in self.runningApps {
                    let s = self.settings(for: app.bundleID)
                    if s.muted {
                        next[app.bundleID] = 0
                    } else if let handle = self.activeTaps[app.bundleID] {
                        let peak = handle.processor.consumePeakLevel()
                        next[app.bundleID] = min(1.0, peak)
                    } else if app.isPlayingAudio {
                        // Subtle activity indicator when CoreAudio reports active output in pass-through mode
                        next[app.bundleID] = 0.25
                    } else {
                        next[app.bundleID] = 0
                    }
                }
                self.appLevels = next
            }
        }
    }

    // MARK: - CoreAudio Property Helpers
}

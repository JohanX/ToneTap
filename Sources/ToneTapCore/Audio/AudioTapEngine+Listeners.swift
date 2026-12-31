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
                self?.scheduleRefresh(.deviceList)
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
                self?.scheduleRefresh(.defaultOutput)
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
                self?.scheduleRefresh(.defaultInput)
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
                self?.scheduleRefresh(.runningApps)
            }
        }
        processListListenerBlock = procBlock
        AudioObjectAddPropertyListenerBlock(systemObj, &procAddr, DispatchQueue.main, procBlock)

        let nc = NSWorkspace.shared.notificationCenter
        let launchObs = nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefresh(.runningApps)
            }
        }
        let termObs = nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefresh(.runningApps)
            }
        }
        // After sleep/wake, devices and processes may have changed while
        // listeners were suspended; schedule a coalesced full reconciliation.
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleRefresh(.deviceList)
                self?.scheduleRefresh(.runningApps)
            }
        }
        workspaceObservers = [launchObs, termObs, wakeObs]
    }

    /// Coalesces the burst of CoreAudio/NSWorkspace notifications that commonly
    /// accompany app launches and device changes into one refresh pass.
    func scheduleRefresh(_ kind: RefreshKind) {
        guard !isShuttingDown else { return }
        pendingRefreshKinds.insert(kind)
        guard refreshCoalesceTask == nil else { return }
        refreshCoalesceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.refreshCoalesceTask = nil
            let pending = self.pendingRefreshKinds
            self.pendingRefreshKinds.removeAll()
            self.performCoalescedRefreshes(pending)
        }
    }

    func performCoalescedRefreshes(_ pending: Set<RefreshKind>) {
        guard !isShuttingDown else { return }
        var refreshedDevices = false
        if pending.contains(.deviceList) {
            handleDeviceListChanged()
            refreshedDevices = true
        } else if pending.contains(.defaultOutput) {
            handleDefaultOutputChanged()
            refreshedDevices = true
        }
        if pending.contains(.defaultInput) {
            if !refreshedDevices {
                if !refreshDefaultInputFlagsFromCache() {
                    refreshDevices()
                }
            }
            syncInputStateFromHardware()
        }
        if pending.contains(.runningApps) {
            refreshRunningApps()
        }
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
            if removeHardwareOutputListener(for: key) {
                hardwareObservationPlanner.markRemoved(key)
            }
        }
        for key in delta.added {
            if addHardwareOutputListener(for: key) {
                hardwareObservationPlanner.markInstalled(key)
            }
        }
        if target == nil {
            hardwareEchoSuppressor.reset()
        }
    }

    @discardableResult
    func addHardwareOutputListener(for key: HardwareOutputListenerKey) -> Bool {
        guard hardwareOutputListenerBlocks[key] == nil else { return true }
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
            return true
        }
        logger.error("Failed to install hardware output listener (OSStatus \(status)); will retry")
        return false
    }

    @discardableResult
    func removeHardwareOutputListener(for key: HardwareOutputListenerKey) -> Bool {
        guard let block = hardwareOutputListenerBlocks[key] else { return true }
        var address = AudioObjectPropertyAddress(
            mSelector: key.selector,
            mScope: key.scope,
            mElement: key.element
        )
        let status = AudioObjectRemovePropertyListenerBlock(key.deviceObjectID, &address, DispatchQueue.main, block)
        if status == noErr {
            hardwareOutputListenerBlocks.removeValue(forKey: key)
            return true
        }
        logger.error("Failed to remove hardware output listener (OSStatus \(status)); will retry")
        return false
    }

    // MARK: - Sample Rate Observation for Active Tap Targets

    func desiredSampleRateTargets() -> Set<SampleRateObserverKey> {
        var targetUIDs = Set(activeTaps.values.map(\.targetDeviceUID))
        if let globalTapHandle {
            targetUIDs.insert(globalTapHandle.targetDeviceUID)
        }
        var keys = Set<SampleRateObserverKey>()
        for uid in targetUIDs {
            if let device = outputDevice(for: uid) {
                keys.insert(SampleRateObserverKey(deviceObjectID: device.objectID, deviceUID: device.uid))
            }
        }
        return keys
    }

    func updateSampleRateObservers() {
        let delta = sampleRateObservationPlanner.update(targets: desiredSampleRateTargets())
        for key in delta.removed {
            removeSampleRateListener(for: key)
        }
        for key in delta.added {
            addSampleRateListener(for: key)
        }
    }

    func addSampleRateListener(for key: SampleRateObserverKey) {
        guard sampleRateListenerBlocks[key] == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.handleSampleRateChanged(key)
            }
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectAddPropertyListenerBlock(
            key.deviceObjectID,
            &address,
            DispatchQueue.main,
            block
        )
        if status == noErr {
            sampleRateListenerBlocks[key] = block
        } else {
            logger.error("Failed to install sample-rate listener (OSStatus \(status))")
        }
    }

    func removeSampleRateListener(for key: SampleRateObserverKey) {
        guard let block = sampleRateListenerBlocks.removeValue(forKey: key) else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(key.deviceObjectID, &address, DispatchQueue.main, block)
    }

    func handleSampleRateChanged(_ key: SampleRateObserverKey) {
        guard sampleRateObservationPlanner.activeKeys.contains(key) else { return }
        // Refreshing also re-verifies the object's device UID and re-plans the
        // sample-rate listener if CoreAudio reused the object ID for another device.
        handleDeviceListChanged()
    }

    func handleHardwareOutputPropertyChanged(_ key: HardwareOutputListenerKey) {
        guard hardwareObservationPlanner.activeKeys.contains(key),
              let target = hardwareObservationPlanner.currentTarget,
              let device = defaultOutputDevice,
              device.objectID == target.deviceObjectID,
              device.uid == target.deviceUID,
              key.deviceUID == device.uid else {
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
        // Default-output changes only alter which cached device is flagged as
        // default; avoid re-probing every device's capabilities unless the new
        // default is not in the cache.
        if !refreshDefaultOutputFlagsFromCache() {
            refreshDevices()
        }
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

    /// Polling is only needed while the UI is visible or while at least one
    /// running app has non-unity settings that may need an automatic tap when
    /// playback starts. Unity pass-through menus and closed idle panels do no
    /// periodic CoreAudio/icon discovery at all.
    func shouldPollPlayingState() -> Bool {
        PlayingStatePollingPolicy.shouldPoll(
            isMeteringActive: isMeteringActive,
            hasActiveTaps: !activeTaps.isEmpty,
            hasConfiguredNonUnityApps: runningApps.contains {
                !settings(for: $0.bundleID).isUnityPassThrough
            },
            needsSoftwareTapRetry: needsRequiredGlobalSoftwareTap(),
            isShuttingDown: isShuttingDown
        )
    }

    func syncPollingState() {
        guard shouldPollPlayingState() else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        startPollingPlayingState()
    }

    func startPollingPlayingState() {
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                guard self.shouldPollPlayingState() else {
                    self.pollTask = nil
                    return
                }
                self.pollPlayingState()
            }
        }
    }

    func pollPlayingState() {
        refreshRunningApps()
        for app in runningApps {
            let s = settings(for: app.bundleID)
            let hasTap = activeTaps[app.bundleID] != nil
            if hasTap || (app.isPlayingAudio && !s.isUnityPassThrough) {
                reconcileTap(for: app)
            }
        }
        retryRequiredGlobalSoftwareTap(force: false)
        // Retry hardware listener installations that failed on an earlier pass
        // (for example after a transient CoreAudio error) on the poll cadence.
        updateHardwareOutputObservers()
    }

    func startMeteringLoop() {
        guard meterTask == nil, isMeteringActive else { return }
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isMeteringActive else { break }
                self.publishMeterLevels()
                do {
                    try await Task.sleep(for: .milliseconds(90))
                } catch {
                    break
                }
            }
        }
    }

    func publishMeterLevels() {
        var next: [String: Float] = [:]
        for app in runningApps {
            let s = settings(for: app.bundleID)
            if s.muted {
                next[app.bundleID] = 0
            } else if let handle = activeTaps[app.bundleID] {
                let peak = handle.processor.consumePeakLevel()
                next[app.bundleID] = min(1.0, peak)
            } else if app.isPlayingAudio {
                // Subtle activity indicator when CoreAudio reports active output in pass-through mode
                next[app.bundleID] = 0.25
            } else {
                next[app.bundleID] = 0
            }
        }
        meterLevels.update(rawLevels: next)
    }

    // MARK: - CoreAudio Property Helpers
}

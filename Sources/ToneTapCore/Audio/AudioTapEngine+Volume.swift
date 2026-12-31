import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - System Output & Input Volume, Balance & Software Volume

extension AudioTapEngine {
    // MARK: - System Output & Input Volume, Balance, External USB Software Volume

    public func deviceSupportsHardwareVolume(_ deviceID: AudioObjectID) -> Bool {
        probeHardwareVolumeCapability(deviceID).hasHardwareVolume
    }

    /// Probes each supported hardware-volume property explicitly. The resulting
    /// mechanism list is stored on `OutputAudioDevice` and used for both reads and
    /// writes until `refreshDevices()` invalidates it on device changes.
    func probeHardwareVolumeCapability(_ deviceID: AudioObjectID) -> HardwareVolumeCapability {
        func isWritable(_ mechanism: HardwareVolumeMechanism) -> Bool {
            var address = AudioObjectPropertyAddress(
                mSelector: mechanism.selector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: mechanism.element
            )
            guard AudioObjectHasProperty(deviceID, &address) else { return false }
            var settable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
        }
        return HardwareVolumeCapability(
            virtualMainWritable: isWritable(.virtualMain),
            scalarWritable: isWritable(.scalar(element: 1))
        )
    }

    func probeHardwareMuteElement(
        _ deviceID: AudioObjectID,
        capability: HardwareVolumeCapability
    ) -> UInt32? {
        for element in HardwareVolumeControl.muteElementCandidates(mechanisms: capability.mechanisms) {
            var address = hardwareMuteAddress(element: element)
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
                  settable.boolValue else { continue }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
                  size == UInt32(MemoryLayout<UInt32>.size) else { continue }
            return element
        }
        return nil
    }

    func hardwareMuteAddress(element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }

    func inputVolumeAddress(element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
    }

    func inputMuteAddress(element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: element
        )
    }

    func probeInputVolumeElements(_ deviceID: AudioObjectID) -> [UInt32] {
        InputVolumeControl.elementFallbackOrder.filter { element in
            var address = inputVolumeAddress(element: element)
            guard AudioObjectHasProperty(deviceID, &address) else { return false }
            var settable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
        }
    }

    func probeInputMuteElement(_ deviceID: AudioObjectID) -> UInt32? {
        for element in InputVolumeControl.elementFallbackOrder {
            var address = inputMuteAddress(element: element)
            guard AudioObjectHasProperty(deviceID, &address) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr,
                  settable.boolValue else { continue }
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
                  size == UInt32(MemoryLayout<UInt32>.size) else { continue }
            return element
        }
        return nil
    }

    func readHardwareVolume(
        mechanism: HardwareVolumeMechanism,
        deviceID: AudioObjectID
    ) -> Float? {
        var address = AudioObjectPropertyAddress(
            mSelector: mechanism.selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: mechanism.element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr else {
            return nil
        }
        return max(0.0, min(1.0, volume))
    }

    func readHardwareVolume(from device: OutputAudioDevice) -> HardwareVolumeReadResult? {
        HardwareVolumeControl.attemptRead(mechanisms: device.hardwareVolumeMechanisms) { mechanism in
            readHardwareVolume(mechanism: mechanism, deviceID: device.objectID)
        }
    }

    func writeHardwareVolume(
        _ volume: Float,
        mechanism: HardwareVolumeMechanism,
        deviceID: AudioObjectID
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: mechanism.selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: mechanism.element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var value = max(0.0, min(1.0, volume))
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
        ) == noErr
    }

    func writeHardwareVolume(_ volume: Float, to device: OutputAudioDevice) -> HardwareVolumeWriteOutcome {
        let outcome = HardwareVolumeControl.attemptWrite(mechanisms: device.hardwareVolumeMechanisms) { mechanism in
            writeHardwareVolume(volume, mechanism: mechanism, deviceID: device.objectID)
        }
        if case .failed = outcome {
            logger.error("Hardware volume write failed for device")
        }
        return outcome
    }

    func readHardwareMute(element: UInt32, deviceID: AudioObjectID) -> Bool? {
        var address = hardwareMuteAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              size == UInt32(MemoryLayout<UInt32>.size) else { return nil }
        return value != 0
    }

    func writeHardwareMute(_ muted: Bool, element: UInt32, deviceID: AudioObjectID) -> Bool {
        var address = hardwareMuteAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &value
        ) == noErr
    }

    public func countAppsRouted(to device: OutputAudioDevice) -> Int {
        runningApps.reduce(0) { total, app in
            let pref = settings(for: app.bundleID).preferredOutputUID
            let targetUID = pref == "default" ? defaultOutputDevice?.uid : pref
            return total + (targetUID == device.uid ? 1 : 0)
        }
    }

    public func isSoftwareVolumeForced(for device: OutputAudioDevice) -> Bool {
        forceSoftwareByUID[device.uid] ?? false
    }

    public func setForceSoftwareVolume(_ force: Bool, for device: OutputAudioDevice) {
        forceSoftwareByUID[device.uid] = force
        persistImmediately()
        applyMasterOutputState()
    }

    public func setDefaultOutputDevice(_ device: OutputAudioDevice) {
        var mutableID = device.objectID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &mutableID
        )
        if status != noErr {
            lastError = "Failed to switch output device (OSStatus \(status))"
        } else {
            lastError = nil
            handleDefaultOutputChanged()
        }
    }

    public func setDefaultInputDevice(_ device: InputAudioDevice) {
        var mutableID = device.objectID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioObjectID>.size),
            &mutableID
        )
        if status == noErr {
            lastError = nil
            if !refreshDefaultInputFlagsFromCache() {
                refreshDevices()
            }
            syncInputStateFromHardware()
        } else {
            lastError = "Failed to switch input device (OSStatus \(status))"
        }
    }

    public func setInputVolume(_ volume: Float) {
        let clamped = volume.isFinite ? max(0.0, min(1.0, volume)) : InputStateReconciliation.defaultVolume
        let changed = inputVolume != clamped || (clamped > 0 && inputMuted)
        inputVolume = clamped
        if inputVolume > 0 && inputMuted { inputMuted = false }
        applyInputVolumeToHardware()
        if changed {
            schedulePersistState()
        }
    }

    public func toggleInputMute() {
        inputMuted.toggle()
        applyInputVolumeToHardware()
        schedulePersistState()
    }

    func readInputVolumeElement(_ element: UInt32, deviceID: AudioObjectID) -> Float? {
        var address = inputVolumeAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              size == UInt32(MemoryLayout<Float32>.size),
              value.isFinite else { return nil }
        return max(0.0, min(1.0, value))
    }

    func readInputMuteElement(_ element: UInt32, deviceID: AudioObjectID) -> Bool? {
        var address = inputMuteAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              size == UInt32(MemoryLayout<UInt32>.size) else { return nil }
        return value != 0
    }

    func writeInputVolumeElement(_ volume: Float, element: UInt32, deviceID: AudioObjectID) -> Bool {
        var address = inputVolumeAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        let safeVolume = volume.isFinite ? max(0.0, min(1.0, volume)) : InputStateReconciliation.defaultVolume
        var value: Float32 = safeVolume
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
        ) == noErr
    }

    func writeInputMuteElement(_ muted: Bool, element: UInt32, deviceID: AudioObjectID) -> Bool {
        var address = inputMuteAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &value
        ) == noErr
    }

    func syncInputStateFromHardware() {
        guard let dev = defaultInputDevice else { return }
        let elements = dev.inputVolumeElements.isEmpty
            ? InputVolumeControl.elementFallbackOrder
            : dev.inputVolumeElements
        let hardwareVolume = InputVolumeControl.attemptRead(elements: elements) { element in
            readInputVolumeElement(element, deviceID: dev.objectID)
        }?.value
        let hardwareMuted = dev.hardwareMuteElement.flatMap { element in
            readInputMuteElement(element, deviceID: dev.objectID)
        }
        let resolved = InputStateReconciliation.resolve(
            hardwareVolume: hardwareVolume,
            hardwareMuted: hardwareMuted,
            storedVolume: inputVolume,
            storedMuted: inputMuted
        )
        if inputVolume != resolved.volume || inputMuted != resolved.muted {
            inputVolume = resolved.volume
            inputMuted = resolved.muted
            schedulePersistState()
        }
    }

    func applyInputVolumeToHardware() {
        guard let dev = defaultInputDevice else { return }
        let elements = dev.inputVolumeElements.isEmpty
            ? InputVolumeControl.elementFallbackOrder
            : dev.inputVolumeElements

        var hardwareMuteApplied = false
        if let muteElement = dev.hardwareMuteElement {
            if writeInputMuteElement(inputMuted, element: muteElement, deviceID: dev.objectID) {
                hardwareMuteApplied = true
            } else {
                logger.error("Input hardware mute write failed for device; encoding mute as volume zero")
            }
        }

        let volumeToWrite = InputStateReconciliation.volumeToWrite(
            volume: inputVolume,
            muted: inputMuted,
            hardwareMuteApplied: hardwareMuteApplied
        )
        let writtenElement = InputVolumeControl.attemptWrite(elements: elements) { element in
            writeInputVolumeElement(volumeToWrite, element: element, deviceID: dev.objectID)
        }
        if writtenElement == nil {
            logger.error("Input hardware volume write failed for device")
        }
    }

    public func setMasterVolume(_ volume: Float) {
        masterVolume = max(0.0, min(1.0, volume))
        if masterVolume > 0 && masterMuted {
            masterMuted = false
        }
        applyMasterOutputState()
        schedulePersistState()
    }

    public func toggleMasterMute() {
        masterMuted.toggle()
        applyMasterOutputState()
        schedulePersistState()
    }

    /// Applies a hardware media-key action to ToneTap's software master volume.
    public func handleVolumeKey(_ action: VolumeKeyAction) {
        let next = VolumeKeyPolicy.apply(
            action,
            to: VolumeKeyState(volume: masterVolume, muted: masterMuted)
        )
        guard next.volume != masterVolume || next.muted != masterMuted else { return }
        masterVolume = next.volume
        masterMuted = next.muted
        applyMasterOutputState()
        schedulePersistState()
    }

    public func setMasterBalance(_ balance: Float) {
        masterBalance = max(-1.0, min(1.0, balance))
        applyMasterOutputState()
        schedulePersistState()
    }

    func updateSoftwareVolumeMode() {
        guard let device = defaultOutputDevice else {
            softwareVolumeActive = false
            return
        }
        let required = SoftwareVolumePolicy.requiresSoftwareVolume(
            hasHardwareVolume: device.hasHardwareVolume,
            forced: isSoftwareVolumeForced(for: device),
            balance: masterBalance
        )
        // Published state must reflect an actually running global tap, never just
        // the requested mode. `applyMasterOutputState()` performs start/stop.
        let nextActive = required && globalTapHandle?.targetDeviceUID == device.uid
        if softwareVolumeActive != nextActive {
            softwareVolumeActive = nextActive
        }
    }

    func hardwareIdentityChanged(
        from previous: OutputAudioDevice?,
        to current: OutputAudioDevice?
    ) -> Bool {
        previous?.objectID != current?.objectID
            || previous?.uid != current?.uid
            || previous?.hardwareVolumeMechanisms != current?.hardwareVolumeMechanisms
            || previous?.hardwareMuteElement != current?.hardwareMuteElement
    }

    func syncMasterStateFromHardwareIfApplicable() {
        guard let device = defaultOutputDevice,
              SoftwareVolumePolicy.action(
                deviceAvailable: true,
                hasHardwareVolume: device.hasHardwareVolume,
                forced: isSoftwareVolumeForced(for: device),
                balance: masterBalance
              ) == .hardwareVolume else {
            return
        }
        hardwareEchoSuppressor.reset()
        let volumeResult = readHardwareVolume(from: device)
        if let volumeResult {
            selectedHardwareVolumeMechanism = volumeResult.mechanism
            masterVolume = max(0.0, min(1.0, volumeResult.volume))
        }
        if let muteElement = device.hardwareMuteElement {
            if let muted = readHardwareMute(element: muteElement, deviceID: device.objectID) {
                masterMuted = muted
            }
        } else if let volumeResult, volumeResult.volume > 0 {
            // Mute is encoded as zero volume on this device, so non-zero hardware
            // volume means it is currently unmuted (possibly changed while ToneTap
            // was not running).
            masterMuted = false
        }
    }

    func selectedVolumeMechanism(for device: OutputAudioDevice) -> HardwareVolumeMechanism? {
        if let selected = selectedHardwareVolumeMechanism,
           device.hardwareVolumeMechanisms.contains(selected) {
            return selected
        }
        return device.hardwareVolumeMechanisms.first
    }

    func writeHardwareOutputState(
        _ state: HardwareOutputWriteState,
        to device: OutputAudioDevice
    ) -> Bool {
        let muteElement = device.hardwareMuteElement
        let usesHardwareMute = muteElement != nil
        let targetVolume = state.muted && !usesHardwareMute
            ? 0.0
            : max(0.0, min(1.0, state.volume))

        // When unmuting, clear the hardware mute before changing volume so a
        // subsequent volume-write failure cannot leave the device muted while the
        // software fallback tries to supply audible output.
        if let muteElement, !state.muted {
            guard writeHardwareMute(false, element: muteElement, deviceID: device.objectID) else {
                logger.error("Hardware unmute write failed for device")
                return false
            }
        }

        let outcome = writeHardwareVolume(targetVolume, to: device)
        guard case .written(let mechanism) = outcome else {
            selectedHardwareVolumeMechanism = nil
            return false
        }
        selectedHardwareVolumeMechanism = mechanism

        if let muteElement, state.muted {
            guard writeHardwareMute(true, element: muteElement, deviceID: device.objectID) else {
                logger.error("Hardware mute write failed for device")
                return false
            }
        }

        let actualVolume = readHardwareVolume(mechanism: mechanism, deviceID: device.objectID) ?? targetVolume
        hardwareEchoSuppressor.recordOwnVolumeWrite(actualVolume)
        if usesHardwareMute {
            hardwareEchoSuppressor.recordOwnMuteWrite(state.muted)
        }
        return true
    }

    func applyMasterOutputState() {
        let device = defaultOutputDevice
        // The global tap's aggregate and EQ coefficients are tied to the device's
        // nominal sample rate. If the rate changed while the tap was running,
        // stop it first so the controller recreates it at the new rate.
        if let device, let handle = globalTapHandle, handle.targetDeviceUID == device.uid {
            let desiredRate = TapTargetResolver.effectiveSampleRate(device.sampleRate)
            if abs(handle.appliedSampleRate - desiredRate) > TapTargetResolver.sampleRateTolerance {
                stopGlobalSoftwareTap()
            }
        }
        masterOutputController.apply(
            device: device,
            masterVolume: masterVolume,
            masterMuted: masterMuted,
            masterBalance: masterBalance,
            forced: device.map { isSoftwareVolumeForced(for: $0) } ?? false
        )
        softwareVolumeActive = masterOutputController.softwareVolumeActive
        if let error = masterOutputController.lastError {
            lastError = error
        }
        if let device, globalTapHandle?.targetDeviceUID == device.uid {
            globalTapRetryAttempts = 0
            nextGlobalTapRetryDate = nil
        }
        refreshAppTapMasterProcessing()
        updateHardwareOutputObservers()
        updateSampleRateObservers()
        syncPollingState()
    }

    func requiredSoftwareTapMissing(for device: OutputAudioDevice) -> Bool {
        let required = SoftwareVolumePolicy.requiresSoftwareVolume(
            hasHardwareVolume: device.hasHardwareVolume,
            forced: isSoftwareVolumeForced(for: device),
            balance: masterBalance
        )
        return required && globalTapHandle?.targetDeviceUID != device.uid
    }

    func needsRequiredGlobalSoftwareTap() -> Bool {
        guard !isShuttingDown, let device = defaultOutputDevice else { return false }
        return requiredSoftwareTapMissing(for: device)
    }

    /// Explicit user refresh path: retry immediately regardless of backoff.
    public func retryGlobalSoftwareTapIfNeeded() {
        retryRequiredGlobalSoftwareTap(force: true)
    }

    /// Retries a failed/missing required global software tap. Polling uses the
    /// backoff schedule so a denied permission does not cause repeated CoreAudio
    /// tap creation attempts every poll tick.
    func retryRequiredGlobalSoftwareTap(force: Bool) {
        guard !isShuttingDown, let device = defaultOutputDevice else { return }
        guard requiredSoftwareTapMissing(for: device) else {
            globalTapRetryAttempts = 0
            nextGlobalTapRetryDate = nil
            return
        }
        if !force, let next = nextGlobalTapRetryDate, Date() < next { return }

        applyMasterOutputState()
        guard globalTapHandle?.targetDeviceUID != device.uid else {
            globalTapRetryAttempts = 0
            nextGlobalTapRetryDate = nil
            return
        }
        globalTapRetryAttempts = min(globalTapRetryAttempts + 1, 6)
        let delay = min(30.0, pow(2.0, Double(globalTapRetryAttempts)))
        nextGlobalTapRetryDate = Date().addingTimeInterval(delay)
    }

    /// Master software volume/balance only applies to audio sent to the current
    /// default output device. Apps routed elsewhere keep their independent app
    /// gain/pan and rely on that device's own volume path.
    func masterSoftwareProcessingApplies(to targetDeviceUID: String) -> Bool {
        masterOutputController.activeAction == .softwareVolume
            && defaultOutputDevice?.uid == targetDeviceUID
    }

    func tapProcessorGain(
        targetDeviceUID: String,
        settings: AppAudioSettings
    ) -> TapProcessorGain {
        let appGain = settings.muted ? 0.0 : settings.volume
        guard masterSoftwareProcessingApplies(to: targetDeviceUID) else {
            return TapProcessorGain(gain: appGain, balance: settings.stereoPan)
        }
        let masterGain = masterMuted ? 0.0 : masterVolume
        return TapOutputComposer.compose(
            appGain: appGain,
            appPan: settings.stereoPan,
            masterGain: masterGain,
            masterBalance: masterBalance
        )
    }

    func applyAppTapGainAndBalance(
        to processor: EQProcessor,
        targetDeviceUID: String,
        settings: AppAudioSettings
    ) {
        let parameters = tapProcessorGain(targetDeviceUID: targetDeviceUID, settings: settings)
        processor.setGain(parameters.gain)
        processor.setBalance(parameters.balance)
    }

    func applyAppTapGainAndBalance(_ handle: ActiveTapHandle, settings: AppAudioSettings) {
        applyAppTapGainAndBalance(
            to: handle.processor,
            targetDeviceUID: handle.targetDeviceUID,
            settings: settings
        )
    }

    func refreshAppTapMasterProcessing() {
        for bundleID in Array(activeTaps.keys) {
            guard var handle = activeTaps[bundleID] else { continue }
            let desired = tapProcessorGain(
                targetDeviceUID: handle.targetDeviceUID,
                settings: settings(for: bundleID)
            )
            guard handle.appliedGainBalance != desired else { continue }
            applyAppTapGainAndBalance(handle, settings: settings(for: bundleID))
            handle.appliedGainBalance = desired
            activeTaps[bundleID] = handle
        }
    }

    /// Builds the CoreAudio IO block in a nonisolated context so it never inherits
    /// @MainActor isolation. The block runs on CoreAudio's real-time IO thread; an
    /// actor-isolated closure triggers Swift 6's dynamic isolation check (SIGTRAP).
    nonisolated static func makeRealtimeIOBlock(
        processor: EQProcessor,
        inputBufferOffset: Int = 0
    ) -> AudioDeviceIOBlock {
        return { _, inData, _, outData, _ in
            processor.process(
                input: inData,
                output: outData,
                inputBufferOffset: inputBufferOffset
            )
        }
    }

    /// Aggregate devices containing a bidirectional output device expose that
    /// subdevice's input buffers before the appended stereo tap buffer. The tap is
    /// the final input stream, so skip the leading subdevice input buffers.
    func tapInputBufferOffset(for aggregateID: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(aggregateID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return 0
        }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, storage) == noErr else {
            return 0
        }
        let buffers = UnsafeMutableAudioBufferListPointer(
            storage.assumingMemoryBound(to: AudioBufferList.self)
        )
        let activeInputBuffers = buffers.filter { $0.mNumberChannels > 0 }.count
        return max(0, activeInputBuffers - 1)
    }

    public func startGlobalSoftwareVolumeTap(targetDevice: OutputAudioDevice) throws {
        if ownProcessObjectID == nil {
            ownProcessObjectID = translatePIDToProcessObject(getpid())
        }
        let excluded = GlobalTapExclusionPolicy.exclusions(
            ownProcessID: ownProcessObjectID,
            tapProcessIDs: activeTaps.values.map(\.targetProcessIDs)
        )

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        let tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "ToneTap Software Volume"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            let message = describeTapError(status)
            lastError = message
            throw AudioTapFailure(message)
        }
        var staged = StagedTeardown()
        staged.add { AudioHardwareDestroyProcessTap(tapID) }
        if let formatError = EQProcessor.tapFormatValidationError(for: tapID) {
            staged.rollback()
            lastError = formatError
            throw AudioTapFailure(formatError)
        }

        let sampleRate = TapTargetResolver.effectiveSampleRate(targetDevice.sampleRate)
        let processor = EQProcessor(sampleRate: sampleRate)
        processor.setGain(masterMuted ? 0.0 : masterVolume)
        processor.setBalance(masterBalance)

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ToneTap Software Volume Aggregate",
            kAudioAggregateDeviceUIDKey: "com.tonetap.agg.software-volume.\(tapUUID.uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: targetDevice.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: targetDevice.uid]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString
                ]
            ]
        ]

        var aggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDescription as CFDictionary, &aggID)
        guard aggStatus == noErr else {
            staged.rollback()
            let message = "Aggregate device creation failed (OSStatus \(aggStatus))."
            lastError = message
            throw AudioTapFailure(message)
        }
        staged.add { AudioHardwareDestroyAggregateDevice(aggID) }

        var procID: AudioDeviceIOProcID?
        let inputOffset = tapInputBufferOffset(for: aggID)
        let globalIOBlock = Self.makeRealtimeIOBlock(
            processor: processor,
            inputBufferOffset: inputOffset
        )
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil, globalIOBlock)
        guard procStatus == noErr, let validProcID = procID else {
            staged.rollback()
            let message = "Audio IOProc setup failed (OSStatus \(procStatus))."
            lastError = message
            throw AudioTapFailure(message)
        }
        staged.add { AudioDeviceDestroyIOProcID(aggID, validProcID) }

        let startStatus = AudioDeviceStart(aggID, validProcID)
        guard startStatus == noErr else {
            staged.rollback()
            let message = "Audio device start failed (OSStatus \(startStatus))."
            lastError = message
            throw AudioTapFailure(message)
        }
        staged.commit()

        globalTapHandle = ActiveTapHandle(
            tapID: tapID,
            aggregateID: aggID,
            ioProcID: validProcID,
            processor: processor,
            targetDeviceUID: targetDevice.uid,
            targetProcessIDs: [],
            appliedSampleRate: sampleRate
        )
        globalTapExcludedProcessIDs = Set(excluded)
        softwareVolumeActive = true
        lastError = nil
        activeTapCount = activeTaps.count + 1
        updateSampleRateObservers()
    }

    func stopGlobalSoftwareTap() {
        if let handle = globalTapHandle {
            AudioDeviceStop(handle.aggregateID, handle.ioProcID)
            AudioDeviceDestroyIOProcID(handle.aggregateID, handle.ioProcID)
            AudioHardwareDestroyAggregateDevice(handle.aggregateID)
            AudioHardwareDestroyProcessTap(handle.tapID)
            globalTapHandle = nil
            globalTapExcludedProcessIDs = []
            softwareVolumeActive = false
            activeTapCount = activeTaps.count
            updateSampleRateObservers()
        }
    }

    /// Per-app taps change which processes must be excluded from the global
    /// software-volume tap. Recreate the global tap only when that exclusion set
    /// actually changed so start/stop reconciliation remains cheap and idempotent.
    func refreshGlobalTapExclusionsIfNeeded() {
        guard let handle = globalTapHandle else { return }
        let excluded = GlobalTapExclusionPolicy.exclusions(
            ownProcessID: ownProcessObjectID,
            tapProcessIDs: activeTaps.values.map(\.targetProcessIDs)
        )
        guard Set(excluded) != globalTapExcludedProcessIDs else { return }

        let targetUID = handle.targetDeviceUID
        stopGlobalSoftwareTap()
        guard let device = outputDevices.first(where: { $0.uid == targetUID })
            ?? (defaultOutputDevice?.uid == targetUID ? defaultOutputDevice : nil) else {
            return
        }
        do {
            try startGlobalSoftwareVolumeTap(targetDevice: device)
        } catch {
            softwareVolumeActive = false
            lastError = error.localizedDescription
        }
    }
}

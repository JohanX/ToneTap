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
        var virtualMain = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualMain) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &virtualMain, &settable) == noErr && settable.boolValue {
                return true
            }
        }
        var scalarVol = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 1
        )
        if AudioObjectHasProperty(deviceID, &scalarVol) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(deviceID, &scalarVol, &settable) == noErr && settable.boolValue {
                return true
            }
        }
        return false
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
        persistState()
        updateSoftwareVolumeMode()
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
            refreshDevices()
            syncMasterStateFromHardwareIfApplicable()
            for app in runningApps where settings(for: app.bundleID).preferredOutputUID == "default" {
                if activeTaps[app.bundleID] != nil {
                    reconcileTap(for: app)
                }
            }
            applyMasterOutputState()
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
            refreshDevices()
            syncInputStateFromHardware()
        }
    }

    public func setInputVolume(_ volume: Float) {
        inputVolume = max(0.0, min(1.0, volume))
        if inputVolume > 0 && inputMuted { inputMuted = false }
        applyInputVolumeToHardware()
    }

    public func toggleInputMute() {
        inputMuted.toggle()
        applyInputVolumeToHardware()
    }

    func syncInputStateFromHardware() {
        guard let dev = defaultInputDevice else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var vol: Float32 = inputVolume
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(dev.objectID, &addr, 0, nil, &size, &vol) == noErr {
            inputVolume = max(0.0, min(1.0, vol))
        }
    }

    func applyInputVolumeToHardware() {
        guard let dev = defaultInputDevice else { return }
        var mutableVol: Float32 = inputMuted ? 0.0 : inputVolume
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(dev.objectID, &addr) {
            AudioObjectSetPropertyData(dev.objectID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &mutableVol)
        } else {
            addr.mElement = 1
            AudioObjectSetPropertyData(dev.objectID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &mutableVol)
        }
    }

    public func setMasterVolume(_ volume: Float) {
        masterVolume = max(0.0, min(1.0, volume))
        if masterVolume > 0 && masterMuted {
            masterMuted = false
        }
        applyMasterOutputState()
        persistState()
    }

    public func toggleMasterMute() {
        masterMuted.toggle()
        applyMasterOutputState()
        persistState()
    }

    public func setMasterBalance(_ balance: Float) {
        masterBalance = max(-1.0, min(1.0, balance))
        applyMasterOutputState()
        persistState()
    }

    func updateSoftwareVolumeMode() {
        guard let device = defaultOutputDevice else {
            softwareVolumeActive = false
            return
        }
        let forced = isSoftwareVolumeForced(for: device)
        softwareVolumeActive = forced || !device.hasHardwareVolume || abs(masterBalance) >= 0.01
    }

    func syncMasterStateFromHardwareIfApplicable() {
        guard let device = defaultOutputDevice, device.hasHardwareVolume, !isSoftwareVolumeForced(for: device) else {
            return
        }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var vol: Float32 = masterVolume
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(device.objectID, &address, 0, nil, &size, &vol) == noErr {
            masterVolume = max(0.0, min(1.0, vol))
        }
    }

    func applyMasterOutputState() {
        guard let device = defaultOutputDevice else { return }
        updateSoftwareVolumeMode()

        if !softwareVolumeActive && device.hasHardwareVolume {
            stopGlobalSoftwareTap()
            var mutableVol: Float32 = masterMuted ? 0.0 : masterVolume
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectSetPropertyData(
                device.objectID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<Float32>.size),
                &mutableVol
            )
        } else {
            if globalTapHandle == nil || globalTapHandle?.targetDeviceUID != device.uid {
                stopGlobalSoftwareTap()
                do {
                    try startGlobalSoftwareVolumeTap(targetDevice: device)
                } catch {
                    logger.error("Global software volume tap failed: \(error.localizedDescription)")
                }
            }
            globalTapHandle?.processor.setGain(masterMuted ? 0.0 : masterVolume)
            globalTapHandle?.processor.setBalance(masterBalance)
        }
    }

    /// Builds the CoreAudio IO block in a nonisolated context so it never inherits
    /// @MainActor isolation. The block runs on CoreAudio's real-time IO thread; an
    /// actor-isolated closure triggers Swift 6's dynamic isolation check (SIGTRAP).
    nonisolated static func makeRealtimeIOBlock(processor: EQProcessor) -> AudioDeviceIOBlock {
        return { _, inData, _, outData, _ in
            processor.process(input: inData, output: outData)
        }
    }

    public func startGlobalSoftwareVolumeTap(targetDevice: OutputAudioDevice) throws {
        var excluded: [AudioObjectID] = []
        if let ownObj = translatePIDToProcessObject(getpid()) {
            excluded.append(ownObj)
        }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        let tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "ToneTap Software Volume"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            lastError = describeTapError(status)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        let processor = EQProcessor(sampleRate: targetDevice.sampleRate > 0 ? targetDevice.sampleRate : 48_000)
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
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Aggregate device creation failed (OSStatus \(aggStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }

        var procID: AudioDeviceIOProcID?
        let globalIOBlock = Self.makeRealtimeIOBlock(processor: processor)
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil, globalIOBlock)
        guard procStatus == noErr, let validProcID = procID else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Audio IOProc setup failed (OSStatus \(procStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(procStatus))
        }

        let startStatus = AudioDeviceStart(aggID, validProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggID, validProcID)
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Audio device start failed (OSStatus \(startStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(startStatus))
        }

        globalTapHandle = ActiveTapHandle(
            tapID: tapID,
            aggregateID: aggID,
            ioProcID: validProcID,
            processor: processor,
            targetDeviceUID: targetDevice.uid,
            targetProcessID: AudioObjectID(kAudioObjectUnknown)
        )
        lastError = nil
        activeTapCount = activeTaps.count + 1
    }

    func stopGlobalSoftwareTap() {
        if let handle = globalTapHandle {
            AudioDeviceStop(handle.aggregateID, handle.ioProcID)
            AudioDeviceDestroyIOProcID(handle.aggregateID, handle.ioProcID)
            AudioHardwareDestroyAggregateDevice(handle.aggregateID)
            AudioHardwareDestroyProcessTap(handle.tapID)
            globalTapHandle = nil
            activeTapCount = activeTaps.count
        }
    }
}

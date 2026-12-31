import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Per-App Tap Lifecycle

extension AudioTapEngine {
    // MARK: - Per-App Tap Lifecycle

    func resolvedProcessObjectIDs(for app: RunningAudioApp) -> [AudioObjectID] {
        ProcessObjectResolution.resolve(
            candidateIDs: app.processObjectIDs,
            livePIDs: liveAudioProcessPIDs,
            expectedProcessPIDs: app.processObjectPIDs,
            expectedAppPID: app.pid
        ) { [weak self] in
            // Use the fresh live map captured by the last discovery pass; do
            // not issue a HAL query per candidate during polling.
            self?.liveAudioProcessPIDs.first(where: { $0.value == app.pid })?.key
        }
    }

    func outputDevice(for UID: String) -> OutputAudioDevice? {
        outputDevices.first(where: { $0.uid == UID })
            ?? (defaultOutputDevice?.uid == UID ? defaultOutputDevice : nil)
    }

    func reconcileTap(for app: RunningAudioApp) {
        defer {
            syncPollingState()
            updateSampleRateObservers()
        }
        let s = settings(for: app.bundleID)
        let existing = activeTaps[app.bundleID]
        let processIDs = resolvedProcessObjectIDs(for: app)
        let targetUID = TapTargetResolver.targetDeviceUID(
            preferredOutputUID: s.preferredOutputUID,
            availableDeviceUIDs: outputDevices.map(\.uid),
            defaultOutputUID: defaultOutputDevice?.uid
        )
        let targetDevice = targetUID.flatMap { outputDevice(for: $0) }
        let desiredSampleRate = targetDevice.map {
            TapTargetResolver.effectiveSampleRate($0.sampleRate)
        }

        let action = TapTargetResolver.action(
            isAppPresent: true,
            isUnityPassThrough: s.isUnityPassThrough,
            existingTargetUID: existing?.targetDeviceUID,
            existingProcessObjectIDs: existing?.targetProcessIDs ?? [],
            desiredTargetUID: targetUID,
            desiredProcessObjectIDs: processIDs,
            existingSampleRate: existing?.appliedSampleRate,
            desiredSampleRate: desiredSampleRate
        )

        switch action {
        case .stop:
            stopTap(for: app.bundleID, refreshGlobalExclusions: false)

        case .keep:
            guard var existing = activeTaps[app.bundleID] else { return }
            var didChange = false
            let desiredDSP = TapDSPConfiguration(settings: s)
            if existing.appliedDSP != desiredDSP {
                let result = existing.processor.configure(
                    bandsDB: s.bandsDB,
                    preampDB: s.preampDB,
                    highPassHz: s.highPassHz,
                    enabled: s.eqEnabled,
                    magicBoost: s.magicBoost
                )
                if result == .applied {
                    existing.appliedDSP = desiredDSP
                    didChange = true
                }
            }
            let desiredGain = tapProcessorGain(
                targetDeviceUID: existing.targetDeviceUID,
                settings: s
            )
            if existing.appliedGainBalance != desiredGain {
                applyAppTapGainAndBalance(to: existing.processor, targetDeviceUID: existing.targetDeviceUID, settings: s)
                existing.appliedGainBalance = desiredGain
                didChange = true
            }
            if didChange {
                activeTaps[app.bundleID] = existing
            }

        case .restart:
            stopTap(for: app.bundleID, refreshGlobalExclusions: false)
            if let targetDevice, !processIDs.isEmpty {
                do {
                    try startTap(for: app, processObjectIDs: processIDs, targetDevice: targetDevice, settings: s)
                } catch {
                    logger.error("Tap start failed for \(app.bundleID): \(error.localizedDescription)")
                    updateError(.appTap(app.bundleID), error.localizedDescription)
                }
            }
        }
        refreshGlobalTapExclusionsIfNeeded()
    }

    /// Pure builder for the process tap description. Includes every resolved
    /// process object attributed to the app in a deduplicated deterministic order.
    nonisolated static func makeProcessTapDescription(
        appName: String,
        processObjectIDs: [AudioObjectID],
        uuid: UUID
    ) -> CATapDescription {
        let uniqueIDs = ProcessObjectResolution.normalizedTapProcessIDs(processObjectIDs)
        let description = CATapDescription(stereoMixdownOfProcesses: uniqueIDs)
        description.uuid = uuid
        description.name = "ToneTap \(appName)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        return description
    }

    func startTap(
        for app: RunningAudioApp,
        processObjectIDs: [AudioObjectID],
        targetDevice: OutputAudioDevice,
        settings: AppAudioSettings
    ) throws {
        let uniqueIDs = ProcessObjectResolution.normalizedTapProcessIDs(processObjectIDs)
        guard !uniqueIDs.isEmpty else {
            let message = "No audio process objects available for \(app.displayName)."
            updateError(.appTap(app.bundleID), message)
            throw AudioTapFailure(message)
        }

        let tapUUID = UUID()
        let description = Self.makeProcessTapDescription(
            appName: app.displayName,
            processObjectIDs: uniqueIDs,
            uuid: tapUUID
        )

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            let message = describeTapError(status)
            updateError(.appTap(app.bundleID), message)
            throw AudioTapFailure(message)
        }
        var staged = StagedTeardown()
        staged.add { AudioHardwareDestroyProcessTap(tapID) }

        if let formatError = EQProcessor.tapFormatValidationError(for: tapID) {
            staged.rollback()
            updateError(.appTap(app.bundleID), formatError)
            throw AudioTapFailure(formatError)
        }

        let sampleRate = TapTargetResolver.effectiveSampleRate(targetDevice.sampleRate)
        let processor = EQProcessor(sampleRate: sampleRate)
        let initialConfiguration = processor.configure(
            bandsDB: settings.bandsDB,
            preampDB: settings.preampDB,
            highPassHz: settings.highPassHz,
            enabled: settings.eqEnabled,
            magicBoost: settings.magicBoost
        )
        guard initialConfiguration == .applied else {
            staged.rollback()
            let message = "EQ setup failed for \(app.displayName); tap was not started."
            updateError(.appTap(app.bundleID), message)
            throw AudioTapFailure(message)
        }
        applyAppTapGainAndBalance(
            to: processor,
            targetDeviceUID: targetDevice.uid,
            settings: settings
        )

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ToneTap Aggregate - \(app.displayName)",
            kAudioAggregateDeviceUIDKey: "com.tonetap.agg.\(tapUUID.uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: targetDevice.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: targetDevice.uid]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString
                ]
            ]
        ]

        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDescription as CFDictionary, &aggregateID)
        guard aggStatus == noErr else {
            staged.rollback()
            let message = "Aggregate device failed for \(app.displayName) (OSStatus \(aggStatus))."
            updateError(.appTap(app.bundleID), message)
            throw AudioTapFailure(message)
        }
        staged.add { AudioHardwareDestroyAggregateDevice(aggregateID) }

        var ioProcID: AudioDeviceIOProcID?
        let inputOffset = tapInputBufferOffset(for: aggregateID)
        let appIOBlock = Self.makeRealtimeIOBlock(
            processor: processor,
            inputBufferOffset: inputOffset
        )
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil, appIOBlock)
        guard procStatus == noErr, let validProcID = ioProcID else {
            staged.rollback()
            let message = "IOProc setup failed for \(app.displayName) (OSStatus \(procStatus))."
            updateError(.appTap(app.bundleID), message)
            throw AudioTapFailure(message)
        }
        staged.add { AudioDeviceDestroyIOProcID(aggregateID, validProcID) }

        let startStatus = AudioDeviceStart(aggregateID, validProcID)
        guard startStatus == noErr else {
            staged.rollback()
            let message = "Audio start failed for \(app.displayName) (OSStatus \(startStatus))."
            updateError(.appTap(app.bundleID), message)
            throw AudioTapFailure(message)
        }
        staged.commit()

        activeTaps[app.bundleID] = ActiveTapHandle(
            tapID: tapID,
            aggregateID: aggregateID,
            ioProcID: validProcID,
            processor: processor,
            targetDeviceUID: targetDevice.uid,
            targetProcessIDs: uniqueIDs,
            appliedSampleRate: sampleRate,
            appliedDSP: TapDSPConfiguration(settings: settings),
            appliedGainBalance: tapProcessorGain(
                targetDeviceUID: targetDevice.uid,
                settings: settings
            )
        )
        updateError(.appTap(app.bundleID), nil)
        activeTapCount = activeTaps.count + (globalTapHandle != nil ? 1 : 0)
        updateSampleRateObservers()
    }

    public func stopTap(for bundleID: String) {
        stopTap(for: bundleID, refreshGlobalExclusions: true)
        syncPollingState()
        updateSampleRateObservers()
    }

    func stopTap(for bundleID: String, refreshGlobalExclusions: Bool) {
        if let handle = activeTaps.removeValue(forKey: bundleID) {
            AudioDeviceStop(handle.aggregateID, handle.ioProcID)
            AudioDeviceDestroyIOProcID(handle.aggregateID, handle.ioProcID)
            AudioHardwareDestroyAggregateDevice(handle.aggregateID)
            AudioHardwareDestroyProcessTap(handle.tapID)
            activeTapCount = activeTaps.count + (globalTapHandle != nil ? 1 : 0)
            meterLevels.setLevel(0, for: bundleID)
        }
        updateError(.appTap(bundleID), nil)
        if refreshGlobalExclusions {
            refreshGlobalTapExclusionsIfNeeded()
        }
    }

    func describeTapError(_ status: OSStatus) -> String {
        if status == kAudioHardwareIllegalOperationError {
            return "System Audio Recording permission is required. Enable ToneTap in System Settings → Privacy & Security → System Audio Recording."
        }
        return "CoreAudio Process Tap failed (OSStatus \(status)). Make sure you launch ToneTap.app and grant System Audio Recording permission."
    }
}

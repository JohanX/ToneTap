import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Per-App Tap Lifecycle

extension AudioTapEngine {
    // MARK: - Per-App Tap Lifecycle

    func effectivePreamp(for s: AppAudioSettings) -> Float {
        s.preampDB + (s.magicBoost ? 2.5 : 0.0)
    }

    func reconcileTap(for app: RunningAudioApp) {
        let s = settings(for: app.bundleID)

        if s.isUnityPassThrough {
            stopTap(for: app.bundleID)
            return
        }

        let targetDevice: OutputAudioDevice? = {
            if s.preferredOutputUID != "default" {
                return outputDevices.first(where: { $0.uid == s.preferredOutputUID }) ?? defaultOutputDevice
            }
            return defaultOutputDevice
        }()

        guard let target = targetDevice else { return }

        let processObj = app.processObjectID != AudioObjectID(kAudioObjectUnknown)
            ? app.processObjectID
            : (translatePIDToProcessObject(app.pid) ?? AudioObjectID(kAudioObjectUnknown))

        guard processObj != AudioObjectID(kAudioObjectUnknown) else {
            return
        }

        if let existing = activeTaps[app.bundleID],
           existing.targetDeviceUID == target.uid,
           existing.targetProcessID == processObj {
            existing.processor.configure(
                bandsDB: s.bandsDB,
                preampDB: effectivePreamp(for: s),
                highPassHz: s.highPassHz,
                enabled: s.eqEnabled || s.magicBoost
            )
            existing.processor.setGain(s.muted ? 0.0 : s.volume)
            existing.processor.setBalance(s.stereoPan)
            return
        }

        stopTap(for: app.bundleID)
        do {
            try startTap(for: app, processObjectID: processObj, targetDevice: target, settings: s)
        } catch {
            logger.error("Tap start failed for \(app.bundleID): \(error.localizedDescription)")
        }
    }

    func startTap(
        for app: RunningAudioApp,
        processObjectID: AudioObjectID,
        targetDevice: OutputAudioDevice,
        settings: AppAudioSettings
    ) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        let tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "ToneTap \(app.displayName)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            lastError = describeTapError(status)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        let processor = EQProcessor(sampleRate: targetDevice.sampleRate > 0 ? targetDevice.sampleRate : 48_000)
        processor.configure(
            bandsDB: settings.bandsDB,
            preampDB: effectivePreamp(for: settings),
            highPassHz: settings.highPassHz,
            enabled: settings.eqEnabled || settings.magicBoost
        )
        processor.setGain(settings.muted ? 0.0 : settings.volume)
        processor.setBalance(settings.stereoPan)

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
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Aggregate device failed for \(app.displayName) (OSStatus \(aggStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }

        var ioProcID: AudioDeviceIOProcID?
        let appIOBlock = Self.makeRealtimeIOBlock(processor: processor)
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil, appIOBlock)
        guard procStatus == noErr, let validProcID = ioProcID else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "IOProc setup failed for \(app.displayName) (OSStatus \(procStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(procStatus))
        }

        let startStatus = AudioDeviceStart(aggregateID, validProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggregateID, validProcID)
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Audio start failed for \(app.displayName) (OSStatus \(startStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(startStatus))
        }

        activeTaps[app.bundleID] = ActiveTapHandle(
            tapID: tapID,
            aggregateID: aggregateID,
            ioProcID: validProcID,
            processor: processor,
            targetDeviceUID: targetDevice.uid,
            targetProcessID: processObjectID
        )
        lastError = nil
        activeTapCount = activeTaps.count + (globalTapHandle != nil ? 1 : 0)
    }

    public func stopTap(for bundleID: String) {
        if let handle = activeTaps.removeValue(forKey: bundleID) {
            AudioDeviceStop(handle.aggregateID, handle.ioProcID)
            AudioDeviceDestroyIOProcID(handle.aggregateID, handle.ioProcID)
            AudioHardwareDestroyAggregateDevice(handle.aggregateID)
            AudioHardwareDestroyProcessTap(handle.tapID)
            activeTapCount = activeTaps.count + (globalTapHandle != nil ? 1 : 0)
            appLevels[bundleID] = 0
        }
    }

    func describeTapError(_ status: OSStatus) -> String {
        if status == kAudioHardwareIllegalOperationError {
            return "System Audio Recording permission is required. Enable ToneTap in System Settings → Privacy & Security → System Audio Recording."
        }
        return "CoreAudio Process Tap failed (OSStatus \(status)). Make sure you launch ToneTap.app and grant System Audio Recording permission."
    }
}

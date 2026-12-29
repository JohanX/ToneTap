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
                self?.refreshDevices()
                self?.applyMasterOutputState()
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
                self?.refreshDevices()
                self?.syncMasterStateFromHardwareIfApplicable()
                self?.applyMasterOutputState()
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

    func startPollingPlayingState() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { break }
                self.refreshRunningApps()
                for app in self.runningApps where app.isPlayingAudio {
                    let s = self.settings(for: app.bundleID)
                    if !s.isUnityPassThrough && self.activeTaps[app.bundleID] == nil {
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

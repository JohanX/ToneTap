import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog


@MainActor
public final class AudioTapEngine: ObservableObject {
    let logger = Logger(subsystem: "com.tonetap.macos", category: "AudioTapEngine")
    let defaults = UserDefaults.standard
    let settingsKey = "tonetap.appSettings.v1"
    let customPresetsKey = "tonetap.customPresets.v1"
    let forceSoftwareKey = "tonetap.forceSoftwareByUID.v1"
    let masterStateKey = "tonetap.masterState.v1"

    struct ActiveTapHandle {
        let tapID: AudioObjectID
        let aggregateID: AudioObjectID
        let ioProcID: AudioDeviceIOProcID
        let processor: EQProcessor
        let targetDeviceUID: String
        let targetProcessID: AudioObjectID
    }

    var activeTaps: [String: ActiveTapHandle] = [:]
    var globalTapHandle: ActiveTapHandle?
    nonisolated(unsafe) var pollTask: Task<Void, Never>?
    nonisolated(unsafe) var meterTask: Task<Void, Never>?
    nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) var hardwareListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var processListListenerBlock: AudioObjectPropertyListenerBlock?

    @Published public internal(set) var outputDevices: [OutputAudioDevice] = []
    @Published public internal(set) var inputDevices: [InputAudioDevice] = []
    @Published public internal(set) var defaultOutputDevice: OutputAudioDevice?
    @Published public internal(set) var defaultInputDevice: InputAudioDevice?
    @Published public internal(set) var runningApps: [RunningAudioApp] = []
    @Published public internal(set) var appSettings: [String: AppAudioSettings] = [:]
    @Published public internal(set) var customPresets: [EQPreset] = []
    @Published public internal(set) var forceSoftwareByUID: [String: Bool] = [:]
    @Published public internal(set) var appLevels: [String: Float] = [:]

    @Published public var masterVolume: Float = 0.75
    @Published public var masterMuted: Bool = false
    @Published public var masterBalance: Float = 0.0 // -1.0 (L) ... +1.0 (R)
    @Published public var inputVolume: Float = 0.8
    @Published public var inputMuted: Bool = false
    @Published public internal(set) var softwareVolumeActive: Bool = false
    @Published public internal(set) var activeTapCount: Int = 0
    @Published public internal(set) var lastError: String?
    @Published public var showOnlyPlayingApps: Bool = false

    public var allPresets: [EQPreset] {
        BuiltInPresets.all + customPresets
    }

    public var builtInPresets: [EQPreset] {
        BuiltInPresets.all
    }

    public var displayedApps: [RunningAudioApp] {
        if showOnlyPlayingApps {
            return runningApps.filter { $0.isPlayingAudio || activeTaps[$0.bundleID] != nil }
        }
        return runningApps
    }

    public init() {
        loadPersistedState()
        refreshDevices()
        refreshRunningApps()
        syncMasterStateFromHardwareIfApplicable()
        syncInputStateFromHardware()
        installListeners()
        startPollingPlayingState()
        startMeteringLoop()
    }

    deinit {
        pollTask?.cancel()
        meterTask?.cancel()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        if let block = hardwareListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObj, &addr, DispatchQueue.main, block)
        }
        if let block = defaultOutputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObj, &addr, DispatchQueue.main, block)
        }
        if let block = defaultInputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObj, &addr, DispatchQueue.main, block)
        }
        if let block = processListListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObj, &addr, DispatchQueue.main, block)
        }
    }

    public func shutdownAllTaps() {
        pollTask?.cancel()
        meterTask?.cancel()
        for bundleID in Array(activeTaps.keys) {
            stopTap(for: bundleID)
        }
        stopGlobalSoftwareTap()
    }

    public func isAppTapped(_ bundleID: String) -> Bool {
        activeTaps[bundleID] != nil
    }
}

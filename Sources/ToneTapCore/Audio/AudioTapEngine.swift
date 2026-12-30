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
        let targetProcessIDs: [AudioObjectID]
    }

    var activeTaps: [String: ActiveTapHandle] = [:]
    var globalTapHandle: ActiveTapHandle?
    var globalTapExcludedProcessIDs: Set<AudioObjectID> = []
    nonisolated(unsafe) var pollTask: Task<Void, Never>?
    nonisolated(unsafe) var meterTask: Task<Void, Never>?
    nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) var hardwareListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var processListListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var hardwareOutputListenerBlocks: [HardwareOutputListenerKey: AudioObjectPropertyListenerBlock] = [:]
    var hardwareObservationPlanner = HardwareOutputObservationPlanner()
    var hardwareEchoSuppressor = HardwareOutputEchoSuppressor()
    var selectedHardwareVolumeMechanism: HardwareVolumeMechanism?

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
    @Published public internal(set) var volumeKeyControlActive: Bool = false
    @Published public internal(set) var volumeKeyPermissionRequired: Bool = false
    @Published public internal(set) var activeTapCount: Int = 0
    @Published public internal(set) var lastError: String?
    @Published public var showOnlyPlayingApps: Bool = false

    lazy var masterOutputController: MasterOutputController = MasterOutputController(
        startTap: { [weak self] device in
            guard let self else { throw AudioTapFailure("Audio engine is unavailable.") }
            try self.startGlobalSoftwareVolumeTap(targetDevice: device)
        },
        stopTap: { [weak self] in
            self?.stopGlobalSoftwareTap()
        },
        updateTapParameters: { [weak self] gain, balance in
            self?.globalTapHandle?.processor.setGain(gain)
            self?.globalTapHandle?.processor.setBalance(balance)
        },
        runningTapDeviceUID: { [weak self] in
            self?.globalTapHandle?.targetDeviceUID
        },
        writeHardwareState: { [weak self] state, device in
            self?.writeHardwareOutputState(state, to: device) ?? false
        }
    )

    lazy var persistenceScheduler: DebouncedPersister = DebouncedPersister { [weak self] in
        self?.persistState()
    }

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
        // Apply persisted master state before installing listeners so the global
        // software-volume tap is created/started on launch when required and its
        // failure is reflected truthfully in published state.
        applyMasterOutputState()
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
        for (key, block) in hardwareOutputListenerBlocks {
            var addr = AudioObjectPropertyAddress(
                mSelector: key.selector,
                mScope: key.scope,
                mElement: key.element
            )
            AudioObjectRemovePropertyListenerBlock(key.deviceObjectID, &addr, DispatchQueue.main, block)
        }
    }

    public func shutdownAllTaps() {
        pollTask?.cancel()
        meterTask?.cancel()
        for bundleID in Array(activeTaps.keys) {
            stopTap(for: bundleID, refreshGlobalExclusions: false)
        }
        stopGlobalSoftwareTap()
        flushPendingPersistence()
    }

    public func isAppTapped(_ bundleID: String) -> Bool {
        activeTaps[bundleID] != nil
    }

    /// Updated by the app's media-key monitor so the UI can report whether
    /// hardware volume keys currently drive ToneTap's software volume.
    public func setVolumeKeyControlStatus(active: Bool, permissionRequired: Bool) {
        if volumeKeyControlActive != active {
            volumeKeyControlActive = active
        }
        if volumeKeyPermissionRequired != permissionRequired {
            volumeKeyPermissionRequired = permissionRequired
        }
    }
}

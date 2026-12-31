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

    lazy var persistenceStore: EnginePersistenceStore = {
        let defaults = self.defaults
        let logger = self.logger
        return EnginePersistenceStore(
            read: { defaults.data(forKey: $0) },
            write: { defaults.set($1, forKey: $0) },
            log: { logger.error("\($0, privacy: .public)") }
        )
    }()

    struct ActiveTapHandle {
        let tapID: AudioObjectID
        let aggregateID: AudioObjectID
        let ioProcID: AudioDeviceIOProcID
        let processor: EQProcessor
        let targetDeviceUID: String
        let targetProcessIDs: [AudioObjectID]
        let appliedSampleRate: Double
        var appliedDSP: TapDSPConfiguration? = nil
        var appliedGainBalance: TapProcessorGain? = nil
    }

    struct CachedAppPresentation {
        let pid: pid_t
        let displayName: String
        let icon: NSImage?
    }

    struct CachedProcessOwner {
        let pid: pid_t
        let sourceBundleID: String?
        let ownerBundleID: String
        let fallbackPid: pid_t
        let fallbackDisplayName: String
        let fallbackIcon: NSImage?
    }

    struct CachedAudioProcessMetadata {
        let pid: pid_t
        let bundleID: String?
    }

    enum RefreshKind: Hashable {
        case deviceList
        case defaultOutput
        case defaultInput
        case runningApps
    }

    /// Row-scoped meter updates are intentionally not part of the engine's
    /// `@Published` surface so 11 Hz level changes never redraw unrelated views.
    public let meterLevels = MeterLevelsModel()

    var activeTaps: [String: ActiveTapHandle] = [:]
    var liveAudioProcessPIDs: [AudioObjectID: pid_t] = [:]
    var globalTapHandle: ActiveTapHandle?
    var globalTapExcludedProcessIDs: Set<AudioObjectID> = []
    var ownProcessObjectID: AudioObjectID?
    var appPresentationCache: [String: CachedAppPresentation] = [:]
    var processOwnerCache: [AudioObjectID: CachedProcessOwner] = [:]
    var processOwnerCacheSignature: ProcessOwnerCacheSignature?
    var audioProcessMetadataCache: [AudioObjectID: CachedAudioProcessMetadata] = [:]
    var isMeteringActive = false
    var isShuttingDown = false
    var pendingRefreshKinds: Set<RefreshKind> = []
    nonisolated(unsafe) var pollTask: Task<Void, Never>?
    nonisolated(unsafe) var meterTask: Task<Void, Never>?
    nonisolated(unsafe) var refreshCoalesceTask: Task<Void, Never>?
    nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) var hardwareListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var processListListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) var hardwareOutputListenerBlocks: [HardwareOutputListenerKey: AudioObjectPropertyListenerBlock] = [:]
    nonisolated(unsafe) var sampleRateListenerBlocks: [SampleRateObserverKey: AudioObjectPropertyListenerBlock] = [:]
    var hardwareObservationPlanner = HardwareOutputObservationPlanner()
    var sampleRateObservationPlanner = SampleRateObservationPlanner()
    var hardwareEchoSuppressor = HardwareOutputEchoSuppressor()
    var selectedHardwareVolumeMechanism: HardwareVolumeMechanism?
    var globalTapRetryAttempts = 0
    var nextGlobalTapRetryDate: Date?
    var errorStore = EngineErrorStore()
    var persistenceTracker = PersistenceSnapshotTracker()

    func updateError(_ source: EngineErrorStore.Source, _ message: String?) {
        errorStore.set(message, for: source)
        let next = errorStore.current
        if lastError != next {
            lastError = next
        }
    }

    @Published public internal(set) var outputDevices: [OutputAudioDevice] = []
    @Published public internal(set) var inputDevices: [InputAudioDevice] = []
    @Published public internal(set) var defaultOutputDevice: OutputAudioDevice?
    @Published public internal(set) var defaultInputDevice: InputAudioDevice?
    @Published public internal(set) var runningApps: [RunningAudioApp] = []
    @Published public internal(set) var appSettings: [String: AppAudioSettings] = [:]
    @Published public internal(set) var customPresets: [EQPreset] = []
    @Published public internal(set) var forceSoftwareByUID: [String: Bool] = [:]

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
        syncPollingState()
    }

    deinit {
        pollTask?.cancel()
        meterTask?.cancel()
        refreshCoalesceTask?.cancel()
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
        for (key, block) in sampleRateListenerBlocks {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(key.deviceObjectID, &addr, DispatchQueue.main, block)
        }
    }

    public func shutdownAllTaps() {
        isShuttingDown = true
        pollTask?.cancel()
        pollTask = nil
        meterTask?.cancel()
        meterTask = nil
        refreshCoalesceTask?.cancel()
        refreshCoalesceTask = nil
        pendingRefreshKinds.removeAll()
        meterLevels.clear()
        for bundleID in Array(activeTaps.keys) {
            stopTap(for: bundleID, refreshGlobalExclusions: false)
        }
        stopGlobalSoftwareTap()
        flushPendingPersistence()
    }

    public func isAppTapped(_ bundleID: String) -> Bool {
        activeTaps[bundleID] != nil
    }

    /// Starts live peak metering only while the ToneTap UI is visible. Metering
    /// warms up immediately on open and stops completely when both panels hide.
    public func setMeteringActive(_ active: Bool) {
        guard isMeteringActive != active else { return }
        isMeteringActive = active
        if active {
            for handle in activeTaps.values {
                handle.processor.resetPeakLevel()
            }
            startMeteringLoop()
        } else {
            meterTask?.cancel()
            meterTask = nil
            meterLevels.clear()
        }
        syncPollingState()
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

import type { AudioAppChannel, AudioDevice, EqPreset } from '../types/audio';

export interface SwiftSourceFile {
  filename: string;
  path: string;
  language: 'swift' | 'markdown' | 'bash';
  summary: string;
  content: string;
}

function escapeSwiftString(value: string): string {
  return value.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
}

export function generateSwiftPackageFiles(
  _apps: AudioAppChannel[],
  _devices: AudioDevice[],
  presets: EqPreset[],
): SwiftSourceFile[] {
  const customPresets = presets.filter((p) => p.category === 'custom');

  const exportedPresets = presets
    .map(
      (p) =>
        `        EQPreset(id: "${escapeSwiftString(p.id)}", name: "${escapeSwiftString(p.name)}", preampDB: ${p.preampDb.toFixed(1)}, bandsDB: [${p.bands.map((b) => b.toFixed(1)).join(', ')}], isCustom: ${p.category === 'custom'})`,
    )
    .join(',\n');

  const packageSwift = `// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ToneTap",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "ToneTap", targets: ["ToneTap"])
    ],
    targets: [
        .executableTarget(
            name: "ToneTap",
            path: "Sources/ToneTap",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
`;

  const audioTapEngine = `import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import OSLog

// MARK: - Core Models

public struct OutputAudioDevice: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public let objectID: AudioObjectID
    public let uid: String
    public let name: String
    public let transport: String
    public let sampleRate: Double
    public let outputChannels: Int
    public let hasHardwareVolume: Bool
    public let isDefault: Bool
}

public struct RunningAudioApp: Identifiable {
    public var id: String { bundleID }
    public let bundleID: String
    public let pid: pid_t
    public let displayName: String
    public let icon: NSImage?
    public let processObjectID: AudioObjectID
    public var isPlayingAudio: Bool
}

public struct AppAudioSettings: Codable, Equatable, Sendable {
    public var volume: Float
    public var muted: Bool
    public var preferredOutputUID: String // "default" follows System Default
    public var eqPresetID: String
    public var eqEnabled: Bool
    public var preampDB: Float
    public var bandsDB: [Float]
    public var highPassHz: Float
    public var stereoPan: Float
    public var overdriveEnabled: Bool

    public static let standard = AppAudioSettings(
        volume: 1.0,
        muted: false,
        preferredOutputUID: "default",
        eqPresetID: "flat",
        eqEnabled: true,
        preampDB: 0.0,
        bandsDB: Array(repeating: 0.0, count: 10),
        highPassHz: 20.0,
        stereoPan: 0.0,
        overdriveEnabled: false
    )

    public var isUnityPassThrough: Bool {
        let eqFlat = !eqEnabled || (
            abs(preampDB) < 0.05 &&
            highPassHz <= 20.5 &&
            bandsDB.allSatisfy { abs($0) < 0.05 }
        )
        return !muted &&
            abs(volume - 1.0) < 0.01 &&
            preferredOutputUID == "default" &&
            eqFlat &&
            abs(stereoPan) < 0.01
    }
}

public struct EQPreset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let preampDB: Float
    public let bandsDB: [Float]
    public var isCustom: Bool = false
}

// MARK: - Live CoreAudio Process Tap Engine (macOS 26+)

/// Discovers real running applications and real connected CoreAudio output devices,
/// and applies per-app volume, routing, 10-band EQ, pan, and external-interface
/// software volume/balance using CoreAudio Process Taps (no kernel extension).
@MainActor
public final class AudioTapEngine: ObservableObject {
    private let logger = Logger(subsystem: "com.tonetap.macos", category: "AudioTapEngine")
    private let defaults = UserDefaults.standard
    private let settingsKey = "tonetap.appSettings.v1"
    private let customPresetsKey = "tonetap.customPresets.v1"
    private let forceSoftwareKey = "tonetap.forceSoftwareByUID.v1"
    private let masterStateKey = "tonetap.masterState.v1"

    // Real-time tap state per bundleID
    private struct ActiveTapHandle {
        let tapID: AudioObjectID
        let aggregateID: AudioObjectID
        let ioProcID: AudioDeviceIOProcID
        let processor: EQProcessor
        let targetDeviceUID: String
        let targetProcessID: AudioObjectID
    }

    private var activeTaps: [String: ActiveTapHandle] = [:]
    private var globalTapHandle: ActiveTapHandle?
    nonisolated(unsafe) private var pollTask: Task<Void, Never>?
    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var hardwareListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var processListListenerBlock: AudioObjectPropertyListenerBlock?

    @Published public private(set) var outputDevices: [OutputAudioDevice] = []
    @Published public private(set) var defaultOutputDevice: OutputAudioDevice?
    @Published public private(set) var runningApps: [RunningAudioApp] = []
    @Published public private(set) var appSettings: [String: AppAudioSettings] = [:]
    @Published public private(set) var customPresets: [EQPreset] = []
    @Published public private(set) var forceSoftwareByUID: [String: Bool] = [:]

    @Published public var masterVolume: Float = 0.75
    @Published public var masterMuted: Bool = false
    @Published public var masterBalance: Float = 0.0 // -1.0 (L) ... +1.0 (R)
    @Published public private(set) var softwareVolumeActive: Bool = false
    @Published public private(set) var activeTapCount: Int = 0
    @Published public private(set) var lastError: String?
    @Published public var showOnlyPlayingApps: Bool = false

    public var allPresets: [EQPreset] {
        SeedConfiguration.builtInPresets + customPresets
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
        installListeners()
        startPollingPlayingState()
    }

    deinit {
        pollTask?.cancel()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        // Best-effort cleanup of CoreAudio listeners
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
        for bundleID in Array(activeTaps.keys) {
            stopTap(for: bundleID)
        }
        stopGlobalSoftwareTap()
    }

    // MARK: - Device & App Discovery

    public func refreshDevices() {
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObj, &devicesAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.stride
        var deviceIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObj, &devicesAddr, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return
        }

        let defaultID = getDefaultOutputDeviceID()
        var discovered: [OutputAudioDevice] = []

        for devID in deviceIDs {
            let outChannels = getOutputChannelCount(devID)
            guard outChannels > 0 else { continue }
            guard let uid = getStringProperty(devID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("com.tonetap.agg.") else { continue }
            let name = getStringProperty(devID, selector: kAudioDevicePropertyDeviceNameCFString) ?? uid
            if name.hasPrefix("ToneTap Aggregate") || name.hasPrefix("ToneTap Software Volume") {
                continue
            }
            let transport = getTransportLabel(devID)
            let sampleRate = getNominalSampleRate(devID)
            let hasHWVol = deviceSupportsHardwareVolume(devID)

            discovered.append(OutputAudioDevice(
                objectID: devID,
                uid: uid,
                name: name,
                transport: transport,
                sampleRate: sampleRate,
                outputChannels: outChannels,
                hasHardwareVolume: hasHWVol,
                isDefault: devID == defaultID
            ))
        }

        discovered.sort {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        outputDevices = discovered
        defaultOutputDevice = discovered.first(where: { $0.isDefault }) ?? discovered.first
        updateSoftwareVolumeMode()
    }

    public func refreshRunningApps() {
        let myPID = getpid()
        let audioProcesses = queryAudioProcessObjects()

        var audioByPID: [pid_t: (objectID: AudioObjectID, bundleID: String?, isPlaying: Bool)] = [:]
        var audioByBundle: [String: (objectID: AudioObjectID, pid: pid_t, isPlaying: Bool)] = [:]

        for proc in audioProcesses {
            guard proc.pid != myPID else { continue }
            audioByPID[proc.pid] = (proc.objectID, proc.bundleID, proc.isPlaying)
            if let bid = proc.bundleID, !bid.isEmpty {
                let existing = audioByBundle[bid]
                if existing == nil || (proc.isPlaying && !(existing?.isPlaying ?? false)) {
                    audioByBundle[bid] = (proc.objectID, proc.pid, proc.isPlaying)
                }
            }
        }

        var byBundle: [String: RunningAudioApp] = [:]

        // 1. Include all regular GUI apps currently running on macOS
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != myPID,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != Bundle.main.bundleIdentifier else {
                continue
            }

            let pidMatch = audioByPID[app.processIdentifier]
            let bundleMatch = audioByBundle[bundleID]
            let processObjectID = pidMatch?.objectID ?? bundleMatch?.objectID ?? translatePIDToProcessObject(app.processIdentifier) ?? AudioObjectID(kAudioObjectUnknown)
            let isPlaying = (pidMatch?.isPlaying ?? false) || (bundleMatch?.isPlaying ?? false)

            byBundle[bundleID] = RunningAudioApp(
                bundleID: bundleID,
                pid: app.processIdentifier,
                displayName: app.localizedName ?? bundleID,
                icon: app.icon,
                processObjectID: processObjectID,
                isPlayingAudio: isPlaying
            )
        }

        // 2. Also include any non-GUI audio helper process currently outputting audio whose parent app isn't listed yet
        for proc in audioProcesses where proc.isPlaying && proc.pid != myPID {
            guard let bundleID = proc.bundleID, !bundleID.isEmpty, byBundle[bundleID] == nil else { continue }
            let running = NSRunningApplication(processIdentifier: proc.pid)
            byBundle[bundleID] = RunningAudioApp(
                bundleID: bundleID,
                pid: proc.pid,
                displayName: running?.localizedName ?? bundleID.components(separatedBy: ".").last ?? bundleID,
                icon: running?.icon,
                processObjectID: proc.objectID,
                isPlayingAudio: true
            )
        }

        let sorted = byBundle.values.sorted {
            if $0.isPlayingAudio != $1.isPlayingAudio { return $0.isPlayingAudio }
            let aTapped = activeTaps[$0.bundleID] != nil
            let bTapped = activeTaps[$1.bundleID] != nil
            if aTapped != bTapped { return aTapped }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }

        runningApps = sorted

        // Clean up taps for apps that quit
        let liveBundleIDs = Set(sorted.map(\.bundleID))
        for bundleID in Array(activeTaps.keys) where !liveBundleIDs.contains(bundleID) {
            stopTap(for: bundleID)
        }
    }

    // MARK: - System Output Volume, Balance & External USB Software Volume

    /// Checks whether a device exposes *settable* hardware volume control.
    /// Class-compliant USB interfaces like M-Audio AIR 192|4 return false.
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
            lastError = "Failed to switch output device (OSStatus \\(status))"
        } else {
            lastError = nil
            refreshDevices()
            syncMasterStateFromHardwareIfApplicable()
            // Restart any apps following "default"
            for app in runningApps where settings(for: app.bundleID).preferredOutputUID == "default" {
                if activeTaps[app.bundleID] != nil {
                    reconcileTap(for: app)
                }
            }
            applyMasterOutputState()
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

    private func updateSoftwareVolumeMode() {
        guard let device = defaultOutputDevice else {
            softwareVolumeActive = false
            return
        }
        let forced = isSoftwareVolumeForced(for: device)
        softwareVolumeActive = forced || !device.hasHardwareVolume || abs(masterBalance) >= 0.01
    }

    private func syncMasterStateFromHardwareIfApplicable() {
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

    private func applyMasterOutputState() {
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
            // Software volume & L/R balance path for M-Audio AIR 192|4 and other external USB interfaces
            if globalTapHandle == nil || globalTapHandle?.targetDeviceUID != device.uid {
                stopGlobalSoftwareTap()
                do {
                    try startGlobalSoftwareVolumeTap(targetDevice: device)
                } catch {
                    logger.error("Global software volume tap failed: \\(error.localizedDescription)")
                }
            }
            globalTapHandle?.processor.setGain(masterMuted ? 0.0 : masterVolume)
            globalTapHandle?.processor.setBalance(masterBalance)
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
            kAudioAggregateDeviceUIDKey: "com.tonetap.agg.software-volume.\\(tapUUID.uuidString)",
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
            lastError = "Aggregate device creation failed (OSStatus \\(aggStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }

        var procID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { _, inData, _, outData, _ in
            processor.process(input: inData, output: outData)
        }
        guard procStatus == noErr, let validProcID = procID else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Audio IOProc setup failed (OSStatus \\(procStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(procStatus))
        }

        let startStatus = AudioDeviceStart(aggID, validProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggID, validProcID)
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Audio device start failed (OSStatus \\(startStatus))."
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

    private func stopGlobalSoftwareTap() {
        if let handle = globalTapHandle {
            AudioDeviceStop(handle.aggregateID, handle.ioProcID)
            AudioDeviceDestroyIOProcID(handle.aggregateID, handle.ioProcID)
            AudioHardwareDestroyAggregateDevice(handle.aggregateID)
            AudioHardwareDestroyProcessTap(handle.tapID)
            globalTapHandle = nil
            activeTapCount = activeTaps.count
        }
    }

    // MARK: - Per-App Settings, Routing & EQ

    public func settings(for bundleID: String) -> AppAudioSettings {
        appSettings[bundleID] ?? .standard
    }

    public func deviceDisplayName(for outputUID: String) -> String {
        if outputUID == "default" {
            return "Default"
        }
        return outputDevices.first(where: { $0.uid == outputUID })?.name ?? "Disconnected Device"
    }

    public func presetDisplayName(for presetID: String) -> String {
        if let preset = allPresets.first(where: { $0.id == presetID }) {
            return preset.name
        }
        return "Custom"
    }

    public func updateSettings(for bundleID: String, mutate: (inout AppAudioSettings) -> Void) {
        var current = settings(for: bundleID)
        mutate(&current)
        appSettings[bundleID] = current
        persistState()

        if let app = runningApps.first(where: { $0.bundleID == bundleID }) {
            reconcileTap(for: app)
        }
    }

    public func updateVolume(for app: RunningAudioApp, gain: Float) {
        updateSettings(for: app.bundleID) { s in
            let maxGain: Float = s.overdriveEnabled ? 4.0 : 2.0
            s.volume = max(0.0, min(maxGain, gain))
            if s.volume > 0 && s.muted { s.muted = false }
        }
    }

    public func toggleMute(for app: RunningAudioApp) {
        updateSettings(for: app.bundleID) { s in
            s.muted.toggle()
        }
    }

    public func routeApp(_ app: RunningAudioApp, toDeviceUID deviceUID: String) {
        updateSettings(for: app.bundleID) { s in
            s.preferredOutputUID = deviceUID
        }
    }

    public func applyPreset(_ preset: EQPreset, to app: RunningAudioApp) {
        updateSettings(for: app.bundleID) { s in
            s.eqPresetID = preset.id
            s.eqEnabled = true
            s.preampDB = preset.preampDB
            s.bandsDB = preset.bandsDB
        }
    }

    public func resetAppEQ(_ app: RunningAudioApp) {
        updateSettings(for: app.bundleID) { s in
            s.eqPresetID = "flat"
            s.preampDB = 0
            s.bandsDB = Array(repeating: 0, count: 10)
            s.highPassHz = 20
        }
    }

    public func saveCustomPreset(name: String, from app: RunningAudioApp) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Enter a preset name." }
        guard trimmed.count <= 32 else { return "Keep the name under 32 characters." }
        if allPresets.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "A preset with that name already exists."
        }
        let s = settings(for: app.bundleID)
        let slug = trimmed.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let preset = EQPreset(
            id: "custom-\\(slug)-\\(Int(Date().timeIntervalSince1970))",
            name: trimmed,
            preampDB: s.preampDB,
            bandsDB: s.bandsDB,
            isCustom: true
        )
        customPresets.append(preset)
        updateSettings(for: app.bundleID) { $0.eqPresetID = preset.id }
        persistState()
        return nil
    }

    public func deleteCustomPreset(id: String) {
        customPresets.removeAll { $0.id == id }
        for (bundleID, var s) in appSettings where s.eqPresetID == id {
            s.eqPresetID = "custom-modified"
            appSettings[bundleID] = s
        }
        persistState()
    }

    // MARK: - Per-App Tap Lifecycle

    private func reconcileTap(for app: RunningAudioApp) {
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
            // App has not initialized an audio object yet — it will be picked up by the process list listener
            return
        }

        if let existing = activeTaps[app.bundleID],
           existing.targetDeviceUID == target.uid,
           existing.targetProcessID == processObj {
            // Update parameters lock-free in-place
            existing.processor.configure(
                bandsDB: s.bandsDB,
                preampDB: s.preampDB,
                highPassHz: s.highPassHz,
                enabled: s.eqEnabled
            )
            existing.processor.setGain(s.muted ? 0.0 : s.volume)
            existing.processor.setBalance(s.stereoPan)
            return
        }

        stopTap(for: app.bundleID)
        do {
            try startTap(for: app, processObjectID: processObj, targetDevice: target, settings: s)
        } catch {
            logger.error("Tap start failed for \\(app.bundleID): \\(error.localizedDescription)")
        }
    }

    private func startTap(
        for app: RunningAudioApp,
        processObjectID: AudioObjectID,
        targetDevice: OutputAudioDevice,
        settings: AppAudioSettings
    ) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        let tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "ToneTap \\(app.displayName)"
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
            preampDB: settings.preampDB,
            highPassHz: settings.highPassHz,
            enabled: settings.eqEnabled
        )
        processor.setGain(settings.muted ? 0.0 : settings.volume)
        processor.setBalance(settings.stereoPan)

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ToneTap Aggregate - \\(app.displayName)",
            kAudioAggregateDeviceUIDKey: "com.tonetap.agg.\\(tapUUID.uuidString)",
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
            lastError = "Aggregate device failed for \\(app.displayName) (OSStatus \\(aggStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }

        var ioProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, inInputData, _, outOutputData, _ in
            processor.process(input: inInputData, output: outOutputData)
        }
        guard procStatus == noErr, let validProcID = ioProcID else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "IOProc setup failed for \\(app.displayName) (OSStatus \\(procStatus))."
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(procStatus))
        }

        let startStatus = AudioDeviceStart(aggregateID, validProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggregateID, validProcID)
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            lastError = "Audio start failed for \\(app.displayName) (OSStatus \\(startStatus))."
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
        }
    }

    private func describeTapError(_ status: OSStatus) -> String {
        if status == kAudioHardwareIllegalOperationError {
            return "System Audio Recording permission is required. Package via build-app.sh and enable ToneTap in System Settings → Privacy & Security → System Audio Recording."
        }
        return "CoreAudio Process Tap failed (OSStatus \\(status)). Make sure you run ToneTap.app (via bash build-app.sh) and grant System Audio Recording permission."
    }

    // MARK: - Listeners & Polling

    private func installListeners() {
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

        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshDevices()
                self?.syncMasterStateFromHardwareIfApplicable()
                self?.applyMasterOutputState()
            }
        }
        defaultOutputListenerBlock = defBlock
        AudioObjectAddPropertyListenerBlock(systemObj, &defAddr, DispatchQueue.main, defBlock)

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

    private func startPollingPlayingState() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { break }
                self.refreshRunningApps()
                // Activate saved non-unity taps automatically once an app starts playing
                for app in self.runningApps where app.isPlayingAudio {
                    let s = self.settings(for: app.bundleID)
                    if !s.isUnityPassThrough && self.activeTaps[app.bundleID] == nil {
                        self.reconcileTap(for: app)
                    }
                }
            }
        }
    }

    // MARK: - CoreAudio Property Helpers

    private func queryAudioProcessObjects() -> [(objectID: AudioObjectID, pid: pid_t, bundleID: String?, isPlaying: Bool)] {
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObj, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.stride
        var list = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(systemObj, &address, 0, nil, &dataSize, &list) == noErr else {
            return []
        }

        return list.compactMap { objectID in
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let pidOK = AudioObjectGetPropertyData(objectID, &pidAddr, 0, nil, &pidSize, &pid) == noErr
            guard pidOK, pid > 0 else { return nil }

            let bundleID = getStringProperty(objectID, selector: kAudioProcessPropertyBundleID)
            var isRunningOut: UInt32 = 0
            var outSize = UInt32(MemoryLayout<UInt32>.size)
            var outAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let isPlaying = AudioObjectGetPropertyData(objectID, &outAddr, 0, nil, &outSize, &isRunningOut) == noErr && isRunningOut != 0
            return (objectID, pid, bundleID, isPlaying)
        }
    }

    private func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var mutablePID = pid
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var processObjectID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let qualifierSize = UInt32(MemoryLayout<pid_t>.size)
        let status = withUnsafeMutablePointer(to: &mutablePID) { ptr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                qualifierSize,
                ptr,
                &dataSize,
                &processObjectID
            )
        }
        guard status == noErr, processObjectID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return processObjectID
    }

    private func getDefaultOutputDeviceID() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    private func getStringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var unmanagedRef: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &unmanagedRef)
        guard status == noErr, let ref = unmanagedRef else { return nil }
        return ref.takeRetainedValue() as String
    }

    private func getOutputChannelCount(_ deviceID: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return 0 }
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawBuffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else { return 0 }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawBuffer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private func getNominalSampleRate(_ deviceID: AudioObjectID) -> Double {
        var rate: Float64 = 48_000
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return rate
    }

    private func getTransportLabel(_ deviceID: AudioObjectID) -> String {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return "Audio"
        }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "Built-in"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeThunderbolt: return "Thunderbolt"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        case kAudioDeviceTransportTypeAggregate: return "Aggregate"
        default: return "Audio"
        }
    }

    // MARK: - Persistence

    private struct PersistedMasterState: Codable {
        let volume: Float
        let muted: Bool
        let balance: Float
    }

    private func persistState() {
        if let data = try? JSONEncoder().encode(appSettings) {
            defaults.set(data, forKey: settingsKey)
        }
        if let data = try? JSONEncoder().encode(customPresets) {
            defaults.set(data, forKey: customPresetsKey)
        }
        if let data = try? JSONEncoder().encode(forceSoftwareByUID) {
            defaults.set(data, forKey: forceSoftwareKey)
        }
        let master = PersistedMasterState(volume: masterVolume, muted: masterMuted, balance: masterBalance)
        if let data = try? JSONEncoder().encode(master) {
            defaults.set(data, forKey: masterStateKey)
        }
    }

    private func loadPersistedState() {
        if let data = defaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode([String: AppAudioSettings].self, from: data) {
            appSettings = decoded
        }
        if let data = defaults.data(forKey: customPresetsKey),
           let decoded = try? JSONDecoder().decode([EQPreset].self, from: data) {
            customPresets = decoded
        }
        if let data = defaults.data(forKey: forceSoftwareKey),
           let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) {
            forceSoftwareByUID = decoded
        }
        if let data = defaults.data(forKey: masterStateKey),
           let decoded = try? JSONDecoder().decode(PersistedMasterState.self, from: data) {
            masterVolume = decoded.volume
            masterMuted = decoded.muted
            masterBalance = decoded.balance
        }
    }
}
`;

  const eqProcessor = `import Accelerate
import CoreAudio
import Foundation
import os

/// Real-time safe 10-band biquad peaking equalizer + high-pass filter using Accelerate/vDSP.
/// Supports both interleaved stereo and non-interleaved stereo/mono CoreAudio buffers,
/// separate preamp gain, overdrive (up to +12 dB / 400%), L/R balance attenuation,
/// and soft-knee tanh limiting.
public final class EQProcessor: @unchecked Sendable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let sampleRate: Double
    private let qFactor: Double = 1.414
    private let lock: UnsafeMutablePointer<os_unfair_lock_s>

    private var linearGain: Float = 1.0
    private var preampGain: Float = 1.0
    private var balance: Float = 0.0 // -1.0 (L) ... +1.0 (R)
    private var eqEnabled: Bool = true
    private var hpfEnabled: Bool = false

    private var setupsL: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
    private var setupsR: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
    private var hpfSetupL: vDSP_biquad_Setup?
    private var hpfSetupR: vDSP_biquad_Setup?

    private var delayL: [[Float]] = Array(repeating: [Float](repeating: 0, count: 4), count: 10)
    private var delayR: [[Float]] = Array(repeating: [Float](repeating: 0, count: 4), count: 10)
    private var hpfDelayL: [Float] = [Float](repeating: 0, count: 4)
    private var hpfDelayR: [Float] = [Float](repeating: 0, count: 4)

    public init(sampleRate: Double) {
        self.sampleRate = max(8_000, sampleRate)
        self.lock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        self.lock.initialize(to: os_unfair_lock_s())
        configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 0, highPassHz: 20, enabled: true)
    }

    deinit {
        for s in setupsL { if let s { vDSP_biquad_DestroySetup(s) } }
        for s in setupsR { if let s { vDSP_biquad_DestroySetup(s) } }
        if let hpfSetupL { vDSP_biquad_DestroySetup(hpfSetupL) }
        if let hpfSetupR { vDSP_biquad_DestroySetup(hpfSetupR) }
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    public func setGain(_ gain: Float) {
        os_unfair_lock_lock(lock)
        linearGain = max(0.0, min(4.0, gain))
        os_unfair_lock_unlock(lock)
    }

    public func setBalance(_ newBalance: Float) {
        os_unfair_lock_lock(lock)
        balance = max(-1.0, min(1.0, newBalance))
        os_unfair_lock_unlock(lock)
    }

    public func configure(bandsDB: [Float], preampDB: Float, highPassHz: Float = 20, enabled: Bool) {
        let clampedPreamp = max(-12.0, min(12.0, preampDB))
        let newPreampGain = Float(pow(10.0, Double(clampedPreamp) / 20.0))

        var newSetupsL: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
        var newSetupsR: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
        for idx in 0..<Self.frequencies.count {
            let db = idx < bandsDB.count ? Double(max(-12.0, min(12.0, bandsDB[idx]))) : 0.0
            let coeffs = Self.peakingCoefficients(
                sampleRate: sampleRate,
                freq: Self.frequencies[idx],
                gainDB: db,
                q: qFactor
            )
            newSetupsL[idx] = vDSP_biquad_CreateSetup(coeffs, 1)
            newSetupsR[idx] = vDSP_biquad_CreateSetup(coeffs, 1)
        }

        let useHPF = highPassHz > 20.5
        let newHPFL: vDSP_biquad_Setup?
        let newHPFR: vDSP_biquad_Setup?
        if useHPF {
            let hpfCoeffs = Self.highPassCoefficients(sampleRate: sampleRate, freq: Double(highPassHz), q: 0.7071)
            newHPFL = vDSP_biquad_CreateSetup(hpfCoeffs, 1)
            newHPFR = vDSP_biquad_CreateSetup(hpfCoeffs, 1)
        } else {
            newHPFL = nil
            newHPFR = nil
        }

        os_unfair_lock_lock(lock)
        let oldL = setupsL
        let oldR = setupsR
        let oldHPFL = hpfSetupL
        let oldHPFR = hpfSetupR
        setupsL = newSetupsL
        setupsR = newSetupsR
        hpfSetupL = newHPFL
        hpfSetupR = newHPFR
        preampGain = newPreampGain
        eqEnabled = enabled
        hpfEnabled = useHPF
        os_unfair_lock_unlock(lock)

        for s in oldL { if let s { vDSP_biquad_DestroySetup(s) } }
        for s in oldR { if let s { vDSP_biquad_DestroySetup(s) } }
        if let oldHPFL { vDSP_biquad_DestroySetup(oldHPFL) }
        if let oldHPFR { vDSP_biquad_DestroySetup(oldHPFR) }
    }

    public func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)

        // Zero output first so extra channels on multi-channel USB interfaces stay silent
        for outBuf in outBuffers {
            if let data = outBuf.mData, outBuf.mDataByteSize > 0 {
                memset(data, 0, Int(outBuf.mDataByteSize))
            }
        }

        guard !inBuffers.isEmpty, !outBuffers.isEmpty else { return }

        // Avoid blocking the real-time audio thread if UI is swapping setups
        let locked = os_unfair_lock_trylock(lock)
        defer {
            if locked { os_unfair_lock_unlock(lock) }
        }

        let gain = linearGain * preampGain
        let leftGain = gain * (balance > 0 ? max(0.0, 1.0 - balance) : 1.0)
        let rightGain = gain * (balance < 0 ? max(0.0, 1.0 + balance) : 1.0)

        let inCount = inBuffers.count
        let outCount = outBuffers.count

        // Case 1: Interleaved buffer (common with CoreAudio Process Taps)
        if inCount == 1 && outCount == 1 {
            let inBuf = inBuffers[0]
            let outBuf = outBuffers[0]
            guard let inRaw = inBuf.mData, let outRaw = outBuf.mData else { return }
            let channels = max(1, Int(inBuf.mNumberChannels))
            let bytes = min(Int(inBuf.mDataByteSize), Int(outBuf.mDataByteSize))
            let sampleCount = bytes / MemoryLayout<Float>.size
            let frameCount = sampleCount / channels
            guard frameCount > 0 else { return }

            let inPtr = inRaw.assumingMemoryBound(to: Float.self)
            let outPtr = outRaw.assumingMemoryBound(to: Float.self)
            memcpy(outPtr, inPtr, frameCount * channels * MemoryLayout<Float>.size)

            let stride = vDSP_Stride(channels)
            if locked && eqEnabled {
                if hpfEnabled, let hpfL = hpfSetupL {
                    vDSP_biquad(hpfL, &hpfDelayL, outPtr, stride, outPtr, stride, vDSP_Length(frameCount))
                }
                for band in 0..<setupsL.count {
                    if let setup = setupsL[band] {
                        vDSP_biquad(setup, &delayL[band], outPtr, stride, outPtr, stride, vDSP_Length(frameCount))
                    }
                }
                if channels >= 2 {
                    if hpfEnabled, let hpfR = hpfSetupR {
                        vDSP_biquad(hpfR, &hpfDelayR, outPtr.advanced(by: 1), stride, outPtr.advanced(by: 1), stride, vDSP_Length(frameCount))
                    }
                    for band in 0..<setupsR.count {
                        if let setup = setupsR[band] {
                            vDSP_biquad(setup, &delayR[band], outPtr.advanced(by: 1), stride, outPtr.advanced(by: 1), stride, vDSP_Length(frameCount))
                        }
                    }
                }
            }

            var lg = leftGain
            vDSP_vsmul(outPtr, stride, &lg, outPtr, stride, vDSP_Length(frameCount))
            if channels >= 2 {
                var rg = rightGain
                vDSP_vsmul(outPtr.advanced(by: 1), stride, &rg, outPtr.advanced(by: 1), stride, vDSP_Length(frameCount))
            }

            for i in 0..<(frameCount * channels) {
                let s = outPtr[i]
                if s > 0.92 || s < -0.92 { outPtr[i] = tanhf(s) }
            }
            return
        }

        // Case 2: Non-interleaved buffers (one AudioBuffer per channel)
        let bufferCount = min(inCount, outCount)
        for ch in 0..<bufferCount {
            let inBuf = inBuffers[ch]
            let outBuf = outBuffers[ch]
            guard let inRaw = inBuf.mData, let outRaw = outBuf.mData else { continue }
            let bytes = min(Int(inBuf.mDataByteSize), Int(outBuf.mDataByteSize))
            let frameCount = bytes / MemoryLayout<Float>.size
            guard frameCount > 0 else { continue }

            let inPtr = inRaw.assumingMemoryBound(to: Float.self)
            let outPtr = outRaw.assumingMemoryBound(to: Float.self)
            memcpy(outPtr, inPtr, frameCount * MemoryLayout<Float>.size)

            if locked && eqEnabled {
                if ch == 0 {
                    if hpfEnabled, let hpfL = hpfSetupL {
                        vDSP_biquad(hpfL, &hpfDelayL, outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                    }
                    for band in 0..<setupsL.count {
                        if let setup = setupsL[band] {
                            vDSP_biquad(setup, &delayL[band], outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                        }
                    }
                } else if ch == 1 {
                    if hpfEnabled, let hpfR = hpfSetupR {
                        vDSP_biquad(hpfR, &hpfDelayR, outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                    }
                    for band in 0..<setupsR.count {
                        if let setup = setupsR[band] {
                            vDSP_biquad(setup, &delayR[band], outPtr, 1, outPtr, 1, vDSP_Length(frameCount))
                        }
                    }
                }
            }

            var chGain: Float = (ch == 0) ? leftGain : ((ch == 1) ? rightGain : gain)
            vDSP_vsmul(outPtr, 1, &chGain, outPtr, 1, vDSP_Length(frameCount))

            for i in 0..<frameCount {
                let s = outPtr[i]
                if s > 0.92 || s < -0.92 { outPtr[i] = tanhf(s) }
            }
        }
    }

    private static func peakingCoefficients(sampleRate: Double, freq: Double, gainDB: Double, q: Double) -> [Double] {
        let a = pow(10.0, gainDB / 40.0)
        let omega = 2.0 * Double.pi * min(freq, sampleRate * 0.45) / sampleRate
        let sn = sin(omega)
        let cs = cos(omega)
        let alpha = sn / (2.0 * q)

        let b0 = 1.0 + alpha * a
        let b1 = -2.0 * cs
        let b2 = 1.0 - alpha * a
        let a0 = 1.0 + alpha / a
        let a1 = -2.0 * cs
        let a2 = 1.0 - alpha / a
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    private static func highPassCoefficients(sampleRate: Double, freq: Double, q: Double) -> [Double] {
        let omega = 2.0 * Double.pi * min(freq, sampleRate * 0.45) / sampleRate
        let sn = sin(omega)
        let cs = cos(omega)
        let alpha = sn / (2.0 * q)

        let b0 = (1.0 + cs) / 2.0
        let b1 = -(1.0 + cs)
        let b2 = (1.0 + cs) / 2.0
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cs
        let a2 = 1.0 - alpha
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }
}
`;

  const toneTapApp = `import AppKit
import SwiftUI

@main
struct ToneTapApp: App {
    @StateObject private var engine = AudioTapEngine()

    var body: some Scene {
        MenuBarExtra("ToneTap", systemImage: "slider.horizontal.3") {
            MenuBarPopoverView(engine: engine)
                .frame(width: 376)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var engine: AudioTapEngine
    @State private var expandedBundleID: String?
    @State private var newPresetName: String = ""
    @State private var presetError: String?

    private var macOSVersionLabel: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \\(v.majorVersion).\\(v.minorVersion)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("ToneTap")
                        .font(.system(.headline, design: .rounded))
                }
                Spacer()
                Text(macOSVersionLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button(action: {
                    engine.refreshDevices()
                    engine.refreshRunningApps()
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("Refresh running apps and audio devices")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            // Permission / Error Banner
            if let error = engine.lastError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open System Audio Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.08))
                Divider()
            }

            // System Output + Global Balance
            if let defaultDev = engine.defaultOutputDevice {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("SYSTEM OUTPUT")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(engine.masterMuted ? "Muted" : "\\(Int(engine.masterVolume * 100))%")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Picker("Output Device", selection: Binding(
                        get: { defaultDev.uid },
                        set: { uid in
                            if let dev = engine.outputDevices.first(where: { $0.uid == uid }) {
                                engine.setDefaultOutputDevice(dev)
                            }
                        }
                    )) {
                        ForEach(engine.outputDevices) { dev in
                            Text("\\(dev.name) (\\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))")
                                .tag(dev.uid)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    HStack {
                        Text("\\(engine.softwareVolumeActive ? "Software volume active" : "Hardware volume") · \\(Int(defaultDev.sampleRate / 1000)) kHz")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("Software Vol", isOn: Binding(
                            get: { engine.isSoftwareVolumeForced(for: defaultDev) },
                            set: { engine.setForceSoftwareVolume($0, for: defaultDev) }
                        ))
                        .toggleStyle(.checkbox)
                        .controlSize(.mini)
                        .font(.caption2)
                    }

                    HStack(spacing: 8) {
                        Button(action: { engine.toggleMasterMute() }) {
                            Image(systemName: engine.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .frame(width: 18)
                                .foregroundStyle(engine.masterMuted ? .red : .secondary)
                        }
                        .buttonStyle(.borderless)
                        Slider(
                            value: Binding(
                                get: { Double(engine.masterVolume) },
                                set: { engine.setMasterVolume(Float($0)) }
                            ),
                            in: 0...1.0
                        )
                    }

                    // Global L/R Balance
                    VStack(spacing: 2) {
                        HStack {
                            Text("Global Balance")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(balanceLabel(engine.masterBalance)) {
                                engine.setMasterBalance(0)
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(abs(engine.masterBalance) >= 0.02 ? Color.accentColor : .secondary)
                        }
                        HStack(spacing: 6) {
                            Text("L").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                            Slider(
                                value: Binding(
                                    get: { Double(engine.masterBalance) },
                                    set: { engine.setMasterBalance(Float($0)) }
                                ),
                                in: -1.0...1.0
                            )
                            Text("R").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()
            }

            // Running Applications Header
            HStack {
                Text("APPLICATIONS (\\(engine.displayedApps.count))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Playing only", isOn: $engine.showOnlyPlayingApps)
                    .toggleStyle(.checkbox)
                    .controlSize(.mini)
                    .font(.caption2)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 6)

            // Live Running Apps List
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if engine.displayedApps.isEmpty {
                        Text(engine.showOnlyPlayingApps ? "No applications are currently outputting audio." : "No running applications detected.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(engine.displayedApps) { app in
                            appRow(app)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            .frame(maxHeight: 400)

            Divider()

            // Footer
            HStack {
                Text(engine.activeTapCount == 0 ? "Pass-through" : "\\(engine.activeTapCount) active \\(engine.activeTapCount == 1 ? "tap" : "taps")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") {
                    engine.shutdownAllTaps()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func appRow(_ app: RunningAudioApp) -> some View {
        let s = engine.settings(for: app.bundleID)
        let isExpanded = expandedBundleID == app.bundleID
        let maxGain: Double = s.overdriveEnabled ? 4.0 : 2.0

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        expandedBundleID = isExpanded ? nil : app.bundleID
                        presetError = nil
                    }
                }) {
                    HStack(spacing: 8) {
                        if let icon = app.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 24, height: 24)
                        } else {
                            Image(systemName: "app.fill")
                                .frame(width: 24, height: 24)
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(app.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if app.isPlayingAudio {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            Text("\\(engine.deviceDisplayName(for: s.preferredOutputUID)) · \\(s.eqEnabled ? engine.presetDisplayName(for: s.eqPresetID) : "EQ off")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Text(s.muted ? "Muted" : "\\(Int(s.volume * 100))%")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(s.volume > 1.0 && !s.muted ? .orange : .secondary)

                Button(action: { engine.toggleMute(for: app) }) {
                    Image(systemName: s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(s.muted ? .red : .secondary)
                }
                .buttonStyle(.borderless)
            }

            Slider(
                value: Binding(
                    get: { Double(s.volume) },
                    set: { engine.updateVolume(for: app, gain: Float($0)) }
                ),
                in: 0...maxGain
            )
            .controlSize(.small)

            // Expandable Per-App Routing + 10-Band EQ Drawer
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()

                    // Routing Dropdown
                    HStack {
                        Text("Route")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Picker("Route", selection: Binding(
                            get: { s.preferredOutputUID },
                            set: { engine.routeApp(app, toDeviceUID: $0) }
                        )) {
                            Text("System Default").tag("default")
                            ForEach(engine.outputDevices) { dev in
                                Text("\\(dev.name) (\\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))")
                                    .tag(dev.uid)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    // EQ Preset Dropdown
                    HStack {
                        Text("Preset")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .leading)
                        Picker("Preset", selection: Binding(
                            get: {
                                engine.allPresets.contains(where: { $0.id == s.eqPresetID }) ? s.eqPresetID : "__custom__"
                            },
                            set: { id in
                                if let preset = engine.allPresets.first(where: { $0.id == id }) {
                                    engine.applyPreset(preset, to: app)
                                }
                            }
                        )) {
                            if !engine.allPresets.contains(where: { $0.id == s.eqPresetID }) {
                                Text("Custom (Modified)").tag("__custom__")
                            }
                            ForEach(engine.allPresets) { preset in
                                Text(preset.isCustom ? "★ \\(preset.name)" : preset.name)
                                    .tag(preset.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)

                        if engine.customPresets.contains(where: { $0.id == s.eqPresetID }) {
                            Button(action: { engine.deleteCustomPreset(id: s.eqPresetID) }) {
                                Image(systemName: "trash")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    // Quick Signal Controls
                    HStack {
                        Toggle("Overdrive 400%", isOn: Binding(
                            get: { s.overdriveEnabled },
                            set: { enabled in
                                engine.updateSettings(for: app.bundleID) {
                                    $0.overdriveEnabled = enabled
                                    if !enabled && $0.volume > 2.0 { $0.volume = 2.0 }
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .controlSize(.mini)
                        .font(.caption2)

                        Spacer()

                        Button("Flat") { engine.resetAppEQ(app) }
                            .controlSize(.mini)
                        Toggle("EQ", isOn: Binding(
                            get: { s.eqEnabled },
                            set: { on in engine.updateSettings(for: app.bundleID) { $0.eqEnabled = on } }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption2)
                    }

                    // 10-Band EQ Sliders
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 6) {
                            ForEach(0..<10, id: \\.self) { idx in
                                VStack(spacing: 2) {
                                    Text(bandLabel(idx < s.bandsDB.count ? s.bandsDB[idx] : 0))
                                        .font(.system(size: 8, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Slider(
                                        value: Binding(
                                            get: { Double(idx < s.bandsDB.count ? s.bandsDB[idx] : 0) },
                                            set: { val in
                                                engine.updateSettings(for: app.bundleID) {
                                                    if $0.bandsDB.count < 10 { $0.bandsDB = Array(repeating: 0, count: 10) }
                                                    $0.bandsDB[idx] = Float(val)
                                                    $0.eqPresetID = "custom-modified"
                                                }
                                            }
                                        ),
                                        in: -12.0...12.0
                                    )
                                    .rotationEffect(.degrees(-90))
                                    .frame(width: 60, height: 22)
                                    .padding(.vertical, 20)
                                    Text(freqLabel(EQProcessor.frequencies[idx]))
                                        .font(.system(size: 8, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 26)
                            }
                        }
                        .padding(.horizontal, 2)
                    }

                    // HPF & App Pan
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("HPF: \\(s.highPassHz <= 20.5 ? "Off" : "\\(Int(s.highPassHz)) Hz")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Slider(
                                value: Binding(
                                    get: { Double(s.highPassHz) },
                                    set: { val in engine.updateSettings(for: app.bundleID) { $0.highPassHz = Float(val) } }
                                ),
                                in: 20...240
                            )
                            .controlSize(.mini)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pan: \\(balanceLabel(s.stereoPan))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Slider(
                                value: Binding(
                                    get: { Double(s.stereoPan) },
                                    set: { val in engine.updateSettings(for: app.bundleID) { $0.stereoPan = Float(val) } }
                                ),
                                in: -1.0...1.0
                            )
                            .controlSize(.mini)
                        }
                    }

                    // Save Custom Preset
                    HStack(spacing: 6) {
                        TextField("Save curve as preset...", text: $newPresetName)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        Button("Save") {
                            if let err = engine.saveCustomPreset(name: newPresetName, from: app) {
                                presetError = err
                            } else {
                                newPresetName = ""
                                presetError = nil
                            }
                        }
                        .controlSize(.small)
                    }
                    if let presetError {
                        Text(presetError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isExpanded ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03))
        )
    }

    private func balanceLabel(_ value: Float) -> String {
        if abs(value) < 0.02 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \\(pct)%" : "R \\(pct)%"
    }

    private func bandLabel(_ value: Float) -> String {
        let rounded = (value * 2).rounded() / 2
        if abs(rounded) < 0.05 { return "0" }
        return rounded > 0 ? "+\\(Int(rounded))" : "\\(Int(rounded))"
    }

    private func freqLabel(_ freq: Double) -> String {
        if freq >= 1000 {
            return "\\(Int(freq / 1000))k"
        }
        return "\\(Int(freq))"
    }
}

/// Built-in & exported EQ presets (${customPresets.length} custom presets).
/// Running apps and audio devices are discovered live from CoreAudio & NSWorkspace.
public enum SeedConfiguration {
    public static let builtInPresets: [EQPreset] = [
${exportedPresets}
    ]
}
`;

  const infoPlist = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>ToneTap</string>
    <key>CFBundleIdentifier</key>
    <string>com.tonetap.macos</string>
    <key>CFBundleName</key>
    <string>ToneTap</string>
    <key>CFBundleDisplayName</key>
    <string>ToneTap</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>ToneTap captures per-application and system output audio to control volume, balance, EQ presets, and routing for external USB interfaces.</string>
</dict>
</plist>
`;

  const buildAppScript = `#!/usr/bin/env bash
set -euo pipefail

echo "Building ToneTap (release) for macOS 26+ / 27+..."
swift build -c release

APP_DIR="ToneTap.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp ".build/release/ToneTap" "$APP_DIR/Contents/MacOS/ToneTap"
cp "Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/ToneTap"

echo "Ad-hoc signing $APP_DIR..."
codesign --force --deep --sign - "$APP_DIR"

echo "Done! Launch with: open ToneTap.app"
echo "Note: Grant System Audio Recording permission when prompted."
`;

  const readme = `# ToneTap for macOS 26+ & 27+

Native Swift 6 menu bar application replacing SoundSource with zero kernel extensions.

## What It Does
- **Live Running App Detection**: Automatically discovers real running applications via \`NSWorkspace\` and CoreAudio's \`kAudioHardwarePropertyProcessObjectList\`, showing real app icons and a live playing-audio indicator.
- **Live CoreAudio Output Devices**: Lists all connected output devices (including external USB audio interfaces like the **M-Audio AIR 192|4** and **Focusrite Scarlett 2i2**), detecting whether each interface supports settable hardware volume.
- **Software Volume & Global L/R Balance**: Automatically engages a global CoreAudio Process Tap (excluding ToneTap's own PID to prevent feedback) for USB interfaces without native macOS volume control or whenever global stereo balance is adjusted.
- **Per-App Routing & 10-Band EQ**: Click any running app to expand its Routing dropdown, EQ Preset dropdown, 10-band \`vDSP_biquad\` EQ sliders (supporting both interleaved & non-interleaved stereo), High-Pass Filter, App Pan, Overdrive (400%), and custom preset management.

## Build & Run as a Real \`.app\` Bundle (Recommended)
Running a bare binary via \`swift run\` lacks an \`Info.plist\`, so macOS will refuse \`AudioHardwareCreateProcessTap\`. Always build and launch \`ToneTap.app\`:

\`\`\`bash
bash build-app.sh
open ToneTap.app
\`\`\`

When macOS prompts for **System Audio Recording** permission, allow ToneTap (or enable it in **System Settings → Privacy & Security → System Audio Recording**).

## Permissions
Included automatically in \`Info.plist\`:
- \`NSAudioCaptureUsageDescription\` — Required for CoreAudio Process Taps on macOS 14.2 / 15 / 26 / 27+.
- \`LSUIElement = true\` — Runs cleanly in the menu bar without a Dock icon.
`;

  return [
    {
      filename: 'Package.swift',
      path: 'Package.swift',
      language: 'swift',
      summary: 'Swift 6 package targeting macOS 26.0+ (compatible with macOS 26 & 27)',
      content: packageSwift,
    },
    {
      filename: 'AudioTapEngine.swift',
      path: 'Sources/ToneTap/AudioTapEngine.swift',
      language: 'swift',
      summary: 'Live running app & CoreAudio device discovery, process taps, routing & software volume',
      content: audioTapEngine,
    },
    {
      filename: 'EQProcessor.swift',
      path: 'Sources/ToneTap/EQProcessor.swift',
      language: 'swift',
      summary: 'Real-time safe 10-band vDSP_biquad EQ, HPF & balance for interleaved/non-interleaved stereo',
      content: eqProcessor,
    },
    {
      filename: 'ToneTapApp.swift',
      path: 'Sources/ToneTap/ToneTapApp.swift',
      language: 'swift',
      summary: 'Native MenuBarExtra with real app icons, system output balance & expandable Routing + EQ',
      content: toneTapApp,
    },
    {
      filename: 'Info.plist',
      path: 'Info.plist',
      language: 'markdown',
      summary: 'Required bundle metadata and NSAudioCaptureUsageDescription permission',
      content: infoPlist,
    },
    {
      filename: 'build-app.sh',
      path: 'build-app.sh',
      language: 'bash',
      summary: 'Builds, packages, and ad-hoc signs ToneTap.app so macOS grants audio capture permission',
      content: buildAppScript,
    },
    {
      filename: 'README.md',
      path: 'README.md',
      language: 'markdown',
      summary: 'Build steps, permissions, and architecture for macOS 26+ & 27+',
      content: readme,
    },
  ];
}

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
import Darwin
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

public struct InputAudioDevice: Identifiable, Equatable, Sendable {
    public var id: String { uid }
    public let objectID: AudioObjectID
    public let uid: String
    public let name: String
    public let transport: String
    public let sampleRate: Double
    public let inputChannels: Int
    public let isDefault: Bool
}

public struct RunningAudioApp: Identifiable {
    public var id: String { bundleID }
    public let bundleID: String
    public let pid: pid_t
    public let displayName: String
    public let icon: NSImage?
    public var processObjectID: AudioObjectID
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
    public var magicBoost: Bool
    public var pinned: Bool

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
        overdriveEnabled: false,
        magicBoost: false,
        pinned: false
    )

    public var isUnityPassThrough: Bool {
        let eqFlat = !eqEnabled || (
            abs(preampDB) < 0.05 &&
            highPassHz <= 20.5 &&
            bandsDB.allSatisfy { abs($0) < 0.05 }
        )
        return !muted &&
            !magicBoost &&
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

// MARK: - Live CoreAudio Process Tap Engine (macOS 26+ & 27+)

@MainActor
public final class AudioTapEngine: ObservableObject {
    private let logger = Logger(subsystem: "com.tonetap.macos", category: "AudioTapEngine")
    private let defaults = UserDefaults.standard
    private let settingsKey = "tonetap.appSettings.v1"
    private let customPresetsKey = "tonetap.customPresets.v1"
    private let forceSoftwareKey = "tonetap.forceSoftwareByUID.v1"
    private let masterStateKey = "tonetap.masterState.v1"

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
    nonisolated(unsafe) private var meterTask: Task<Void, Never>?
    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var hardwareListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    nonisolated(unsafe) private var processListListenerBlock: AudioObjectPropertyListenerBlock?

    @Published public private(set) var outputDevices: [OutputAudioDevice] = []
    @Published public private(set) var inputDevices: [InputAudioDevice] = []
    @Published public private(set) var defaultOutputDevice: OutputAudioDevice?
    @Published public private(set) var defaultInputDevice: InputAudioDevice?
    @Published public private(set) var runningApps: [RunningAudioApp] = []
    @Published public private(set) var appSettings: [String: AppAudioSettings] = [:]
    @Published public private(set) var customPresets: [EQPreset] = []
    @Published public private(set) var forceSoftwareByUID: [String: Bool] = [:]
    @Published public private(set) var appLevels: [String: Float] = [:]

    @Published public var masterVolume: Float = 0.75
    @Published public var masterMuted: Bool = false
    @Published public var masterBalance: Float = 0.0 // -1.0 (L) ... +1.0 (R)
    @Published public var inputVolume: Float = 0.8
    @Published public var inputMuted: Bool = false
    @Published public private(set) var softwareVolumeActive: Bool = false
    @Published public private(set) var activeTapCount: Int = 0
    @Published public private(set) var lastError: String?
    @Published public var showOnlyPlayingApps: Bool = false

    public var allPresets: [EQPreset] {
        SeedConfiguration.builtInPresets + customPresets
    }

    public var builtInPresets: [EQPreset] {
        SeedConfiguration.builtInPresets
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

        let defaultOutID = getDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let defaultInID = getDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        var outputs: [OutputAudioDevice] = []
        var inputs: [InputAudioDevice] = []

        for devID in deviceIDs {
            guard let uid = getStringProperty(devID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("com.tonetap.agg.") else { continue }
            let name = getStringProperty(devID, selector: kAudioDevicePropertyDeviceNameCFString) ?? uid
            if name.hasPrefix("ToneTap Aggregate") || name.hasPrefix("ToneTap Software Volume") {
                continue
            }
            let transport = getTransportLabel(devID)
            let sampleRate = getNominalSampleRate(devID)

            let outChannels = getChannelCount(devID, scope: kAudioDevicePropertyScopeOutput)
            if outChannels > 0 {
                outputs.append(OutputAudioDevice(
                    objectID: devID,
                    uid: uid,
                    name: name,
                    transport: transport,
                    sampleRate: sampleRate,
                    outputChannels: outChannels,
                    hasHardwareVolume: deviceSupportsHardwareVolume(devID),
                    isDefault: devID == defaultOutID
                ))
            }

            let inChannels = getChannelCount(devID, scope: kAudioDevicePropertyScopeInput)
            if inChannels > 0 {
                inputs.append(InputAudioDevice(
                    objectID: devID,
                    uid: uid,
                    name: name,
                    transport: transport,
                    sampleRate: sampleRate,
                    inputChannels: inChannels,
                    isDefault: devID == defaultInID
                ))
            }
        }

        outputs.sort {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        inputs.sort {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        outputDevices = outputs
        inputDevices = inputs
        defaultOutputDevice = outputs.first(where: { $0.isDefault }) ?? outputs.first
        defaultInputDevice = inputs.first(where: { $0.isDefault }) ?? inputs.first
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
                displayName: cleanDisplayName(app.localizedName ?? friendlyNameFromBundleID(bundleID)),
                icon: app.icon,
                processObjectID: processObjectID,
                isPlayingAudio: isPlaying
            )
        }

        for proc in audioProcesses where proc.isPlaying && proc.pid != myPID {
            // Skip if this exact PID or bundle ID is already attached to a regular app.
            if let existingKey = byBundle.first(where: { $0.value.pid == proc.pid || $0.value.processObjectID == proc.objectID })?.key {
                byBundle[existingKey]?.isPlayingAudio = true
                byBundle[existingKey]?.processObjectID = proc.objectID
                continue
            }

            if let bundleID = proc.bundleID, !bundleID.isEmpty, var existing = byBundle[bundleID] {
                existing.isPlayingAudio = true
                existing.processObjectID = proc.objectID
                byBundle[bundleID] = existing
                continue
            }

            // Resolve helper/sub-process (e.g. Chrome PWA "helper", Electron Helper, WebKit)
            // back to its owning app name, bundle ID, and icon (just like SoundSource).
            if let owner = resolveOwningApplication(forPID: proc.pid, bundleID: proc.bundleID, regularByBundle: byBundle) {
                if var existing = byBundle[owner.bundleID] {
                    existing.isPlayingAudio = true
                    existing.processObjectID = proc.objectID
                    byBundle[owner.bundleID] = existing
                } else {
                    byBundle[owner.bundleID] = RunningAudioApp(
                        bundleID: owner.bundleID,
                        pid: owner.pid,
                        displayName: owner.displayName,
                        icon: owner.icon,
                        processObjectID: proc.objectID,
                        isPlayingAudio: true
                    )
                }
                continue
            }

            let rawBundle = proc.bundleID ?? "pid.\\(proc.pid)"
            let running = NSRunningApplication(processIdentifier: proc.pid)
            let fallbackName = cleanDisplayName(running?.localizedName ?? friendlyNameFromBundleID(rawBundle))
            byBundle[rawBundle] = RunningAudioApp(
                bundleID: rawBundle,
                pid: proc.pid,
                displayName: fallbackName,
                icon: running?.icon,
                processObjectID: proc.objectID,
                isPlayingAudio: true
            )
        }

        let sorted = byBundle.values.sorted {
            let aPin = settings(for: $0.bundleID).pinned
            let bPin = settings(for: $1.bundleID).pinned
            if aPin != bPin { return aPin }
            if $0.isPlayingAudio != $1.isPlayingAudio { return $0.isPlayingAudio }
            let aTapped = activeTaps[$0.bundleID] != nil
            let bTapped = activeTaps[$1.bundleID] != nil
            if aTapped != bTapped { return aTapped }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }

        runningApps = sorted

        let liveBundleIDs = Set(sorted.map(\\.bundleID))
        for bundleID in Array(activeTaps.keys) where !liveBundleIDs.contains(bundleID) {
            stopTap(for: bundleID)
        }
    }

    // MARK: - Helper & Sub-Process App Attribution (Matches SoundSource)

    private struct ResolvedOwner {
        let bundleID: String
        let pid: pid_t
        let displayName: String
        let icon: NSImage?
    }

    private func resolveOwningApplication(
        forPID pid: pid_t,
        bundleID: String?,
        regularByBundle: [String: RunningAudioApp]
    ) -> ResolvedOwner? {
        // 1. Walk up the parent PID chain to find the nearest regular GUI app (e.g. YouTube Music PWA, Chrome, Discord).
        var visited = Set<pid_t>()
        var currentPID = pid
        for _ in 0..<6 {
            guard currentPID > 1, visited.insert(currentPID).inserted else { break }
            if currentPID != pid,
               let ancestor = NSRunningApplication(processIdentifier: currentPID),
               ancestor.activationPolicy == .regular,
               let ancBundle = ancestor.bundleIdentifier,
               !ancBundle.isEmpty,
               ancBundle != Bundle.main.bundleIdentifier {
                return ResolvedOwner(
                    bundleID: ancBundle,
                    pid: ancestor.processIdentifier,
                    displayName: cleanDisplayName(ancestor.localizedName ?? friendlyNameFromBundleID(ancBundle)),
                    icon: ancestor.icon
                )
            }
            guard let nextParent = parentPID(of: currentPID) else { break }
            currentPID = nextParent
        }

        // 2. Match helper bundle ID suffixes (e.g. "com.google.Chrome.helper.audio" -> "com.google.Chrome").
        if let bundleID, !bundleID.isEmpty {
            for candidate in parentBundleIDCandidates(from: bundleID) {
                if let match = regularByBundle[candidate] {
                    return ResolvedOwner(
                        bundleID: match.bundleID,
                        pid: match.pid,
                        displayName: match.displayName,
                        icon: match.icon
                    )
                }
                if let running = NSRunningApplication.runningApplications(withBundleIdentifier: candidate).first(where: { $0.activationPolicy == .regular }) {
                    return ResolvedOwner(
                        bundleID: candidate,
                        pid: running.processIdentifier,
                        displayName: cleanDisplayName(running.localizedName ?? friendlyNameFromBundleID(candidate)),
                        icon: running.icon
                    )
                }
            }
        }

        // 3. Walk the executable/bundle path to its outermost enclosing ".app" bundle.
        let running = NSRunningApplication(processIdentifier: pid)
        let bundlePath = running?.bundleURL?.path ?? executablePath(of: pid)
        if let bundlePath, let outerAppURL = outermostAppBundleURL(fromPath: bundlePath) {
            let bundle = Bundle(url: outerAppURL)
            let outerBundleID = bundle?.bundleIdentifier ?? bundleID ?? "app.\\(outerAppURL.lastPathComponent)"
            let infoDict = bundle?.infoDictionary
            let rawName = (infoDict?["CFBundleDisplayName"] as? String)
                ?? (infoDict?["CFBundleName"] as? String)
                ?? outerAppURL.deletingPathExtension().lastPathComponent
            let cleanName = cleanDisplayName(rawName)
            let icon = NSWorkspace.shared.icon(forFile: outerAppURL.path)
            return ResolvedOwner(
                bundleID: outerBundleID,
                pid: pid,
                displayName: cleanName,
                icon: icon
            )
        }

        return nil
    }

    private func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard bytes == expected, info.pbi_ppid > 1 else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func outermostAppBundleURL(fromPath path: String) -> URL? {
        let components = URL(fileURLWithPath: path).pathComponents
        var prefix: [String] = []
        for comp in components {
            prefix.append(comp)
            if comp.lowercased().hasSuffix(".app") {
                return NSURL.fileURL(withPathComponents: prefix)
            }
        }
        return nil
    }

    private func parentBundleIDCandidates(from bundleID: String) -> [String] {
        let helperSegments: Set<String> = [
            "helper", "renderer", "gpu", "plugin", "audio", "alerts",
            "webcontent", "networking", "graphics", "crashpad", "service", "xpc"
        ]
        var parts = bundleID.split(separator: ".").map(String.init)
        var candidates: [String] = []
        while parts.count > 2 {
            let last = parts[parts.count - 1].lowercased()
            if helperSegments.contains(last) || last.hasPrefix("helper") {
                parts.removeLast()
                candidates.append(parts.joined(separator: "."))
            } else {
                break
            }
        }
        return candidates
    }

    private func cleanDisplayName(_ name: String) -> String {
        let suffixes = [
            " Helper (Renderer)",
            " Helper (Plugin)",
            " Helper (GPU)",
            " Helper (Audio)",
            " Helper (Alerts)",
            " Helper",
            " Web Content",
            " Networking"
        ]
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in suffixes {
            if result.lowercased().hasSuffix(suffix.lowercased()), result.count > suffix.count {
                result = String(result.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return result.isEmpty ? name : result
    }

    private func friendlyNameFromBundleID(_ bundleID: String) -> String {
        let skip: Set<String> = [
            "helper", "renderer", "gpu", "plugin", "audio", "alerts",
            "webcontent", "networking", "app", "com", "org", "net"
        ]
        let parts = bundleID.split(separator: ".").map(String.init)
        for part in parts.reversed() {
            if !skip.contains(part.lowercased()) {
                return part
            }
        }
        return parts.last ?? bundleID
    }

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
            lastError = "Failed to switch output device (OSStatus \\(status))"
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

    private func syncInputStateFromHardware() {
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

    private func applyInputVolumeToHardware() {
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

    /// Builds the CoreAudio IO block in a nonisolated context so it never inherits
    /// @MainActor isolation. The block runs on CoreAudio's real-time IO thread; an
    /// actor-isolated closure triggers Swift 6's dynamic isolation check (SIGTRAP).
    private nonisolated static func makeRealtimeIOBlock(processor: EQProcessor) -> AudioDeviceIOBlock {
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
        let globalIOBlock = Self.makeRealtimeIOBlock(processor: processor)
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil, globalIOBlock)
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
        return outputDevices.first(where: { $0.uid == outputUID })?.name ?? "Disconnected"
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

    private func effectivePreamp(for s: AppAudioSettings) -> Float {
        s.preampDB + (s.magicBoost ? 2.5 : 0.0)
    }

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
            preampDB: effectivePreamp(for: settings),
            highPassHz: settings.highPassHz,
            enabled: settings.eqEnabled || settings.magicBoost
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
        let appIOBlock = Self.makeRealtimeIOBlock(processor: processor)
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil, appIOBlock)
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
            appLevels[bundleID] = 0
        }
    }

    private func describeTapError(_ status: OSStatus) -> String {
        if status == kAudioHardwareIllegalOperationError {
            return "System Audio Recording permission is required. Enable ToneTap in System Settings → Privacy & Security → System Audio Recording."
        }
        return "CoreAudio Process Tap failed (OSStatus \\(status)). Make sure you launch ToneTap.app and grant System Audio Recording permission."
    }

    // MARK: - Listeners, Polling & Live Peak Metering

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

    private func startPollingPlayingState() {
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

    private func startMeteringLoop() {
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

    private func getDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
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

    private func getChannelCount(_ deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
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
/// Supports interleaved and non-interleaved CoreAudio buffers, preamp, overdrive (400%),
/// L/R balance attenuation, soft-knee limiting, and lock-free peak metering.
public final class EQProcessor: @unchecked Sendable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let sampleRate: Double
    private let qFactor: Double = 1.414
    private let lock: UnsafeMutablePointer<os_unfair_lock_s>

    private var linearGain: Float = 1.0
    private var preampGain: Float = 1.0
    private var balance: Float = 0.0
    private var eqEnabled: Bool = true
    private var hpfEnabled: Bool = false
    private var latestPeak: Float = 0.0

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

    public func consumePeakLevel() -> Float {
        if os_unfair_lock_trylock(lock) {
            let value = latestPeak
            latestPeak *= 0.72
            os_unfair_lock_unlock(lock)
            return value
        }
        return latestPeak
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

        for outBuf in outBuffers {
            if let data = outBuf.mData, outBuf.mDataByteSize > 0 {
                memset(data, 0, Int(outBuf.mDataByteSize))
            }
        }

        guard !inBuffers.isEmpty, !outBuffers.isEmpty else { return }

        let locked = os_unfair_lock_trylock(lock)
        defer {
            if locked { os_unfair_lock_unlock(lock) }
        }

        let gain = linearGain * preampGain
        let leftGain = gain * (balance > 0 ? max(0.0, 1.0 - balance) : 1.0)
        let rightGain = gain * (balance < 0 ? max(0.0, 1.0 + balance) : 1.0)
        var blockPeak: Float = 0.0

        let inCount = inBuffers.count
        let outCount = outBuffers.count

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
                var s = outPtr[i]
                if s > 0.92 || s < -0.92 {
                    s = tanhf(s)
                    outPtr[i] = s
                }
                let a = abs(s)
                if a > blockPeak { blockPeak = a }
            }
            if locked && blockPeak > latestPeak {
                latestPeak = min(1.0, blockPeak)
            }
            return
        }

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
                var s = outPtr[i]
                if s > 0.92 || s < -0.92 {
                    s = tanhf(s)
                    outPtr[i] = s
                }
                let a = abs(s)
                if a > blockPeak { blockPeak = a }
            }
        }
        if locked && blockPeak > latestPeak {
            latestPeak = min(1.0, blockPeak)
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
import Combine
import SwiftUI

@main
struct ToneTapApp: App {
    @NSApplicationDelegateAdaptor(ToneTapAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

// MARK: - Design Tokens (Matches Web Preview)

private struct ToneTapPalette {
    let isDark: Bool

    var glassFill: Color { isDark ? Color(red: 0.085, green: 0.095, blue: 0.125).opacity(0.92) : Color.white.opacity(0.94) }
    var border: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.13) }
    var subtleBorder: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08) }
    var divider: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07) }
    var controlBg: Color { isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.03) }
    var controlHover: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06) }
    var recessedBg: Color { isDark ? Color.black.opacity(0.32) : Color.black.opacity(0.035) }
    var textPrimary: Color { isDark ? Color.white.opacity(0.95) : Color(red: 0.06, green: 0.09, blue: 0.16) }
    var textSecondary: Color { isDark ? Color.white.opacity(0.56) : Color(red: 0.36, green: 0.42, blue: 0.50) }
    var accent: Color { isDark ? Color(red: 0.231, green: 0.557, blue: 1.0) : Color(red: 0.039, green: 0.400, blue: 0.902) }
    var accentSoft: Color { accent.opacity(isDark ? 0.16 : 0.10) }
    var amber: Color { isDark ? Color(red: 0.96, green: 0.65, blue: 0.14) : Color(red: 0.85, green: 0.47, blue: 0.02) }
    var amberSoft: Color { amber.opacity(isDark ? 0.20 : 0.14) }
    var danger: Color { isDark ? Color(red: 1.0, green: 0.46, blue: 0.44) : Color(red: 0.80, green: 0.12, blue: 0.12) }
    var dangerSoft: Color { isDark ? Color(red: 1.0, green: 0.34, blue: 0.32).opacity(0.16) : Color.red.opacity(0.09) }
    var track: Color { isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12) }
    var thumb: Color { isDark ? Color(red: 0.95, green: 0.96, blue: 0.97) : Color.white }
}

private enum SideDrawerMode: Equatable {
    case none
    case app(String) // bundleID
    case interfaces
    case system
}

// MARK: - Shared Floating Panel State

@MainActor
private final class PopoverState: ObservableObject {
    @Published var drawer: SideDrawerMode = .none
    @Published var showSystemDetails: Bool = false
    @Published var showAllApps: Bool = false
    @Published var themeOverride: String = UserDefaults.standard.string(forKey: "tonetap.themeOverride") ?? "dark" {
        didSet {
            UserDefaults.standard.set(themeOverride, forKey: "tonetap.themeOverride")
        }
    }

    var sidePanelWidth: CGFloat {
        switch drawer {
        case .app: return 480
        case .interfaces: return 420
        case .system: return 340
        case .none: return 0
        }
    }
}

private final class ToneTapPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - AppDelegate (Two Independent Borderless Transparent Panels — Zero Backdrop, Zero Jump)

@MainActor
final class ToneTapAppDelegate: NSObject, NSApplicationDelegate {
    private let engine = AudioTapEngine()
    private let popoverState = PopoverState()

    private var statusItem: NSStatusItem?
    private var mainPanel: ToneTapPanel?
    private var sidePanel: ToneTapPanel?
    private var mainHost: NSHostingView<ToneTapMainWindowView>?
    private var sideHost: NSHostingView<ToneTapSideWindowView>?

    private var mainAnchorTop: CGFloat = 0
    private var mainAnchorRight: CGFloat = 0
    private let mainCardWidth: CGFloat = 336
    private let cardGap: CGFloat = 10
    private let shadowPad: CGFloat = 18

    private var isOpen: Bool = false
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        let main = makeFloatingPanel()
        let mainHosting = NSHostingView(rootView: ToneTapMainWindowView(engine: engine, state: popoverState))
        mainHosting.wantsLayer = true
        mainHosting.layer?.backgroundColor = NSColor.clear.cgColor
        main.contentView = mainHosting
        mainPanel = main
        mainHost = mainHosting

        let side = makeFloatingPanel()
        let sideHosting = NSHostingView(rootView: ToneTapSideWindowView(engine: engine, state: popoverState))
        sideHosting.wantsLayer = true
        sideHosting.layer?.backgroundColor = NSColor.clear.cgColor
        side.contentView = sideHosting
        sidePanel = side
        sideHost = sideHosting

        applyAppearance(popoverState.themeOverride)
        updateStatusItem()
        bindState()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isOpen else { return false }
                if self.popoverState.drawer != .none {
                    self.popoverState.drawer = .none
                } else {
                    self.closePanels()
                }
                return true
            }
            return handled ? nil : event
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeGlobalClickMonitor()
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        engine.shutdownAllTaps()
    }

    private func makeFloatingPanel() -> ToneTapPanel {
        let panel = ToneTapPanel(
            contentRect: NSRect(x: 0, y: 0, width: 372, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        // Keep the popover above normal windows but below system permission dialogs.
        // .statusBar would cover the TCC System Audio Recording prompt while CoreAudio
        // blocks the main thread waiting for the user to respond.
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        return panel
    }

    private func bindState() {
        engine.$masterVolume
            .combineLatest(engine.$masterMuted)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.updateStatusItem()
            }
            .store(in: &cancellables)

        popoverState.$themeOverride
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                self?.applyAppearance(mode)
            }
            .store(in: &cancellables)

        popoverState.$drawer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncSidePanelVisibilityAndFrame()
                }
            }
            .store(in: &cancellables)

        popoverState.$showSystemDetails
            .merge(with: popoverState.$showAllApps)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateMainPanelFrame()
                    self?.syncSidePanelVisibilityAndFrame()
                }
            }
            .store(in: &cancellables)

        engine.$runningApps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateMainPanelFrame()
                }
            }
            .store(in: &cancellables)

        engine.$lastError
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateMainPanelFrame()
                }
            }
            .store(in: &cancellables)

        engine.$showOnlyPlayingApps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.updateMainPanelFrame()
                }
            }
            .store(in: &cancellables)

        engine.$outputDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncSidePanelVisibilityAndFrame()
                }
            }
            .store(in: &cancellables)
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let symbolName = engine.masterMuted ? "speaker.slash.fill" : "slider.horizontal.3"
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ToneTap")?
            .withSymbolConfiguration(config)
        let title = engine.masterMuted ? " Muted" : " \\(Int((engine.masterVolume * 100).rounded()))%"
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]
        )
    }

    private func applyAppearance(_ mode: String) {
        let appearance: NSAppearance?
        if mode == "dark" {
            appearance = NSAppearance(named: .darkAqua)
        } else if mode == "light" {
            appearance = NSAppearance(named: .aqua)
        } else {
            appearance = nil
        }
        mainPanel?.appearance = appearance
        sidePanel?.appearance = appearance
    }

    @objc private func togglePopover(_ sender: Any?) {
        if isOpen {
            closePanels()
        } else {
            openPanels()
        }
    }

    private func openPanels() {
        guard let mainPanel, let button = statusItem?.button, let buttonWindow = button.window else { return }

        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // Anchor the main 336px card's top-right edge cleanly beneath the menu bar icon.
        // Because the side panel is a separate NSPanel, this anchor NEVER shifts when apps or tabs open.
        mainAnchorTop = min(buttonScreenRect.minY - 6, visibleFrame.maxY - 6)
        var rightEdge = min(buttonScreenRect.maxX, visibleFrame.maxX - 8)
        rightEdge = max(rightEdge, visibleFrame.minX + mainCardWidth + 8)
        mainAnchorRight = rightEdge

        isOpen = true
        applyAppearance(popoverState.themeOverride)
        updateMainPanelFrame()
        mainPanel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        syncSidePanelVisibilityAndFrame()
        installGlobalClickMonitor()
    }

    private func closePanels() {
        isOpen = false
        removeGlobalClickMonitor()
        sidePanel?.orderOut(nil)
        mainPanel?.orderOut(nil)
        popoverState.drawer = .none
    }

    private func updateMainPanelFrame() {
        guard isOpen, let mainPanel, let mainHost else { return }
        mainHost.layoutSubtreeIfNeeded()
        let fitting = mainHost.fittingSize
        let panelW = mainCardWidth + shadowPad * 2
        let panelH = max(200, ceil(fitting.height))
        let screenMinY = (mainPanel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.minY ?? 0

        let originX = mainAnchorRight + shadowPad - panelW
        let originY = max(screenMinY + 4, (mainAnchorTop + shadowPad) - panelH)
        let nextFrame = NSRect(x: originX, y: originY, width: panelW, height: panelH)
        if mainPanel.frame != nextFrame {
            mainPanel.setFrame(nextFrame, display: true, animate: false)
        }
    }

    private func syncSidePanelVisibilityAndFrame() {
        guard isOpen, let sidePanel, let sideHost, let mainPanel else {
            self.sidePanel?.orderOut(nil)
            return
        }
        guard popoverState.drawer != .none else {
            sidePanel.orderOut(nil)
            return
        }

        sideHost.layoutSubtreeIfNeeded()
        let fitting = sideHost.fittingSize
        let cardW = popoverState.sidePanelWidth
        let panelW = cardW + shadowPad * 2
        let panelH = max(140, ceil(fitting.height))

        let screenVisible = (mainPanel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let mainCardVisibleLeft = mainPanel.frame.minX + shadowPad
        let mainCardVisibleRight = mainPanel.frame.maxX - shadowPad

        // Prefer opening immediately to the LEFT of the stationary main panel.
        // Only flip to the right if the status icon is near the far-left edge of the screen.
        var sideVisibleRight = mainCardVisibleLeft - cardGap
        if sideVisibleRight - cardW < screenVisible.minX + 8 {
            let sideVisibleLeft = mainCardVisibleRight + cardGap
            sideVisibleRight = min(sideVisibleLeft + cardW, screenVisible.maxX - 8)
        }

        let originX = sideVisibleRight + shadowPad - panelW
        let originY = max(screenVisible.minY + 4, (mainAnchorTop + shadowPad) - panelH)
        sidePanel.setFrame(NSRect(x: originX, y: originY, width: panelW, height: panelH), display: true, animate: false)
        if !sidePanel.isVisible {
            sidePanel.orderFront(nil)
        }
    }

    private func installGlobalClickMonitor() {
        removeGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePanels()
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }
}

// MARK: - Main Compact Card View (336px)

private struct ToneTapMainWindowView: View {
    @ObservedObject var engine: AudioTapEngine
    @ObservedObject var state: PopoverState
    @Environment(\\.colorScheme) private var systemScheme

    private var isDark: Bool {
        if state.themeOverride == "dark" { return true }
        if state.themeOverride == "light" { return false }
        return systemScheme == .dark
    }

    private var p: ToneTapPalette { ToneTapPalette(isDark: isDark) }

    var body: some View {
        mainCompactPopover
            .frame(width: 336)
            .padding(18)
            .fixedSize(horizontal: true, vertical: true)
            .preferredColorScheme(state.themeOverride == "dark" ? .dark : (state.themeOverride == "light" ? .light : nil))
    }

    // MARK: Main Compact Popover (336px)

    private var mainCompactPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.04, green: 0.40, blue: 0.90), Color(red: 0.23, green: 0.56, blue: 1.0)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 24, height: 24)
                    .overlay(
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                    )

                Text("ToneTap")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)

                Spacer()

                Button(action: {
                    engine.refreshDevices()
                    engine.refreshRunningApps()
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Refresh running apps and audio devices")

                Button(action: {
                    state.themeOverride = isDark ? "light" : "dark"
                }) {
                    Image(systemName: isDark ? "sun.max" : "moon")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isDark ? "Switch to light mode" : "Switch to dark mode")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(p.divider).frame(height: 1)

            // Actionable Error Banner (if CoreAudio permission missing)
            if let error = engine.lastError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Audio Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(p.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(p.amberSoft)
                Rectangle().fill(p.divider).frame(height: 1)
            }

            // System Output & Global Balance
            if let defaultDev = engine.defaultOutputDevice {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("System Output")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Button(action: {
                            state.showSystemDetails.toggle()
                        }) {
                            HStack(spacing: 2) {
                                Text(state.showSystemDetails ? "Less" : "Input & FX")
                                    .font(.system(size: 10.5, weight: .medium))
                                Image(systemName: state.showSystemDetails ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(p.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }

                    // Output Device Row
                    HStack(spacing: 6) {
                        Image(systemName: "headphones")
                            .font(.system(size: 11.5))
                            .foregroundStyle(p.textSecondary)
                        Menu {
                            ForEach(engine.outputDevices) { dev in
                                Button {
                                    engine.setDefaultOutputDevice(dev)
                                } label: {
                                    HStack {
                                        Text("\\(dev.name) (\\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))")
                                        if dev.uid == defaultDev.uid {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(defaultDev.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(p.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(p.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)

                        Text(engine.masterMuted ? "Muted" : "\\(Int((engine.masterVolume * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(p.textSecondary)
                            .monospacedDigit()
                            .frame(minWidth: 36, alignment: .trailing)
                    }

                    // Metadata subtitle
                    Text("\\(engine.softwareVolumeActive ? "Software volume active" : "Hardware volume") · \\(formatSampleRate(defaultDev.sampleRate))")
                        .font(.system(size: 10))
                        .foregroundStyle(p.textSecondary)
                        .padding(.leading, 18)

                    // Master Volume Slider
                    HStack(spacing: 8) {
                        Button(action: { engine.toggleMasterMute() }) {
                            Image(systemName: engine.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(engine.masterMuted ? p.danger : p.textSecondary)
                                .frame(width: 20, height: 20)
                                .background(engine.masterMuted ? p.dangerSoft : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)

                        SlimFaderSlider(
                            value: Binding(
                                get: { Double(engine.masterVolume) },
                                set: { engine.setMasterVolume(Float($0)) }
                            ),
                            range: 0...1.0,
                            muted: engine.masterMuted,
                            palette: p
                        )
                    }

                    // Global L/R Balance Slider
                    VStack(spacing: 2) {
                        HStack {
                            Text("Global Balance")
                                .font(.system(size: 10.5))
                                .foregroundStyle(p.textSecondary)
                            Spacer()
                            Button(balanceLabel(engine.masterBalance)) {
                                engine.setMasterBalance(0)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: abs(engine.masterBalance) >= 0.02 ? .medium : .regular, design: .monospaced))
                            .foregroundStyle(abs(engine.masterBalance) >= 0.02 ? p.accent : p.textSecondary)
                            .help("Click to center balance")
                        }
                        HStack(spacing: 8) {
                            Text("L")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 10)
                            SlimBalanceSlider(
                                value: Binding(
                                    get: { Double(engine.masterBalance) },
                                    set: { engine.setMasterBalance(Float($0)) }
                                ),
                                palette: p
                            )
                            Text("R")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 10)
                        }
                    }
                    .padding(.top, 2)

                    // Progressive Disclosure: Input & FX
                    if state.showSystemDetails, let inDev = engine.defaultInputDevice {
                        Rectangle().fill(p.divider).frame(height: 1).padding(.vertical, 2)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: "mic")
                                    .font(.system(size: 11))
                                    .foregroundStyle(p.textSecondary)
                                Menu {
                                    ForEach(engine.inputDevices) { dev in
                                        Button {
                                            engine.setDefaultInputDevice(dev)
                                        } label: {
                                            HStack {
                                                Text(dev.name)
                                                if dev.uid == inDev.uid { Image(systemName: "checkmark") }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(inDev.name)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(p.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(p.textSecondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
                                .menuIndicator(.hidden)
                                Text(engine.inputMuted ? "Muted" : "\\(Int((engine.inputVolume * 100).rounded()))%")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(p.textSecondary)
                            }
                            HStack(spacing: 8) {
                                Button(action: { engine.toggleInputMute() }) {
                                    Image(systemName: engine.inputMuted ? "mic.slash.fill" : "mic.fill")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(engine.inputMuted ? p.danger : p.textSecondary)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                SlimFaderSlider(
                                    value: Binding(
                                        get: { Double(engine.inputVolume) },
                                        set: { engine.setInputVolume(Float($0)) }
                                    ),
                                    range: 0...1.0,
                                    muted: engine.inputMuted,
                                    palette: p
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Rectangle().fill(p.divider).frame(height: 1)
            }

            // Applications List
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Applications")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Button(action: { engine.showOnlyPlayingApps.toggle() }) {
                        Text(engine.showOnlyPlayingApps ? "Playing only" : "All running")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(engine.showOnlyPlayingApps ? p.accent : p.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                let allApps = engine.displayedApps
                let visibleApps = state.showAllApps ? allApps : Array(allApps.prefix(4))
                let hiddenCount = max(0, allApps.count - 4)

                if allApps.isEmpty {
                    Text(engine.showOnlyPlayingApps ? "No apps currently outputting audio." : "No running applications detected.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(p.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 22)
                } else if state.showAllApps && visibleApps.count > 4 {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(visibleApps) { app in
                                compactAppRow(app)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .frame(height: 410)
                } else {
                    VStack(spacing: 4) {
                        ForEach(visibleApps) { app in
                            compactAppRow(app)
                        }
                    }
                    .padding(.horizontal, 8)
                }

                if hiddenCount > 0 {
                    Button(action: {
                        state.showAllApps.toggle()
                    }) {
                        Text(state.showAllApps ? "Show fewer apps" : "Show \\(hiddenCount) more \\(hiddenCount == 1 ? "app" : "apps")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(p.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 8)

            Rectangle().fill(p.divider).frame(height: 1)

            // Minimal 2-Button Footer (Matches Web Preview)
            HStack(spacing: 6) {
                footerButton(
                    icon: "cable.connector",
                    title: "Interfaces",
                    active: state.drawer == .interfaces
                ) {
                    state.drawer = state.drawer == .interfaces ? .none : .interfaces
                }

                footerButton(
                    icon: "slider.horizontal.below.rectangle",
                    title: "System",
                    active: state.drawer == .system
                ) {
                    state.drawer = state.drawer == .system ? .none : .system
                }
            }
            .padding(8)
        }
        .background(
            ZStack {
                VisualEffectGlass(material: .popover, blendingMode: .behindWindow, cornerRadius: 16)
                p.glassFill
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(p.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.50 : 0.18), radius: 14, x: 0, y: 6)
    }

    private func footerButton(icon: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(active ? Color.white : p.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(active ? p.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func compactAppRow(_ app: RunningAudioApp) -> some View {
        let s = engine.settings(for: app.bundleID)
        let isSelected: Bool = {
            if case .app(let id) = state.drawer { return id == app.bundleID }
            return false
        }()
        let maxGain: Double = s.overdriveEnabled ? 4.0 : 2.0
        let level = engine.appLevels[app.bundleID] ?? 0
        let isOverdrive = s.volume > 1.01 && !s.muted

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button(action: {
                    state.drawer = isSelected ? .none : .app(app.bundleID)
                }) {
                    HStack(spacing: 8) {
                        if let icon = app.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(p.controlBg)
                                .frame(width: 28, height: 28)
                                .overlay(Image(systemName: "app.fill").font(.system(size: 13)).foregroundStyle(p.textSecondary))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Text(app.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(isSelected ? p.accent : p.textPrimary)
                                    .lineLimit(1)
                                    .layoutPriority(1)
                                if isSelected {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(p.accent)
                                }
                            }
                            SegmentedLevelMeter(level: Double(level), muted: s.muted, palette: p)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text(s.muted ? "Muted" : "\\(Int((s.volume * 100).rounded()))%")
                    .font(.system(size: 11, weight: isOverdrive ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isOverdrive ? p.amber : p.textSecondary)
                    .monospacedDigit()
                    .fixedSize()

                Button(action: { engine.toggleMute(for: app) }) {
                    Image(systemName: s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(s.muted ? p.danger : p.textSecondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }

            SlimFaderSlider(
                value: Binding(
                    get: { Double(s.volume) },
                    set: { engine.updateVolume(for: app, gain: Float($0)) }
                ),
                range: 0...maxGain,
                muted: s.muted,
                unityMark: 1.0,
                palette: p
            )

            Text("\\(engine.deviceDisplayName(for: s.preferredOutputUID)) · \\(s.eqEnabled ? engine.presetDisplayName(for: s.eqPresetID) : "EQ off")")
                .font(.system(size: 10))
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isSelected ? p.accentSoft : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isSelected ? p.accent : Color.clear, lineWidth: 1)
        )
    }

    private func formatSampleRate(_ rate: Double) -> String {
        if rate >= 1000 {
            let khz = rate / 1000.0
            return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
        }
        return "\\(Int(rate)) Hz"
    }

    private func balanceLabel(_ value: Float) -> String {
        if abs(value) < 0.02 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \\(pct)%" : "R \\(pct)%"
    }
}

// MARK: - Independent Side Panel Window View

private struct ToneTapSideWindowView: View {
    @ObservedObject var engine: AudioTapEngine
    @ObservedObject var state: PopoverState
    @Environment(\\.colorScheme) private var systemScheme

    @State private var newPresetName: String = ""
    @State private var presetError: String?

    private var isDark: Bool {
        if state.themeOverride == "dark" { return true }
        if state.themeOverride == "light" { return false }
        return systemScheme == .dark
    }

    private var p: ToneTapPalette { ToneTapPalette(isDark: isDark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch state.drawer {
            case .app(let bundleID):
                if let app = engine.runningApps.first(where: { $0.bundleID == bundleID }) {
                    perAppPanel(app)
                }
            case .interfaces:
                interfacesPanel
            case .system:
                systemPanel
            case .none:
                EmptyView()
            }
        }
        .frame(width: max(340, state.sidePanelWidth))
        .background(
            ZStack {
                VisualEffectGlass(material: .popover, blendingMode: .behindWindow, cornerRadius: 16)
                p.glassFill
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(p.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.50 : 0.18), radius: 14, x: 0, y: 6)
        .padding(18)
        .fixedSize(horizontal: true, vertical: true)
        .preferredColorScheme(state.themeOverride == "dark" ? .dark : (state.themeOverride == "light" ? .light : nil))
        .onChange(of: state.drawer) { _, _ in
            presetError = nil
        }
    }

    // MARK: Unified Per-App Routing & 10-Band EQ Panel

    @ViewBuilder
    private func perAppPanel(_ app: RunningAudioApp) -> some View {
        let s = engine.settings(for: app.bundleID)

        // Header
        HStack(spacing: 10) {
            if let icon = app.icon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(app.displayName)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                Text("Routing & 10-band equalizer")
                    .font(.system(size: 10.5))
                    .foregroundStyle(p.textSecondary)
            }
            Spacer()
            Button(action: { state.drawer = .none }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        Rectangle().fill(p.divider).frame(height: 1)

        // Routing Section
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Routing")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
                Spacer()
                Button(action: {
                    engine.updateSettings(for: app.bundleID) { $0.pinned.toggle() }
                    engine.refreshRunningApps()
                }) {
                    Image(systemName: s.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 10.5))
                        .foregroundStyle(s.pinned ? p.accent : p.textSecondary)
                        .frame(width: 24, height: 22)
                        .background(s.pinned ? p.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Pin app to top of list")
            }

            // Streamlined Output Routing Dropdown
            let selectedLabel: String = {
                if s.preferredOutputUID == "default" {
                    return "System Default (\\(engine.defaultOutputDevice?.name ?? "Default"))"
                }
                if let dev = engine.outputDevices.first(where: { $0.uid == s.preferredOutputUID }) {
                    return "\\(dev.name) · \\(dev.transport) (\\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))"
                }
                return "Disconnected Device"
            }()

            Menu {
                Button {
                    engine.routeApp(app, toDeviceUID: "default")
                } label: {
                    HStack {
                        Text("System Default (\\(engine.defaultOutputDevice?.name ?? "Default"))")
                        if s.preferredOutputUID == "default" { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(engine.outputDevices) { dev in
                    Button {
                        engine.routeApp(app, toDeviceUID: dev.uid)
                    } label: {
                        HStack {
                            Text("\\(dev.name) · \\(dev.transport) (\\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))")
                            if s.preferredOutputUID == dev.uid { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(selectedLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                }
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.border, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)

            // Quick Per-App Toggles
            HStack(spacing: 6) {
                Button(action: {
                    engine.updateSettings(for: app.bundleID) {
                        $0.overdriveEnabled.toggle()
                        if !$0.overdriveEnabled && $0.volume > 2.0 { $0.volume = 2.0 }
                    }
                }) {
                    Text(s.overdriveEnabled ? "Overdrive 400%" : "Overdrive Off")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.overdriveEnabled ? p.amber : p.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(s.overdriveEnabled ? p.amberSoft : p.controlBg, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button(action: {
                    engine.updateSettings(for: app.bundleID) { $0.magicBoost.toggle() }
                }) {
                    Text("Magic Boost")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.magicBoost ? p.accent : p.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(s.magicBoost ? p.accentSoft : p.controlBg, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Spacer()

                Text(s.muted ? "Muted (\\(Int((s.volume * 100).rounded()))%)" : "\\(Int((s.volume * 100).rounded()))% · \\(formatDbLabel(Double(s.volume)))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(p.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)

        Rectangle().fill(p.divider).frame(height: 1)

        // 10-Band Equalizer Section
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("10-Band Equalizer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
                Spacer()
                Button(action: { engine.resetAppEQ(app) }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Flat")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(p.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button(action: {
                    engine.updateSettings(for: app.bundleID) { $0.eqEnabled.toggle() }
                }) {
                    Text(s.eqEnabled ? "EQ On" : "Bypass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.eqEnabled ? Color.white : p.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(s.eqEnabled ? p.accent : p.controlHover, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            // Interactive Frequency Response Curve Canvas
            EqCurveCanvas(
                bands: s.bandsDB,
                preampDB: s.preampDB,
                enabled: s.eqEnabled,
                highPassHz: s.highPassHz,
                palette: p,
                onBandChange: { idx, db in
                    engine.updateSettings(for: app.bundleID) {
                        if $0.bandsDB.count < 10 { $0.bandsDB = Array(repeating: 0, count: 10) }
                        $0.bandsDB[idx] = db
                        $0.eqPresetID = "custom-modified"
                    }
                }
            )
            .frame(height: 112)
            .padding(8)
            .background(p.recessedBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.subtleBorder, lineWidth: 1))

            // 11 Vertical EQ Sliders (Preamp + 10 bands)
            HStack(alignment: .center, spacing: 2) {
                VerticalEqFader(
                    label: "Pre",
                    value: Binding(
                        get: { Double(s.preampDB) },
                        set: { val in
                            engine.updateSettings(for: app.bundleID) {
                                $0.preampDB = Float(val)
                                $0.eqPresetID = "custom-modified"
                            }
                        }
                    ),
                    accentValue: false,
                    palette: p
                )

                Rectangle()
                    .fill(p.divider)
                    .frame(width: 1, height: 112)
                    .padding(.horizontal, 3)

                ForEach(0..<10, id: \\.self) { idx in
                    let val = idx < s.bandsDB.count ? s.bandsDB[idx] : 0
                    VerticalEqFader(
                        label: freqLabel(EQProcessor.frequencies[idx]),
                        value: Binding(
                            get: { Double(val) },
                            set: { nextVal in
                                engine.updateSettings(for: app.bundleID) {
                                    if $0.bandsDB.count < 10 { $0.bandsDB = Array(repeating: 0, count: 10) }
                                    $0.bandsDB[idx] = Float(nextVal)
                                    $0.eqPresetID = "custom-modified"
                                }
                            }
                        ),
                        accentValue: abs(val) > 0.1,
                        palette: p
                    )
                }
            }

            Rectangle().fill(p.divider).frame(height: 1)

            // Streamlined Preset Dropdown + Save Custom
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("Preset")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(p.textSecondary)

                    let activePresetName: String = {
                        if let found = engine.allPresets.first(where: { $0.id == s.eqPresetID }) {
                            return found.name
                        }
                        return "Custom (Modified)"
                    }()

                    Menu {
                        if !engine.customPresets.isEmpty {
                            Section("Custom Presets") {
                                ForEach(engine.customPresets) { preset in
                                    Button {
                                        engine.applyPreset(preset, to: app)
                                    } label: {
                                        HStack {
                                            Text(preset.name)
                                            if s.eqPresetID == preset.id { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            }
                        }
                        Section("Built-in Presets") {
                            ForEach(engine.builtInPresets) { preset in
                                Button {
                                    engine.applyPreset(preset, to: app)
                                } label: {
                                    HStack {
                                        Text(preset.name)
                                        if s.eqPresetID == preset.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text(activePresetName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(p.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(p.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.border, lineWidth: 1))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)

                    if engine.customPresets.contains(where: { $0.id == s.eqPresetID }) {
                        Button(action: { engine.deleteCustomPreset(id: s.eqPresetID) }) {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 30, height: 30)
                                .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Delete selected custom preset")
                    }
                }

                HStack(spacing: 8) {
                    TextField("Save curve as preset...", text: $newPresetName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.border, lineWidth: 1))
                        .onSubmit { savePreset(for: app) }

                    Button(action: { savePreset(for: app) }) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 10.5))
                            Text("Save")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(p.accent, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }

                if let presetError {
                    Text(presetError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Rectangle().fill(p.divider).frame(height: 1)

            // High-Pass & App Pan
            HStack(spacing: 14) {
                VStack(spacing: 3) {
                    HStack {
                        Text("High-Pass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Text(s.highPassHz <= 20.5 ? "Off" : "\\(Int(s.highPassHz)) Hz")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(p.textPrimary)
                    }
                    SlimFaderSlider(
                        value: Binding(
                            get: { Double(s.highPassHz) },
                            set: { val in
                                engine.updateSettings(for: app.bundleID) { $0.highPassHz = Float(val) }
                            }
                        ),
                        range: 20...240,
                        muted: false,
                        palette: p
                    )
                }

                VStack(spacing: 3) {
                    HStack {
                        Text("App Pan")
                            .font(.system(size: 10.5))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Button(balanceLabel(s.stereoPan)) {
                            engine.updateSettings(for: app.bundleID) { $0.stereoPan = 0 }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(abs(s.stereoPan) >= 0.02 ? p.accent : p.textPrimary)
                    }
                    SlimBalanceSlider(
                        value: Binding(
                            get: { Double(s.stereoPan) },
                            set: { val in
                                engine.updateSettings(for: app.bundleID) { $0.stereoPan = Float(val) }
                            }
                        ),
                        palette: p
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: Audio Interfaces Panel

    private var interfacesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Audio Interfaces")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)
                Spacer()
                Button(action: { state.drawer = .none }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(p.divider).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                Text("External USB interfaces without native macOS volume control (such as the M-Audio AIR 192|4) automatically engage ToneTap's CoreAudio software volume, mute, and L/R balance.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(p.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 0) {
                    ForEach(Array(engine.outputDevices.enumerated()), id: \\.element.id) { idx, dev in
                        if idx > 0 { Rectangle().fill(p.divider).frame(height: 1) }
                        let swActive = !dev.hasHardwareVolume || engine.isSoftwareVolumeForced(for: dev)
                        let routed = engine.countAppsRouted(to: dev)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Image(systemName: dev.transport == "USB" ? "cable.connector" : "speaker.wave.2")
                                    .font(.system(size: 12))
                                    .foregroundStyle(p.textSecondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dev.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(p.textPrimary)
                                    Text("\\(dev.transport) · \\(dev.outputChannels)ch · \\(routed) \\(routed == 1 ? "app" : "apps")\\(dev.isDefault ? " · Default" : "")")
                                        .font(.system(size: 10))
                                        .foregroundStyle(p.textSecondary)
                                }
                                Spacer()
                                Text(formatSampleRate(dev.sampleRate))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(p.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(p.controlBg, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.subtleBorder, lineWidth: 1))
                            }

                            HStack {
                                Toggle(isOn: Binding(
                                    get: { swActive },
                                    set: { engine.setForceSoftwareVolume($0, for: dev) }
                                )) {
                                    Text(dev.hasHardwareVolume ? "Force software volume override" : "Software volume active (no hardware control)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(p.textSecondary)
                                }
                                .toggleStyle(.checkbox)
                                .controlSize(.mini)
                                .disabled(!dev.hasHardwareVolume)

                                Spacer()

                                if !dev.isDefault {
                                    Button("Set default") {
                                        engine.setDefaultOutputDevice(dev)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(p.accent)
                                }
                            }
                        }
                        .padding(12)
                    }
                }
                .background(p.controlBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.subtleBorder, lineWidth: 1))
            }
            .padding(14)
        }
    }

    // MARK: System & Session Panel

    private var systemPanel: some View {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("System")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)
                Spacer()
                Button(action: { state.drawer = .none }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(p.divider).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("macOS Version")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Text("macOS \\(v.majorVersion).\\(v.minorVersion)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p.textPrimary)
                }

                HStack {
                    Text("Active Process Taps")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Text("\\(engine.activeTapCount)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p.textPrimary)
                }

                HStack(spacing: 12) {
                    Text("Appearance")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    ThemeSegmentedControl(selection: $state.themeOverride, palette: p)
                }

                Rectangle().fill(p.divider).frame(height: 1)

                Button(action: {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }) {
                    HStack {
                        Image(systemName: "lock.shield")
                        Text("Open System Audio Recording Privacy")
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(p.textPrimary)
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.subtleBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button(action: {
                    engine.shutdownAllTaps()
                    NSApp.terminate(nil)
                }) {
                    Text("Quit ToneTap")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(p.danger)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(p.dangerSoft, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.danger.opacity(0.28), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        }
    }

    // MARK: Helpers

    private func savePreset(for app: RunningAudioApp) {
        if let err = engine.saveCustomPreset(name: newPresetName, from: app) {
            presetError = err
        } else {
            newPresetName = ""
            presetError = nil
        }
    }

    private func balanceLabel(_ value: Float) -> String {
        if abs(value) < 0.02 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \\(pct)%" : "R \\(pct)%"
    }

    private func formatSampleRate(_ rate: Double) -> String {
        if rate >= 1000 {
            let khz = rate / 1000.0
            return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
        }
        return "\\(Int(rate)) Hz"
    }

    private func formatDbLabel(_ linear: Double) -> String {
        if linear <= 0.0001 { return "-∞ dB" }
        let db = 20.0 * log10(linear)
        if abs(db) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", db)
    }

    private func freqLabel(_ freq: Double) -> String {
        freq >= 1000 ? "\\(Int(freq / 1000))k" : "\\(Int(freq))"
    }
}

// MARK: - Custom Native Controls (Matching Web Preview)

private struct ThemeSegmentedControl: View {
    @Binding var selection: String
    let palette: ToneTapPalette

    private let options: [(id: String, label: String)] = [
        ("dark", "Dark"),
        ("light", "Light"),
        ("system", "System"),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \\.id) { option in
                let isSelected = selection == option.id
                Button(action: { selection = option.id }) {
                    Text(option.label)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : palette.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? palette.accent : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(palette.recessedBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.subtleBorder, lineWidth: 1)
        )
    }
}

private struct VisualEffectGlass: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    var cornerRadius: CGFloat = 16

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.layer?.cornerRadius = cornerRadius
        nsView.layer?.cornerCurve = .continuous
        nsView.layer?.masksToBounds = true
    }
}

private struct SegmentedLevelMeter: View {
    let level: Double
    let muted: Bool
    let palette: ToneTapPalette
    private let segments = 8

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \\.self) { i in
                let threshold = Double(i + 1) / Double(segments)
                let active = !muted && level >= (threshold * 0.85)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(active ? (i >= 7 ? palette.amber : palette.accent) : palette.track)
                    .frame(width: 6, height: 3.5)
            }
        }
    }
}

private struct SlimFaderSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let muted: Bool
    var unityMark: Double? = nil
    let palette: ToneTapPalette

    private var span: Double { max(0.0001, range.upperBound - range.lowerBound) }
    private var fraction: Double { max(0, min(1, (value - range.lowerBound) / span)) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thumbSize: CGFloat = 14
            let trackH: CGFloat = 4.5
            let usable = max(1, w - thumbSize)
            let thumbX = usable * CGFloat(fraction)
            let isOver = unityMark.map { value > $0 + 0.01 } ?? false
            let fillColor = muted ? Color.gray.opacity(0.45) : (isOver ? palette.amber : palette.accent)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.track)
                    .frame(height: trackH)
                    .padding(.horizontal, thumbSize / 2)

                Capsule()
                    .fill(fillColor)
                    .frame(width: max(0, thumbX + thumbSize / 2 - 4), height: trackH)
                    .padding(.leading, thumbSize / 2)

                if let unity = unityMark, unity < range.upperBound {
                    let uFrac = (unity - range.lowerBound) / span
                    Rectangle()
                        .fill(palette.textSecondary.opacity(0.55))
                        .frame(width: 1.5, height: 9)
                        .offset(x: thumbSize / 2 + usable * CGFloat(uFrac) - 0.75)
                }

                Circle()
                    .fill(palette.thumb)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let clamped = max(0, min(1, (gesture.location.x - thumbSize / 2) / usable))
                        value = range.lowerBound + Double(clamped) * span
                    }
            )
        }
        .frame(height: 18)
    }
}

private struct SlimBalanceSlider: View {
    @Binding var value: Double // -1 ... +1
    let palette: ToneTapPalette

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thumbSize: CGFloat = 14
            let usable = max(1, w - thumbSize)
            let frac = max(0, min(1, (value + 1.0) / 2.0))
            let centerX = thumbSize / 2 + usable / 2
            let thumbX = usable * CGFloat(frac)
            let fillStart = min(centerX, thumbX + thumbSize / 2)
            let fillWidth = abs((thumbX + thumbSize / 2) - centerX)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.track)
                    .frame(height: 4)
                    .padding(.horizontal, thumbSize / 2)

                if fillWidth > 1 {
                    Capsule()
                        .fill(palette.accent)
                        .frame(width: fillWidth, height: 4)
                        .offset(x: fillStart)
                }

                Rectangle()
                    .fill(palette.textSecondary.opacity(0.55))
                    .frame(width: 1.5, height: 9)
                    .offset(x: centerX - 0.75)

                Circle()
                    .fill(palette.thumb)
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let clamped = max(0, min(1, (gesture.location.x - thumbSize / 2) / usable))
                        let raw = Double(clamped) * 2.0 - 1.0
                        value = abs(raw) < 0.04 ? 0.0 : raw
                    }
            )
            .highPriorityGesture(
                TapGesture(count: 2).onEnded {
                    value = 0.0
                }
            )
        }
        .frame(height: 18)
    }
}

private struct VerticalEqFader: View {
    let label: String
    @Binding var value: Double
    let accentValue: Bool
    let palette: ToneTapPalette

    private var readout: String {
        let rounded = (value * 2).rounded() / 2
        if abs(rounded) < 0.05 { return "0" }
        let formatted = rounded.truncatingRemainder(dividingBy: 1) == 0 ? "\\(Int(rounded))" : String(format: "%.1f", rounded)
        return rounded > 0 ? "+\\(formatted)" : formatted
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(readout)
                .font(.system(size: 9, weight: accentValue ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(accentValue ? palette.accent : palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            GeometryReader { geo in
                let h = geo.size.height
                let w = geo.size.width
                let capH: CGFloat = 10
                let usable = max(1, h - capH)
                let norm = max(0, min(1, (12.0 - value) / 24.0))
                let capY = usable * CGFloat(norm)

                ZStack(alignment: .top) {
                    Capsule()
                        .fill(palette.track)
                        .frame(width: 4, height: h - capH)
                        .offset(y: capH / 2)

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(palette.thumb)
                        .frame(width: 18, height: capH)
                        .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.black.opacity(0.30), lineWidth: 0.75))
                        .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
                        .offset(y: capY)
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let clamped = max(0, min(1, (gesture.location.y - capH / 2) / usable))
                            let raw = 12.0 - Double(clamped) * 24.0
                            value = (raw * 2).rounded() / 2
                        }
                )
                .highPriorityGesture(
                    TapGesture(count: 2).onEnded {
                        value = 0
                    }
                )
            }
            .frame(height: 88)

            Text(label)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct EqCurveCanvas: View {
    let bands: [Float]
    let preampDB: Float
    let enabled: Bool
    let highPassHz: Float
    let palette: ToneTapPalette
    let onBandChange: (Int, Float) -> Void

    @State private var draggingBand: Int?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let padL: CGFloat = 24
            let padR: CGFloat = 8
            let padT: CGFloat = 8
            let padB: CGFloat = 16
            let plotW = max(1, w - padL - padR)
            let plotH = max(1, h - padT - padB)
            let zeroY = padT + plotH * 0.5

            ZStack {
                Canvas { ctx, _ in
                    let gridDBs: [Double] = [12, 6, 0, -6, -12]
                    for db in gridDBs {
                        let y = padT + CGFloat((15.0 - db) / 30.0) * plotH
                        var line = Path()
                        line.move(to: CGPoint(x: padL, y: y))
                        line.addLine(to: CGPoint(x: w - padR, y: y))
                        ctx.stroke(
                            line,
                            with: .color(db == 0 ? palette.textSecondary.opacity(0.35) : palette.textSecondary.opacity(0.14)),
                            style: StrokeStyle(lineWidth: db == 0 ? 1 : 0.75, dash: db == 0 ? [] : [3, 3])
                        )
                        if db == 12 || db == 6 || db == 0 || db == -6 || db == -12 {
                            let label = db > 0 ? "+\\(Int(db))" : "\\(Int(db))"
                            ctx.draw(
                                Text(label).font(.system(size: 7.5, design: .monospaced)).foregroundColor(palette.textSecondary),
                                at: CGPoint(x: 11, y: y)
                            )
                        }
                    }

                    // Frequency labels
                    for freq in EQProcessor.frequencies {
                        let x = padL + CGFloat(freqToNorm(freq)) * plotW
                        let label = freq >= 1000 ? "\\(Int(freq / 1000))k" : "\\(Int(freq))"
                        ctx.draw(
                            Text(label).font(.system(size: 7.5, design: .monospaced)).foregroundColor(palette.textSecondary),
                            at: CGPoint(x: x, y: h - 6)
                        )
                    }

                    // Smooth curve
                    let steps = 72
                    var curvePath = Path()
                    for i in 0...steps {
                        let norm = Double(i) / Double(steps)
                        let freq = 20.0 * pow(1000.0, norm)
                        let db = computeResponseDB(freq: freq)
                        let px = padL + CGFloat(norm) * plotW
                        let py = padT + CGFloat((15.0 - max(-15.0, min(15.0, db))) / 30.0) * plotH
                        if i == 0 { curvePath.move(to: CGPoint(x: px, y: py)) }
                        else { curvePath.addLine(to: CGPoint(x: px, y: py)) }
                    }

                    var fillPath = curvePath
                    fillPath.addLine(to: CGPoint(x: padL + plotW, y: zeroY))
                    fillPath.addLine(to: CGPoint(x: padL, y: zeroY))
                    fillPath.closeSubpath()

                    let curveColor = enabled ? palette.accent : Color.gray.opacity(0.6)
                    ctx.fill(fillPath, with: .linearGradient(
                        Gradient(colors: [curveColor.opacity(enabled ? 0.28 : 0.08), curveColor.opacity(0.02)]),
                        startPoint: CGPoint(x: 0, y: padT),
                        endPoint: CGPoint(x: 0, y: padT + plotH)
                    ))
                    ctx.stroke(curvePath, with: .color(curveColor), lineWidth: 1.75)

                    // Interactive nodes
                    for idx in 0..<EQProcessor.frequencies.count {
                        let freq = EQProcessor.frequencies[idx]
                        let bandDB = idx < bands.count ? Double(bands[idx]) : 0
                        let x = padL + CGFloat(freqToNorm(freq)) * plotW
                        let y = padT + CGFloat((15.0 - max(-15.0, min(15.0, enabled ? bandDB : 0))) / 30.0) * plotH
                        let r: CGFloat = draggingBand == idx ? 5.0 : 3.5
                        let nodeRect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                        ctx.fill(Path(ellipseIn: nodeRect), with: .color(palette.isDark ? Color(red: 0.09, green: 0.1, blue: 0.13) : .white))
                        ctx.stroke(Path(ellipseIn: nodeRect), with: .color(curveColor), lineWidth: 1.75)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let idx = draggingBand ?? nearestBandIndex(x: gesture.location.x, padL: padL, plotW: plotW)
                        draggingBand = idx
                        let normY = (gesture.location.y - padT) / plotH
                        let rawDB = 15.0 - Double(normY) * 30.0
                        let clamped = max(-12.0, min(12.0, (rawDB * 2.0).rounded() / 2.0))
                        onBandChange(idx, Float(clamped))
                    }
                    .onEnded { _ in
                        draggingBand = nil
                    }
            )
        }
    }

    private func freqToNorm(_ freq: Double) -> Double {
        let clamped = max(20.0, min(20000.0, freq))
        return log10(clamped / 20.0) / 3.0
    }

    private func nearestBandIndex(x: CGFloat, padL: CGFloat, plotW: CGFloat) -> Int {
        var bestIdx = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (idx, freq) in EQProcessor.frequencies.enumerated() {
            let bx = padL + CGFloat(freqToNorm(freq)) * plotW
            let dist = abs(x - bx)
            if dist < bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func computeResponseDB(freq: Double) -> Double {
        guard enabled else { return 0 }
        var total = Double(preampDB)
        let logF = log2(freq)
        for (idx, center) in EQProcessor.frequencies.enumerated() {
            let g = idx < bands.count ? Double(bands[idx]) : 0
            if abs(g) < 0.01 { continue }
            let d = logF - log2(center)
            total += g * exp(-(d * d) / 0.72)
        }
        if highPassHz > 20.5 && freq < Double(highPassHz) * 2.0 {
            let ratio = max(0.05, freq / Double(highPassHz))
            if ratio < 1.0 {
                total += 20.0 * log10(ratio * ratio)
            }
        }
        return max(-15.0, min(15.0, total))
    }
}

/// Built-in & exported EQ presets (${customPresets.length} custom presets).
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

Native Swift 6 menu bar application matching ToneTap's compact frosted-glass design with zero kernel extensions.

## What It Does
- **Dual Transparent Floating Panels**: Native \`NSStatusItem\` managing two independent borderless \`NSPanel\` windows—no outer system backdrop rectangle, and the \`336px\` main card stays pinned beneath the menu bar icon whenever an app, **Interfaces**, or **System** panel opens to its left.
- **Matching Frosted-Glass UI**: Slim custom faders with unity/center detents and double-click reset, live 8-segment LED level meters, Dark / Light / System theme toggle with synced \`NSWindow.appearance\`, global L/R balance, and \`Esc\` / click-outside dismissal.
- **Live Running App Detection & Attribution**: Automatically discovers real running apps via \`NSWorkspace\` and CoreAudio's \`kAudioHardwarePropertyProcessObjectList\`, and resolves helper/sub-process audio streams (such as Chrome PWAs, Electron helpers, and WebKit) back to their owning app name and icon.
- **Live CoreAudio Devices**: Lists connected output & input devices (including external USB interfaces like **M-Audio AIR 192|4** and **Focusrite Scarlett 2i2**), detecting hardware volume support automatically.
- **Per-App Routing & 10-Band EQ**: Click any app to open its side panel with streamlined Routing & Preset dropdowns, an interactive SwiftUI \`Canvas\` frequency response curve, 11 vertical faders (\`Pre\` + \`32\`–\`16k\`), High-Pass Filter, App Pan, Overdrive (400%), Magic Boost, and custom presets.

## Build & Run
\`\`\`bash
bash build-app.sh
open ToneTap.app
\`\`\`

Grant **System Audio Recording** permission when prompted.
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
      summary: 'Live running apps, CoreAudio input/output devices, Process Taps & peak metering',
      content: audioTapEngine,
    },
    {
      filename: 'EQProcessor.swift',
      path: 'Sources/ToneTap/EQProcessor.swift',
      language: 'swift',
      summary: 'Real-time 10-band vDSP_biquad EQ, HPF, balance & peak metering',
      content: eqProcessor,
    },
    {
      filename: 'ToneTapApp.swift',
      path: 'Sources/ToneTap/ToneTapApp.swift',
      language: 'swift',
      summary: 'Custom frosted-glass SwiftUI UI matching the web preview (slim faders, LED meters, interactive EQ curve, attached side panel)',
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
      summary: 'Builds, packages, and ad-hoc signs ToneTap.app',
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

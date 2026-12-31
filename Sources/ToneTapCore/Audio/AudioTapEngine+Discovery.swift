import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Device & App Discovery, Attribution & CoreAudio Helpers

extension AudioTapEngine {
    // MARK: - Device & App Discovery

    public func refreshDevices() {
        let previousDefaultOutput = defaultOutputDevice
        let systemObj = AudioObjectID(kAudioObjectSystemObject)
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(systemObj, &devicesAddr, 0, nil, &dataSize)
        var deviceIDs: [AudioObjectID] = []
        var deviceQueryError: String?
        switch DeviceRefreshPolicy.sizeOutcome(status: sizeStatus, dataSize: dataSize) {
        case .failed(let status):
            deviceQueryError = "Failed to query audio devices (OSStatus \(status))."
        case .empty:
            deviceIDs = []
        case .fetch(let count):
            var list = [AudioObjectID](repeating: 0, count: count)
            var fetchDataSize = dataSize
            let fetchStatus = AudioObjectGetPropertyData(systemObj, &devicesAddr, 0, nil, &fetchDataSize, &list)
            switch DeviceRefreshPolicy.fetchOutcome(status: fetchStatus, deviceIDs: list) {
            case .devices(let fetched):
                deviceIDs = fetched
            case .empty:
                deviceIDs = []
            case .failed(let status):
                deviceQueryError = "Failed to query audio devices (OSStatus \(status))."
            }
        }
        if let deviceQueryError {
            logger.error("Device refresh query failed: \(deviceQueryError, privacy: .public); treating device list as empty")
            deviceQueryErrorMessage = deviceQueryError
            lastError = deviceQueryError
        } else if let previousMessage = deviceQueryErrorMessage {
            deviceQueryErrorMessage = nil
            if lastError == previousMessage {
                lastError = nil
            }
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
                let capability = probeHardwareVolumeCapability(devID)
                outputs.append(OutputAudioDevice(
                    objectID: devID,
                    uid: uid,
                    name: name,
                    transport: transport,
                    sampleRate: sampleRate,
                    outputChannels: outChannels,
                    hardwareVolumeMechanisms: capability.mechanisms,
                    hardwareMuteElement: probeHardwareMuteElement(devID, capability: capability),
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
                    inputVolumeElements: probeInputVolumeElements(devID),
                    hardwareMuteElement: probeInputMuteElement(devID),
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

        let newDefaultOutput = outputs.first(where: { $0.isDefault }) ?? outputs.first
        if hardwareIdentityChanged(from: previousDefaultOutput, to: newDefaultOutput) {
            selectedHardwareVolumeMechanism = nil
            hardwareEchoSuppressor.reset()
        }

        if outputDevices != outputs {
            outputDevices = outputs
        }
        if inputDevices != inputs {
            inputDevices = inputs
        }
        if defaultOutputDevice != newDefaultOutput {
            defaultOutputDevice = newDefaultOutput
        }
        let newDefaultInput = inputs.first(where: { $0.isDefault }) ?? inputs.first
        if defaultInputDevice != newDefaultInput {
            defaultInputDevice = newDefaultInput
        }
        updateSoftwareVolumeMode()
        updateSampleRateObservers()
    }

    /// Updates output default flags from cached capabilities. Returns false if
    /// the new default is unknown to the cache and a full refresh is required.
    func refreshDefaultOutputFlagsFromCache() -> Bool {
        let defaultID = getDefaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
        guard let updated = DefaultDeviceRefreshPolicy.updateOutputDevices(
            outputDevices,
            defaultObjectID: defaultID
        ) else {
            return false
        }
        let previousDefault = defaultOutputDevice
        let newDefault = updated.first(where: { $0.isDefault })
        if outputDevices != updated {
            outputDevices = updated
        }
        if defaultOutputDevice != newDefault {
            defaultOutputDevice = newDefault
        }
        if hardwareIdentityChanged(from: previousDefault, to: newDefault) {
            selectedHardwareVolumeMechanism = nil
            hardwareEchoSuppressor.reset()
        }
        return true
    }

    /// Updates input default flags from the cached device list without
    /// re-probing volume/mute/channel capabilities.
    func refreshDefaultInputFlagsFromCache() -> Bool {
        let defaultID = getDefaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
        guard let updated = DefaultDeviceRefreshPolicy.updateInputDevices(
            inputDevices,
            defaultObjectID: defaultID
        ) else {
            return false
        }
        let newDefault = updated.first(where: { $0.isDefault })
        if inputDevices != updated {
            inputDevices = updated
        }
        if defaultInputDevice != newDefault {
            defaultInputDevice = newDefault
        }
        return true
    }

    public func refreshRunningApps() {
        let myPID = getpid()
        let allAudioProcesses = queryAudioProcessObjects()
        var livePIDs: [AudioObjectID: pid_t] = [:]
        for proc in allAudioProcesses where proc.objectID != AudioObjectID(kAudioObjectUnknown) && proc.pid > 0 {
            livePIDs[proc.objectID] = proc.pid
        }
        liveAudioProcessPIDs = livePIDs
        if let ownProcess = allAudioProcesses.first(where: { $0.pid == myPID }) {
            ownProcessObjectID = ownProcess.objectID
        }
        let audioProcesses = allAudioProcesses.filter { $0.pid != myPID }
        let discovered = audioProcesses.map {
            DiscoveredAudioProcess(
                objectID: $0.objectID,
                pid: $0.pid,
                bundleID: $0.bundleID,
                isPlaying: $0.isPlaying
            )
        }

        var regularAppByBundle: [String: NSRunningApplication] = [:]
        var nextPresentationCache: [String: CachedAppPresentation] = [:]
        var byBundle: [String: RunningAudioApp] = [:]

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != myPID,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != Bundle.main.bundleIdentifier,
                  regularAppByBundle[bundleID] == nil else {
                continue
            }
            regularAppByBundle[bundleID] = app
            let presentation: CachedAppPresentation
            if let cached = appPresentationCache[bundleID], cached.pid == app.processIdentifier {
                presentation = cached
            } else {
                presentation = CachedAppPresentation(
                    pid: app.processIdentifier,
                    displayName: cleanDisplayName(app.localizedName ?? friendlyNameFromBundleID(bundleID)),
                    icon: app.icon
                )
            }
            nextPresentationCache[bundleID] = presentation
            byBundle[bundleID] = RunningAudioApp(
                bundleID: bundleID,
                pid: presentation.pid,
                displayName: presentation.displayName,
                icon: presentation.icon,
                processObjectIDs: [],
                isPlayingAudio: false
            )
        }
        appPresentationCache = nextPresentationCache

        // Attribute each audio process to exactly one owner: its own regular app,
        // an app with the same bundle ID, an owning app resolved from helper/ancestor
        // information, or a standalone fallback entry for unattributed processes.
        // Resolved owners are cached by process object so icon/bundle/ancestor walks
        // only run when the process list actually changes.
        var ownerByObjectID: [AudioObjectID: String] = [:]
        var fallbackOwnerMetadata: [String: (pid: pid_t, displayName: String, icon: NSImage?)] = [:]
        var nextProcessOwnerCache: [AudioObjectID: CachedProcessOwner] = [:]

        // Ownership can change when a regular app launches/terminates or the
        // CoreAudio process list changes. Between those events (e.g. repeated
        // playback-state polls), reuse the resolved owner metadata.
        let ownerCacheSignature = ProcessOwnerCacheSignature(
            apps: regularAppByBundle.keys.sorted().map { bundleID in
                ProcessOwnerAppKey(
                    bundleID: bundleID,
                    pid: regularAppByBundle[bundleID]?.processIdentifier ?? 0
                )
            },
            processes: audioProcesses
                .sorted { $0.objectID < $1.objectID }
                .map {
                    ProcessOwnerProcessKey(
                        objectID: $0.objectID,
                        pid: $0.pid,
                        bundleID: $0.bundleID
                    )
                }
        )
        let canReuseOwnerCache = ownerCacheSignature == processOwnerCacheSignature

        for proc in audioProcesses where proc.objectID != AudioObjectID(kAudioObjectUnknown) {
            // Check the bundle ID already reported by CoreAudio before doing an
            // AppKit NSRunningApplication lookup for every process.
            if let bid = proc.bundleID, !bid.isEmpty, byBundle[bid] != nil {
                ownerByObjectID[proc.objectID] = bid
                continue
            }

            if let running = NSRunningApplication(processIdentifier: proc.pid),
               running.activationPolicy == .regular,
               let bid = running.bundleIdentifier,
               !bid.isEmpty,
               byBundle[bid] != nil {
                ownerByObjectID[proc.objectID] = bid
                continue
            }

            if canReuseOwnerCache,
               let cached = processOwnerCache[proc.objectID],
               cached.pid == proc.pid,
               cached.sourceBundleID == proc.bundleID {
                ownerByObjectID[proc.objectID] = cached.ownerBundleID
                if byBundle[cached.ownerBundleID] == nil, fallbackOwnerMetadata[cached.ownerBundleID] == nil {
                    fallbackOwnerMetadata[cached.ownerBundleID] = (
                        cached.fallbackPid,
                        cached.fallbackDisplayName,
                        cached.fallbackIcon
                    )
                }
                nextProcessOwnerCache[proc.objectID] = cached
                continue
            }

            if let owner = resolveOwningApplication(forPID: proc.pid, bundleID: proc.bundleID, regularByBundle: byBundle) {
                ownerByObjectID[proc.objectID] = owner.bundleID
                if byBundle[owner.bundleID] == nil, fallbackOwnerMetadata[owner.bundleID] == nil {
                    fallbackOwnerMetadata[owner.bundleID] = (owner.pid, owner.displayName, owner.icon)
                }
                nextProcessOwnerCache[proc.objectID] = CachedProcessOwner(
                    pid: proc.pid,
                    sourceBundleID: proc.bundleID,
                    ownerBundleID: owner.bundleID,
                    fallbackPid: owner.pid,
                    fallbackDisplayName: owner.displayName,
                    fallbackIcon: owner.icon
                )
                continue
            }

            let rawBundle = proc.bundleID ?? "pid.\(proc.pid)"
            ownerByObjectID[proc.objectID] = rawBundle
            let meta: (pid: pid_t, displayName: String, icon: NSImage?)
            if byBundle[rawBundle] != nil {
                let existing = byBundle[rawBundle]!
                meta = (existing.pid, existing.displayName, existing.icon)
            } else if let existingMeta = fallbackOwnerMetadata[rawBundle] {
                meta = existingMeta
            } else {
                let running = NSRunningApplication(processIdentifier: proc.pid)
                let fallbackName = cleanDisplayName(running?.localizedName ?? friendlyNameFromBundleID(rawBundle))
                meta = (proc.pid, fallbackName, running?.icon)
                fallbackOwnerMetadata[rawBundle] = meta
            }
            nextProcessOwnerCache[proc.objectID] = CachedProcessOwner(
                pid: proc.pid,
                sourceBundleID: proc.bundleID,
                ownerBundleID: rawBundle,
                fallbackPid: meta.pid,
                fallbackDisplayName: meta.displayName,
                fallbackIcon: meta.icon
            )
        }
        processOwnerCache = nextProcessOwnerCache
        processOwnerCacheSignature = ownerCacheSignature

        var pidsByOwner: [String: [AudioObjectID: pid_t]] = [:]
        for proc in audioProcesses where proc.objectID != AudioObjectID(kAudioObjectUnknown) && proc.pid > 0 {
            guard let owner = ownerByObjectID[proc.objectID] else { continue }
            pidsByOwner[owner, default: [:]][proc.objectID] = proc.pid
        }

        let groups = ProcessAttribution.group(processes: discovered) { proc in
            ownerByObjectID[proc.objectID]
        }

        for (owner, group) in groups {
            if var existing = byBundle[owner] {
                existing.processObjectIDs = group.processObjectIDs
                existing.processObjectPIDs = pidsByOwner[owner] ?? [:]
                existing.isPlayingAudio = group.isPlaying
                byBundle[owner] = existing
            } else if let meta = fallbackOwnerMetadata[owner] {
                byBundle[owner] = RunningAudioApp(
                    bundleID: owner,
                    pid: meta.pid,
                    displayName: meta.displayName,
                    icon: meta.icon,
                    processObjectIDs: group.processObjectIDs,
                    processObjectPIDs: pidsByOwner[owner] ?? [:],
                    isPlayingAudio: group.isPlaying
                )
            }
        }

        // Resolve a process object for configured non-unity apps that have not
        // produced one yet. Unity pass-through apps do not need an early tap, so
        // skip this per-app HAL lookup for the common default configuration.
        for (bundleID, app) in regularAppByBundle {
            guard var existing = byBundle[bundleID], existing.processObjectIDs.isEmpty else { continue }
            let s = settings(for: bundleID)
            guard !s.isUnityPassThrough || activeTaps[bundleID] != nil else { continue }
            if let objectID = translatePIDToProcessObject(app.processIdentifier),
               objectID != AudioObjectID(kAudioObjectUnknown) {
                existing.processObjectIDs = [objectID]
                existing.processObjectPIDs = [objectID: app.processIdentifier]
                liveAudioProcessPIDs[objectID] = app.processIdentifier
                byBundle[bundleID] = existing
            }
        }

        // Precompute pinned/tapped flags once instead of copying settings and
        // probing activeTaps inside every sort comparison.
        let sortable = byBundle.values.map { app in
            (app: app, pinned: settings(for: app.bundleID).pinned, tapped: activeTaps[app.bundleID] != nil)
        }
        let sorted = sortable.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned }
            if lhs.app.isPlayingAudio != rhs.app.isPlayingAudio { return lhs.app.isPlayingAudio }
            if lhs.tapped != rhs.tapped { return lhs.tapped }
            return lhs.app.displayName.localizedCaseInsensitiveCompare(rhs.app.displayName) == .orderedAscending
        }.map(\.app)

        if sorted != runningApps {
            runningApps = sorted
        }

        let liveBundleIDs = Set(sorted.map(\.bundleID))
        for bundleID in Array(activeTaps.keys) where !liveBundleIDs.contains(bundleID) {
            stopTap(for: bundleID, refreshGlobalExclusions: false)
        }
        var updatedSettings = appSettings
        let prunedEphemeral = EphemeralSettingsPolicy.pruneStaleEphemeral(
            &updatedSettings,
            liveBundleIDs: liveBundleIDs
        )
        if !prunedEphemeral.isEmpty {
            appSettings = updatedSettings
            for bundleID in prunedEphemeral {
                meterLevels.setLevel(0, for: bundleID)
            }
            schedulePersistState()
        }
        refreshGlobalTapExclusionsIfNeeded()
        syncPollingState()
    }

    // MARK: - Helper & Sub-Process App Attribution (Matches SoundSource)

    struct ResolvedOwner {
        let bundleID: String
        let pid: pid_t
        let displayName: String
        let icon: NSImage?
    }

    func resolveOwningApplication(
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
            let outerBundleID = bundle?.bundleIdentifier ?? bundleID ?? "app.\(outerAppURL.lastPathComponent)"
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

    func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard bytes == expected, info.pbi_ppid > 1 else { return nil }
        return pid_t(info.pbi_ppid)
    }

    func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func outermostAppBundleURL(fromPath path: String) -> URL? {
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

    func parentBundleIDCandidates(from bundleID: String) -> [String] {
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

    func cleanDisplayName(_ name: String) -> String {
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

    func friendlyNameFromBundleID(_ bundleID: String) -> String {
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

    func queryAudioProcessObjects() -> [(objectID: AudioObjectID, pid: pid_t, bundleID: String?, isPlaying: Bool)] {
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

        var nextMetadataCache: [AudioObjectID: CachedAudioProcessMetadata] = [:]
        defer { audioProcessMetadataCache = nextMetadataCache }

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

            let bundleID: String?
            if let cached = audioProcessMetadataCache[objectID], cached.pid == pid {
                bundleID = cached.bundleID
            } else {
                bundleID = getStringProperty(objectID, selector: kAudioProcessPropertyBundleID)
            }
            nextMetadataCache[objectID] = CachedAudioProcessMetadata(pid: pid, bundleID: bundleID)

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

    func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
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

    func getDefaultDeviceID(selector: AudioObjectPropertySelector) -> AudioObjectID {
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

    func getStringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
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

    func getChannelCount(_ deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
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

    func getNominalSampleRate(_ deviceID: AudioObjectID) -> Double {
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

    func getTransportLabel(_ deviceID: AudioObjectID) -> String {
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
}

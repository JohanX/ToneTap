import CoreAudio
import Foundation

/// A process object discovered from CoreAudio, before attribution to an app.
public struct DiscoveredAudioProcess: Equatable, Sendable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleID: String?
    public let isPlaying: Bool

    public init(objectID: AudioObjectID, pid: pid_t, bundleID: String?, isPlaying: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isPlaying = isPlaying
    }
}

public struct ProcessAttributionGroup: Equatable, Sendable {
    public let processObjectIDs: [AudioObjectID]
    public let isPlaying: Bool
}

public struct ProcessOwnerAppKey: Equatable, Sendable {
    public let bundleID: String
    public let pid: pid_t

    public init(bundleID: String, pid: pid_t) {
        self.bundleID = bundleID
        self.pid = pid
    }
}

public struct ProcessOwnerProcessKey: Equatable, Sendable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleID: String?

    public init(objectID: AudioObjectID, pid: pid_t, bundleID: String?) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
    }
}

/// Structured equality signature for the process-owner cache; avoids building
/// interpolated strings on every 2-second poll.
public struct ProcessOwnerCacheSignature: Equatable, Sendable {
    public let apps: [ProcessOwnerAppKey]
    public let processes: [ProcessOwnerProcessKey]

    public init(apps: [ProcessOwnerAppKey], processes: [ProcessOwnerProcessKey]) {
        self.apps = apps
        self.processes = processes
    }
}

/// Pure process-object aggregation for multi-process applications. Deduplicates,
/// drops stale/unknown objects, sorts deterministically, and falls back to a freshly
/// translated process object when none of the discovered candidates remain valid.
public enum ProcessObjectResolution {
    /// Canonical process-object set for a tap description: drops unknown IDs,
    /// removes duplicates, and sorts for deterministic comparisons.
    public static func normalizedTapProcessIDs(_ ids: [AudioObjectID]) -> [AudioObjectID] {
        Array(Set(ids.filter { $0 != AudioObjectID(kAudioObjectUnknown) })).sorted()
    }

    public static func resolve(
        candidateIDs: [AudioObjectID],
        isAlive: (AudioObjectID) -> Bool,
        fallback: () -> AudioObjectID?
    ) -> [AudioObjectID] {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        var seen = Set<AudioObjectID>()
        var result: [AudioObjectID] = []

        for id in candidateIDs where id != unknown && !seen.contains(id) {
            seen.insert(id)
            if isAlive(id) {
                result.append(id)
            }
        }

        if result.isEmpty, let fallbackID = fallback(), fallbackID != unknown, !seen.contains(fallbackID), isAlive(fallbackID) {
            result.append(fallbackID)
        }

        return result.sorted()
    }

    /// Resolves process objects using one fresh discovery map (`objectID → pid`)
    /// instead of issuing a HAL query per candidate. A candidate is accepted only
    /// when it is live and its current PID matches the PID recorded for that
    /// object (or the app's main PID when no per-object PID was recorded), so a
    /// CoreAudio object ID reused by another process is rejected.
    public static func resolve(
        candidateIDs: [AudioObjectID],
        livePIDs: [AudioObjectID: pid_t],
        expectedProcessPIDs: [AudioObjectID: pid_t],
        expectedAppPID: pid_t,
        fallback: () -> AudioObjectID?
    ) -> [AudioObjectID] {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        var seen = Set<AudioObjectID>()
        var result: [AudioObjectID] = []

        func matchesExpectedProcess(_ id: AudioObjectID) -> Bool {
            guard id != unknown, let livePID = livePIDs[id], livePID > 0 else { return false }
            let expectedPID = expectedProcessPIDs[id] ?? expectedAppPID
            return livePID == expectedPID
        }

        for id in candidateIDs where id != unknown && !seen.contains(id) {
            seen.insert(id)
            if matchesExpectedProcess(id) {
                result.append(id)
            }
        }

        if result.isEmpty,
           let fallbackID = fallback(),
           fallbackID != unknown,
           !seen.contains(fallbackID),
           matchesExpectedProcess(fallbackID) {
            result.append(fallbackID)
        }

        return result.sorted()
    }
}

/// Groups discovered audio process objects under one owning application. Each
/// process object is assigned to at most one owner, duplicates are dropped, and
/// ordering is deterministic so routing reconciliation can compare collections.
public enum ProcessAttribution {
    public static func group(
        processes: [DiscoveredAudioProcess],
        ownerBundleID: (DiscoveredAudioProcess) -> String?
    ) -> [String: ProcessAttributionGroup] {
        let unknown = AudioObjectID(kAudioObjectUnknown)
        var seenObjects = Set<AudioObjectID>()
        var idsByOwner: [String: Set<AudioObjectID>] = [:]
        var playingOwners = Set<String>()

        for process in processes {
            guard process.objectID != unknown, seenObjects.insert(process.objectID).inserted else { continue }
            guard let owner = ownerBundleID(process), !owner.isEmpty else { continue }
            idsByOwner[owner, default: []].insert(process.objectID)
            if process.isPlaying {
                playingOwners.insert(owner)
            }
        }

        var result: [String: ProcessAttributionGroup] = [:]
        for (owner, ids) in idsByOwner {
            result[owner] = ProcessAttributionGroup(
                processObjectIDs: ids.sorted(),
                isPlaying: playingOwners.contains(owner)
            )
        }
        return result
    }
}

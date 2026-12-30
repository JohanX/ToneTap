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

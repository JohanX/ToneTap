import Foundation

/// Fallback settings for processes without a bundle identifier use a synthetic
/// `pid.<pid>` key. Those entries are ephemeral: they must never be persisted
/// and are pruned when the process disappears so a reused PID cannot inherit
/// another process's volume, routing, or EQ.
public enum EphemeralSettingsPolicy {
    public static let pidPrefix = "pid."

    public static func isEphemeral(_ bundleID: String) -> Bool {
        bundleID.hasPrefix(pidPrefix)
    }

    public static func persistentSubset(
        _ settings: [String: AppAudioSettings]
    ) -> [String: AppAudioSettings] {
        settings.filter { !isEphemeral($0.key) }
    }

    /// Removes `pid.*` entries that are not present in the current live app
    /// list and returns the removed keys in deterministic order.
    @discardableResult
    public static func pruneStaleEphemeral(
        _ settings: inout [String: AppAudioSettings],
        liveBundleIDs: Set<String>
    ) -> [String] {
        let stale = settings.keys
            .filter { isEphemeral($0) && !liveBundleIDs.contains($0) }
            .sorted()
        for key in stale {
            settings.removeValue(forKey: key)
        }
        return stale
    }
}

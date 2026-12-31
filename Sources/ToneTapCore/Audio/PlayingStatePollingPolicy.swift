import Foundation

/// Decides when ToneTap needs its periodic playing-state poll. Closed idle
/// panels with the default unity settings and no active taps need no polling;
/// launch/terminate/process-list listeners still refresh the app list.
public enum PlayingStatePollingPolicy {
    public static func shouldPoll(
        isMeteringActive: Bool,
        hasActiveTaps: Bool,
        hasConfiguredNonUnityApps: Bool,
        needsSoftwareTapRetry: Bool = false,
        isShuttingDown: Bool = false
    ) -> Bool {
        guard !isShuttingDown else { return false }
        return isMeteringActive || hasActiveTaps || hasConfiguredNonUnityApps || needsSoftwareTapRetry
    }
}

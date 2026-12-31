import AppKit
import CoreAudio
import Foundation

public struct RunningAudioApp: Identifiable, Equatable {
    public var id: String { bundleID }
    public let bundleID: String
    public let pid: pid_t
    public let displayName: String
    public let icon: NSImage?
    /// All CoreAudio process objects attributed to this app (main process and
    /// helper/sub-processes), deduplicated and deterministically ordered.
    public var processObjectIDs: [AudioObjectID]
    public var isPlayingAudio: Bool

    public static func == (lhs: RunningAudioApp, rhs: RunningAudioApp) -> Bool {
        lhs.bundleID == rhs.bundleID
            && lhs.pid == rhs.pid
            && lhs.displayName == rhs.displayName
            && lhs.processObjectIDs == rhs.processObjectIDs
            && lhs.isPlayingAudio == rhs.isPlayingAudio
            && lhs.icon === rhs.icon
    }
}

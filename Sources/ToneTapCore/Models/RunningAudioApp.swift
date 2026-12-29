import AppKit
import CoreAudio
import Foundation

public struct RunningAudioApp: Identifiable {
    public var id: String { bundleID }
    public let bundleID: String
    public let pid: pid_t
    public let displayName: String
    public let icon: NSImage?
    public var processObjectID: AudioObjectID
    public var isPlayingAudio: Bool
}

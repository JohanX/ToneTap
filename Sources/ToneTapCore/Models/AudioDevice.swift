import CoreAudio
import Foundation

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

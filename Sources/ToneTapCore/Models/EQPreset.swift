import Foundation

public struct EQPreset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let preampDB: Float
    public let bandsDB: [Float]
    public var isCustom: Bool = false
}

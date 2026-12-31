import Foundation

public struct EQPreset: Identifiable, Codable, Equatable, Sendable {
    public static let defaultHighPassHz: Float = 20.0

    public let id: String
    public let name: String
    public let preampDB: Float
    public let bandsDB: [Float]
    public let highPassHz: Float
    public var isCustom: Bool = false

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case preampDB
        case bandsDB
        case highPassHz
        case isCustom
    }

    public init(
        id: String,
        name: String,
        preampDB: Float,
        bandsDB: [Float],
        highPassHz: Float = EQPreset.defaultHighPassHz,
        isCustom: Bool = false
    ) {
        self.id = id
        self.name = name
        self.preampDB = preampDB
        self.bandsDB = bandsDB
        self.highPassHz = highPassHz
        self.isCustom = isCustom
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        preampDB = try container.decode(Float.self, forKey: .preampDB)
        bandsDB = try container.decode([Float].self, forKey: .bandsDB)
        // Presets written before high-pass support had no field; treat them as
        // HPF-off (20 Hz) so existing custom presets stay compatible.
        highPassHz = try container.decodeIfPresent(Float.self, forKey: .highPassHz)
            ?? EQPreset.defaultHighPassHz
        isCustom = try container.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

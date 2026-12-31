import Foundation

/// Generates collision-resistant custom preset IDs independent of display names
/// and timestamps. Legacy `custom-<slug>-<timestamp>` IDs remain valid on load.
public enum CustomPresetID {
    public static let prefix = "custom-"

    public static func make(existingIDs: Set<String> = [], uuid: UUID = UUID()) -> String {
        let base = prefix + uuid.uuidString.lowercased()
        guard existingIDs.contains(base) else { return base }
        var suffix = 1
        while existingIDs.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }
}

public struct EQPreset: Identifiable, Codable, Equatable, Sendable {
    public static let minimumHighPassHz: Float = 20.0
    public static let maximumHighPassHz: Float = 240.0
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

    /// Validates and clamps a persisted custom preset. Returns nil when the
    /// record is structurally invalid (empty identity or wrong band count /
    /// non-finite values) so other valid presets can still be loaded.
    public func validatedForPersistence() -> EQPreset? {
        guard !id.isEmpty,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              preampDB.isFinite,
              highPassHz.isFinite,
              bandsDB.count == 10,
              bandsDB.allSatisfy(\.isFinite) else {
            return nil
        }
        return EQPreset(
            id: id,
            name: name,
            preampDB: max(-12, min(12, preampDB)),
            bandsDB: bandsDB.map { max(-12, min(12, $0)) },
            highPassHz: max(Self.minimumHighPassHz, min(Self.maximumHighPassHz, highPassHz)),
            isCustom: isCustom
        )
    }
}

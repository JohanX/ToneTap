import CoreFoundation
import Foundation

/// Master output state persisted across launches. Missing fields decode with
/// the same defaults used by `AudioTapEngine` so older payloads stay usable.
public struct PersistedMasterState: Codable, Equatable, Sendable {
    public static let standard = PersistedMasterState(
        volume: 0.75,
        muted: false,
        balance: 0,
        inputVolume: 0.8,
        inputMuted: false
    )

    public var volume: Float
    public var muted: Bool
    public var balance: Float
    public var inputVolume: Float
    public var inputMuted: Bool

    private enum CodingKeys: String, CodingKey {
        case volume, muted, balance, inputVolume, inputMuted
    }

    public init(
        volume: Float,
        muted: Bool,
        balance: Float,
        inputVolume: Float = 0.8,
        inputMuted: Bool = false
    ) {
        self.volume = volume
        self.muted = muted
        self.balance = balance
        self.inputVolume = inputVolume
        self.inputMuted = inputMuted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volume = try container.decodeIfPresent(Float.self, forKey: .volume) ?? Self.standard.volume
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? Self.standard.muted
        balance = try container.decodeIfPresent(Float.self, forKey: .balance) ?? Self.standard.balance
        inputVolume = try container.decodeIfPresent(Float.self, forKey: .inputVolume) ?? Self.standard.inputVolume
        inputMuted = try container.decodeIfPresent(Bool.self, forKey: .inputMuted) ?? Self.standard.inputMuted
    }

    public func validated() -> PersistedMasterState {
        PersistedMasterState(
            volume: volume.isFinite ? max(0, min(1, volume)) : Self.standard.volume,
            muted: muted,
            balance: balance.isFinite ? max(-1, min(1, balance)) : Self.standard.balance,
            inputVolume: inputVolume.isFinite ? max(0, min(1, inputVolume)) : Self.standard.inputVolume,
            inputMuted: inputMuted
        )
    }
}

public enum PersistenceDomain: String, Sendable {
    case appSettings
    case customPresets
    case forceSoftware
    case masterState
}

/// Diagnostics intentionally contain only categories, domains, counts, and
/// schema versions — never persisted payload contents or user identifiers.
public enum PersistenceDiagnostic: Equatable, Sendable {
    case invalidPayload(domain: PersistenceDomain, schemaVersion: Int?)
    case unsupportedSchema(domain: PersistenceDomain, version: Int, supported: Int)
    case droppedInvalidEntries(domain: PersistenceDomain, count: Int, schemaVersion: Int)
    case migratedLegacy(domain: PersistenceDomain)
    case backupPreserved(domain: PersistenceDomain)
    case encodeFailed(domain: PersistenceDomain)

    public var description: String {
        switch self {
        case .invalidPayload(let domain, let version):
            return "Persistence \(domain.rawValue): invalid payload (schema=\(version.map(String.init) ?? "unknown")); using defaults"
        case .unsupportedSchema(let domain, let version, let supported):
            return "Persistence \(domain.rawValue): unsupported schema=\(version) (supported<=\(supported)); preserving payload"
        case .droppedInvalidEntries(let domain, let count, let version):
            return "Persistence \(domain.rawValue): dropped \(count) invalid entries (schema=\(version))"
        case .migratedLegacy(let domain):
            return "Persistence \(domain.rawValue): migrated legacy schema 1 payload to schema 2"
        case .backupPreserved(let domain):
            return "Persistence \(domain.rawValue): preserved unreadable payload in backup key"
        case .encodeFailed(let domain):
            return "Persistence \(domain.rawValue): encode failed; previous payload kept"
        }
    }
}

public struct PersistenceDirtyFlags: OptionSet, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let appSettings = PersistenceDirtyFlags(rawValue: 1 << 0)
    public static let customPresets = PersistenceDirtyFlags(rawValue: 1 << 1)
    public static let forceSoftware = PersistenceDirtyFlags(rawValue: 1 << 2)
    public static let masterState = PersistenceDirtyFlags(rawValue: 1 << 3)
}

/// Tracks the last successfully persisted value for each domain so only changed
/// payloads are encoded/written. App settings are compared after filtering
/// ephemeral `pid.*` keys.
public struct PersistenceSnapshotTracker: Equatable, Sendable {
    private var appSettings: [String: AppAudioSettings]?
    private var customPresets: [EQPreset]?
    private var forceSoftware: [String: Bool]?
    private var masterState: PersistedMasterState?

    public init() {}

    public mutating func reset(
        appSettings: [String: AppAudioSettings],
        customPresets: [EQPreset],
        forceSoftware: [String: Bool],
        masterState: PersistedMasterState
    ) {
        self.appSettings = EphemeralSettingsPolicy.persistentSubset(appSettings)
        self.customPresets = customPresets
        self.forceSoftware = forceSoftware
        self.masterState = masterState
    }

    public func dirtyFlags(
        appSettings: [String: AppAudioSettings],
        customPresets: [EQPreset],
        forceSoftware: [String: Bool],
        masterState: PersistedMasterState
    ) -> PersistenceDirtyFlags {
        var flags: PersistenceDirtyFlags = []
        if self.appSettings != EphemeralSettingsPolicy.persistentSubset(appSettings) {
            flags.insert(.appSettings)
        }
        if self.customPresets != customPresets {
            flags.insert(.customPresets)
        }
        if self.forceSoftware != forceSoftware {
            flags.insert(.forceSoftware)
        }
        if self.masterState != masterState {
            flags.insert(.masterState)
        }
        return flags
    }

    public mutating func markAppSettingsPersisted(_ settings: [String: AppAudioSettings]) {
        appSettings = EphemeralSettingsPolicy.persistentSubset(settings)
    }

    public mutating func markCustomPresetsPersisted(_ presets: [EQPreset]) {
        customPresets = presets
    }

    public mutating func markForceSoftwarePersisted(_ overrides: [String: Bool]) {
        forceSoftware = overrides
    }

    public mutating func markMasterStatePersisted(_ state: PersistedMasterState) {
        masterState = state
    }
}

/// Versioned UserDefaults persistence with entry-by-entry decoding, validation,
/// legacy migration, and preservation of unreadable payloads.
///
/// Schema history:
/// - Schema 1 (legacy raw keys `tonetap.*.v1`): raw dictionaries/arrays encoded
///   directly with synthesized/old model Codable implementations.
/// - Schema 2 (current keys `tonetap.*.v2`): `{"schemaVersion": 2, "entries": …}`
///   envelopes. Legacy v1 keys are read once and migrated into v2; the original
///   v1 payload is never modified, providing a durable backup.
public final class EnginePersistenceStore {
    public static let currentSchemaVersion = 2

    public enum Keys {
        public static let appSettings = "tonetap.appSettings.v2"
        public static let customPresets = "tonetap.customPresets.v2"
        public static let forceSoftware = "tonetap.forceSoftwareByUID.v2"
        public static let masterState = "tonetap.masterState.v2"

        public static let legacyAppSettings = "tonetap.appSettings.v1"
        public static let legacyCustomPresets = "tonetap.customPresets.v1"
        public static let legacyForceSoftware = "tonetap.forceSoftwareByUID.v1"
        public static let legacyMasterState = "tonetap.masterState.v1"

        public static func backupKey(for key: String) -> String {
            key + ".backup"
        }
    }

    public struct LoadedState: Equatable, Sendable {
        public var appSettings: [String: AppAudioSettings]?
        public var customPresets: [EQPreset]?
        public var forceSoftwareByUID: [String: Bool]?
        public var masterState: PersistedMasterState?

        public init(
            appSettings: [String: AppAudioSettings]? = nil,
            customPresets: [EQPreset]? = nil,
            forceSoftwareByUID: [String: Bool]? = nil,
            masterState: PersistedMasterState? = nil
        ) {
            self.appSettings = appSettings
            self.customPresets = customPresets
            self.forceSoftwareByUID = forceSoftwareByUID
            self.masterState = masterState
        }
    }

    private struct Envelope<Entries: Encodable>: Encodable {
        let schemaVersion: Int
        let entries: Entries
    }

    private enum EnvelopeEntries {
        case dictionary([String: Any])
        case array([Any])
    }

    private let read: (String) -> Data?
    private let write: (String, Data?) -> Void
    private let log: (String) -> Void
    public private(set) var diagnostics: [PersistenceDiagnostic] = []

    public init(
        read: @escaping (String) -> Data?,
        write: @escaping (String, Data?) -> Void,
        log: @escaping (String) -> Void = { _ in }
    ) {
        self.read = read
        self.write = write
        self.log = log
    }

    // MARK: - Load

    public func load() -> LoadedState {
        diagnostics.removeAll()
        return LoadedState(
            appSettings: loadAppSettings(),
            customPresets: loadCustomPresets(),
            forceSoftwareByUID: loadForceSoftware(),
            masterState: loadMasterState()
        )
    }

    private func loadAppSettings() -> [String: AppAudioSettings]? {
        let domain = PersistenceDomain.appSettings
        if let data = read(Keys.appSettings) {
            guard let envelope = decodeEnvelope(data, domain: domain, key: Keys.appSettings),
                  case .dictionary(let raw) = envelope.entries else {
                return nil
            }
            return decodeAppSettings(raw, schemaVersion: envelope.schemaVersion, domain: domain)
        }
        guard let data = read(Keys.legacyAppSettings) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [String: Any] else {
            record(.invalidPayload(domain: domain, schemaVersion: 1))
            return nil
        }
        let migrated = decodeAppSettings(raw, schemaVersion: 1, domain: domain)
        record(.migratedLegacy(domain: domain))
        saveAppSettings(migrated)
        return migrated
    }

    private func loadCustomPresets() -> [EQPreset]? {
        let domain = PersistenceDomain.customPresets
        if let data = read(Keys.customPresets) {
            guard let envelope = decodeEnvelope(data, domain: domain, key: Keys.customPresets),
                  case .array(let raw) = envelope.entries else {
                return nil
            }
            return decodeCustomPresets(raw, schemaVersion: envelope.schemaVersion, domain: domain)
        }
        guard let data = read(Keys.legacyCustomPresets) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [Any] else {
            record(.invalidPayload(domain: domain, schemaVersion: 1))
            return nil
        }
        let migrated = decodeCustomPresets(raw, schemaVersion: 1, domain: domain)
        record(.migratedLegacy(domain: domain))
        saveCustomPresets(migrated)
        return migrated
    }

    private func loadForceSoftware() -> [String: Bool]? {
        let domain = PersistenceDomain.forceSoftware
        if let data = read(Keys.forceSoftware) {
            guard let envelope = decodeEnvelope(data, domain: domain, key: Keys.forceSoftware),
                  case .dictionary(let raw) = envelope.entries else {
                return nil
            }
            return decodeForceSoftware(raw, schemaVersion: envelope.schemaVersion, domain: domain)
        }
        guard let data = read(Keys.legacyForceSoftware) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [String: Any] else {
            record(.invalidPayload(domain: domain, schemaVersion: 1))
            return nil
        }
        let migrated = decodeForceSoftware(raw, schemaVersion: 1, domain: domain)
        record(.migratedLegacy(domain: domain))
        saveForceSoftware(migrated)
        return migrated
    }

    private func loadMasterState() -> PersistedMasterState? {
        let domain = PersistenceDomain.masterState
        if let data = read(Keys.masterState) {
            guard let envelope = decodeEnvelope(data, domain: domain, key: Keys.masterState),
                  case .dictionary(let raw) = envelope.entries else {
                return nil
            }
            return decodeMasterState(raw, schemaVersion: envelope.schemaVersion, domain: domain)
        }
        guard let data = read(Keys.legacyMasterState) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let raw = object as? [String: Any] else {
            record(.invalidPayload(domain: domain, schemaVersion: 1))
            return nil
        }
        guard let decoded = decodeJSONValue(PersistedMasterState.self, from: raw) else {
            record(.invalidPayload(domain: domain, schemaVersion: 1))
            return nil
        }
        let migrated = decoded.validated()
        record(.migratedLegacy(domain: domain))
        saveMasterState(migrated)
        return migrated
    }

    // MARK: - Envelope & Entry Decoding

    private func decodeEnvelope(
        _ data: Data,
        domain: PersistenceDomain,
        key: String
    ) -> (entries: EnvelopeEntries, schemaVersion: Int)? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let rawVersion = root["schemaVersion"] as? NSNumber,
              CFGetTypeID(rawVersion) != CFBooleanGetTypeID(),
              let entriesAny = root["entries"] else {
            failInvalidEnvelope(data, domain: domain, key: key, schemaVersion: nil)
            return nil
        }
        let version = rawVersion.intValue
        guard version >= 1 else {
            failInvalidEnvelope(data, domain: domain, key: key, schemaVersion: version)
            return nil
        }
        guard version <= Self.currentSchemaVersion else {
            record(.unsupportedSchema(
                domain: domain,
                version: version,
                supported: Self.currentSchemaVersion
            ))
            preserveUnreadablePayload(data, key: key, domain: domain)
            return nil
        }
        let entries: EnvelopeEntries
        if let dict = entriesAny as? [String: Any] {
            entries = .dictionary(dict)
        } else if let array = entriesAny as? [Any] {
            entries = .array(array)
        } else {
            failInvalidEnvelope(data, domain: domain, key: key, schemaVersion: version)
            return nil
        }
        return (entries, version)
    }

    private func failInvalidEnvelope(
        _ data: Data,
        domain: PersistenceDomain,
        key: String,
        schemaVersion: Int?
    ) {
        record(.invalidPayload(domain: domain, schemaVersion: schemaVersion))
        preserveUnreadablePayload(data, key: key, domain: domain)
    }

    private func preserveUnreadablePayload(_ data: Data, key: String, domain: PersistenceDomain) {
        let backupKey = Keys.backupKey(for: key)
        guard read(backupKey) == nil else { return }
        write(backupKey, data)
        record(.backupPreserved(domain: domain))
    }

    private func decodeJSONValue<Value: Decodable>(_ type: Value.Type, from object: Any) -> Value? {
        let isFragment = object is String || object is NSNumber || object is NSNull
        guard isFragment || JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.fragmentsAllowed]
              ) else {
            return nil
        }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func decodeAppSettings(
        _ raw: [String: Any],
        schemaVersion: Int,
        domain: PersistenceDomain
    ) -> [String: AppAudioSettings] {
        var result: [String: AppAudioSettings] = [:]
        var dropped = 0
        for (bundleID, value) in raw {
            // Fallback process settings are runtime-only; legacy payloads that
            // still contain pid.* keys are cleaned up during decode.
            guard !bundleID.isEmpty,
                  !EphemeralSettingsPolicy.isEphemeral(bundleID),
                  let decoded = decodeJSONValue(AppAudioSettings.self, from: value),
                  let validated = decoded.validatedForPersistence() else {
                dropped += 1
                continue
            }
            result[bundleID] = validated
        }
        if dropped > 0 {
            record(.droppedInvalidEntries(domain: domain, count: dropped, schemaVersion: schemaVersion))
        }
        return result
    }

    private func decodeCustomPresets(
        _ raw: [Any],
        schemaVersion: Int,
        domain: PersistenceDomain
    ) -> [EQPreset] {
        var result: [EQPreset] = []
        var dropped = 0
        for value in raw {
            guard let decoded = decodeJSONValue(EQPreset.self, from: value),
                  let validated = decoded.validatedForPersistence() else {
                dropped += 1
                continue
            }
            result.append(validated)
        }
        if dropped > 0 {
            record(.droppedInvalidEntries(domain: domain, count: dropped, schemaVersion: schemaVersion))
        }
        return result
    }

    private func decodeForceSoftware(
        _ raw: [String: Any],
        schemaVersion: Int,
        domain: PersistenceDomain
    ) -> [String: Bool] {
        var result: [String: Bool] = [:]
        var dropped = 0
        for (uid, value) in raw {
            guard !uid.isEmpty,
                  let decoded = decodeJSONValue(Bool.self, from: value) else {
                dropped += 1
                continue
            }
            result[uid] = decoded
        }
        if dropped > 0 {
            record(.droppedInvalidEntries(domain: domain, count: dropped, schemaVersion: schemaVersion))
        }
        return result
    }

    private func decodeMasterState(
        _ raw: [String: Any],
        schemaVersion: Int,
        domain: PersistenceDomain
    ) -> PersistedMasterState? {
        guard let decoded = decodeJSONValue(PersistedMasterState.self, from: raw) else {
            record(.invalidPayload(domain: domain, schemaVersion: schemaVersion))
            return nil
        }
        return decoded.validated()
    }

    // MARK: - Save

    @discardableResult
    public func saveAppSettings(_ settings: [String: AppAudioSettings]) -> Bool {
        saveEnvelope(
            EphemeralSettingsPolicy.persistentSubset(settings),
            domain: .appSettings,
            key: Keys.appSettings
        )
    }

    @discardableResult
    public func saveCustomPresets(_ presets: [EQPreset]) -> Bool {
        saveEnvelope(presets, domain: .customPresets, key: Keys.customPresets)
    }

    @discardableResult
    public func saveForceSoftware(_ overrides: [String: Bool]) -> Bool {
        saveEnvelope(overrides, domain: .forceSoftware, key: Keys.forceSoftware)
    }

    @discardableResult
    public func saveMasterState(_ state: PersistedMasterState) -> Bool {
        saveEnvelope(state.validated(), domain: .masterState, key: Keys.masterState)
    }

    @discardableResult
    private func saveEnvelope<Entries: Encodable>(
        _ entries: Entries,
        domain: PersistenceDomain,
        key: String
    ) -> Bool {
        do {
            let data = try JSONEncoder().encode(Envelope(
                schemaVersion: Self.currentSchemaVersion,
                entries: entries
            ))
            write(key, data)
            return true
        } catch {
            record(.encodeFailed(domain: domain))
            return false
        }
    }

    private func record(_ diagnostic: PersistenceDiagnostic) {
        diagnostics.append(diagnostic)
        log(diagnostic.description)
    }
}

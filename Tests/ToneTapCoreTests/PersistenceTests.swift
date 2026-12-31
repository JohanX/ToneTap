import Foundation
import Testing
@testable import ToneTapCore

private final class MemoryPersistenceStorage {
    var values: [String: Data] = [:]
    var logs: [String] = []

    func makeStore() -> EnginePersistenceStore {
        EnginePersistenceStore(
            read: { [weak self] key in self?.values[key] },
            write: { [weak self] key, data in
                if let data {
                    self?.values[key] = data
                } else {
                    self?.values.removeValue(forKey: key)
                }
            },
            log: { [weak self] message in self?.logs.append(message) }
        )
    }
}

@Suite("Persistence schema, validation & recovery")
struct PersistenceTests {
    @Test("Current schema round-trips settings, presets, overrides, and master state")
    func currentSchemaRoundTrip() throws {
        let storage = MemoryPersistenceStorage()
        let store = storage.makeStore()

        var settings = AppAudioSettings.standard
        settings.volume = 3.5
        settings.overdriveEnabled = true
        settings.preferredOutputUID = "usb-dac"
        settings.eqPresetID = "custom-song"
        settings.bandsDB = [1, -2, 3, -4, 5, -6, 7, -8, 9, -10]
        settings.preampDB = -3
        settings.highPassHz = 160
        settings.stereoPan = -0.5
        settings.magicBoost = true
        settings.pinned = true

        let preset = EQPreset(
            id: "custom-song",
            name: "Song",
            preampDB: -2,
            bandsDB: [2, 1, 0, -1, -2, -3, -4, -5, -6, -7],
            highPassHz: 120,
            isCustom: true
        )
        let master = PersistedMasterState(
            volume: 0.6,
            muted: true,
            balance: -0.25,
            inputVolume: 0.35,
            inputMuted: true
        )

        store.saveAppSettings(["com.example.app": settings])
        store.saveCustomPresets([preset])
        store.saveForceSoftware(["usb-dac": true, "built-in": false])
        store.saveMasterState(master)

        let rawEnvelopeData = try #require(storage.values[EnginePersistenceStore.Keys.appSettings])
        let rawEnvelope = try #require(
            try JSONSerialization.jsonObject(with: rawEnvelopeData) as? [String: Any]
        )
        #expect(rawEnvelope["schemaVersion"] as? Int == EnginePersistenceStore.currentSchemaVersion)

        let loader = storage.makeStore()
        let loaded = loader.load()
        #expect(loaded.appSettings?["com.example.app"] == settings)
        #expect(loaded.customPresets == [preset])
        #expect(loaded.forceSoftwareByUID == ["usb-dac": true, "built-in": false])
        #expect(loaded.masterState == master)
        #expect(loader.diagnostics.isEmpty)
    }

    @Test("Legacy schema 1 payloads migrate, clamp, and preserve originals")
    func legacySchemaMigration() throws {
        let storage = MemoryPersistenceStorage()
        let legacySettings = Data("""
        {
          "com.example.legacy": {
            "volume": 3.5,
            "muted": false,
            "preferredOutputUID": "usb",
            "eqPresetID": "custom-old",
            "eqEnabled": true,
            "preampDB": -20,
            "bandsDB": [1, 2, 3, 4, 5, 6, 7, 8, 9, 15],
            "stereoPan": -2,
            "overdriveEnabled": false,
            "magicBoost": false,
            "pinned": true
          }
        }
        """.utf8)
        let legacyPresets = Data("""
        [{
          "id": "custom-old",
          "name": "Old",
          "preampDB": -1,
          "bandsDB": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
          "isCustom": true
        }]
        """.utf8)
        let legacyForce = Data("""
        {"usb": true, "builtin": false}
        """.utf8)
        let legacyMaster = Data("""
        {"volume": 2.5, "muted": true, "balance": -3}
        """.utf8)

        let keys = EnginePersistenceStore.Keys.self
        storage.values[keys.legacyAppSettings] = legacySettings
        storage.values[keys.legacyCustomPresets] = legacyPresets
        storage.values[keys.legacyForceSoftware] = legacyForce
        storage.values[keys.legacyMasterState] = legacyMaster

        let store = storage.makeStore()
        let loaded = store.load()

        let migratedSettings = try #require(loaded.appSettings?["com.example.legacy"])
        #expect(migratedSettings.volume == 2) // clamped to 2x without overdrive
        #expect(migratedSettings.preampDB == -12)
        #expect(migratedSettings.bandsDB.last == 12)
        #expect(migratedSettings.highPassHz == EQPreset.defaultHighPassHz) // missing optional default
        #expect(migratedSettings.stereoPan == -1)
        #expect(migratedSettings.pinned)

        let migratedPreset = try #require(loaded.customPresets?.first)
        #expect(loaded.customPresets?.count == 1)
        #expect(migratedPreset.id == "custom-old")
        #expect(migratedPreset.highPassHz == EQPreset.defaultHighPassHz)
        #expect(migratedPreset.isCustom)

        #expect(loaded.forceSoftwareByUID == ["usb": true, "builtin": false])
        #expect(loaded.masterState == PersistedMasterState(volume: 1, muted: true, balance: -1))

        // Legacy payloads are never modified or deleted; v2 keys hold the migration.
        #expect(storage.values[keys.legacyAppSettings] == legacySettings)
        #expect(storage.values[keys.legacyCustomPresets] == legacyPresets)
        #expect(storage.values[keys.legacyForceSoftware] == legacyForce)
        #expect(storage.values[keys.legacyMasterState] == legacyMaster)
        #expect(storage.values[keys.appSettings] != nil)
        #expect(storage.values[keys.customPresets] != nil)
        #expect(storage.values[keys.forceSoftware] != nil)
        #expect(storage.values[keys.masterState] != nil)

        #expect(store.diagnostics.contains(.migratedLegacy(domain: .appSettings)))
        #expect(store.diagnostics.contains(.migratedLegacy(domain: .customPresets)))
        #expect(store.diagnostics.contains(.migratedLegacy(domain: .forceSoftware)))
        #expect(store.diagnostics.contains(.migratedLegacy(domain: .masterState)))

        // Subsequent load uses v2 directly and stays stable.
        let reloaded = storage.makeStore().load()
        #expect(reloaded == loaded)
    }

    @Test("One malformed entry preserves other valid entries")
    func malformedEntriesPreserveValidOnes() throws {
        let storage = MemoryPersistenceStorage()
        let keys = EnginePersistenceStore.Keys.self
        storage.values[keys.appSettings] = Data("""
        {
          "schemaVersion": 2,
          "entries": {
            "com.example.good": {
              "volume": 1.5,
              "bandsDB": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            },
            "com.example.badType": {"volume": "loud"},
            "com.example.badBands": {"bandsDB": [0, 0]}
          }
        }
        """.utf8)
        storage.values[keys.customPresets] = Data("""
        {
          "schemaVersion": 2,
          "entries": [
            {"id": "custom-good", "name": "Good", "preampDB": 0, "bandsDB": [0,0,0,0,0,0,0,0,0,0], "isCustom": true},
            {"id": "custom-broken", "name": "Broken", "preampDB": 0, "bandsDB": [0, 1], "isCustom": true},
            {"name": "Missing ID", "preampDB": 0, "bandsDB": [0,0,0,0,0,0,0,0,0,0], "isCustom": true},
            {"id": "custom-also-good", "name": "Also Good", "preampDB": -1, "bandsDB": [0,0,0,0,0,0,0,0,0,0], "highPassHz": 80, "isCustom": true}
          ]
        }
        """.utf8)
        storage.values[keys.forceSoftware] = Data("""
        {
          "schemaVersion": 2,
          "entries": {"usb": true, "broken": "not-a-bool", "builtin": false}
        }
        """.utf8)

        let store = storage.makeStore()
        let loaded = store.load()

        #expect(loaded.appSettings?.keys.sorted() == ["com.example.good"])
        #expect(loaded.appSettings?["com.example.good"]?.volume == 1.5)
        #expect(loaded.customPresets?.map(\.id) == ["custom-good", "custom-also-good"])
        #expect(loaded.forceSoftwareByUID == ["usb": true, "builtin": false])
        #expect(store.diagnostics.contains(.droppedInvalidEntries(domain: .appSettings, count: 2, schemaVersion: 2)))
        #expect(store.diagnostics.contains(.droppedInvalidEntries(domain: .customPresets, count: 2, schemaVersion: 2)))
        #expect(store.diagnostics.contains(.droppedInvalidEntries(domain: .forceSoftware, count: 1, schemaVersion: 2)))
    }

    @Test("Unreadable v2 payloads are backed up, diagnosed, and fall back safely")
    func corruptV2BackupAndFallback() throws {
        let storage = MemoryPersistenceStorage()
        let keys = EnginePersistenceStore.Keys.self
        let corruptAppSettings = Data("{ not valid json".utf8)
        let futurePresets = Data("""
        {"schemaVersion": 999, "entries": []}
        """.utf8)
        storage.values[keys.appSettings] = corruptAppSettings
        storage.values[keys.customPresets] = futurePresets

        let store = storage.makeStore()
        let loaded = store.load()
        #expect(loaded.appSettings == nil)
        #expect(loaded.customPresets == nil)

        #expect(storage.values[keys.backupKey(for: keys.appSettings)] == corruptAppSettings)
        #expect(storage.values[keys.backupKey(for: keys.customPresets)] == futurePresets)
        #expect(store.diagnostics.contains(.invalidPayload(domain: .appSettings, schemaVersion: nil)))
        #expect(store.diagnostics.contains(.unsupportedSchema(
            domain: .customPresets,
            version: 999,
            supported: EnginePersistenceStore.currentSchemaVersion
        )))
        #expect(store.diagnostics.contains(.backupPreserved(domain: .appSettings)))
        #expect(store.diagnostics.contains(.backupPreserved(domain: .customPresets)))
        // Diagnostics never include the raw payload contents.
        #expect(storage.logs.allSatisfy { !$0.contains("not valid json") })

        // Recovery writes a fresh v2 payload without destroying the backup copy.
        store.saveAppSettings(["com.example.recovered": .standard])
        #expect(storage.values[keys.backupKey(for: keys.appSettings)] == corruptAppSettings)
        #expect(storage.values[keys.appSettings] != corruptAppSettings)
        let recovered = storage.makeStore().load()
        #expect(recovered.appSettings?["com.example.recovered"] == .standard)
    }

    @Test("Failed legacy migration does not overwrite original payload")
    func failedLegacyMigrationPreservesOriginal() {
        let storage = MemoryPersistenceStorage()
        let keys = EnginePersistenceStore.Keys.self
        let corruptLegacy = Data("{ broken legacy payload".utf8)
        storage.values[keys.legacyAppSettings] = corruptLegacy

        let store = storage.makeStore()
        let loaded = store.load()
        #expect(loaded.appSettings == nil)
        #expect(store.diagnostics.contains(.invalidPayload(domain: .appSettings, schemaVersion: 1)))
        #expect(storage.values[keys.legacyAppSettings] == corruptLegacy)
        #expect(storage.values[keys.appSettings] == nil)

        // Even a later successful save must leave the legacy original untouched.
        store.saveAppSettings(["com.example.new": .standard])
        #expect(storage.values[keys.legacyAppSettings] == corruptLegacy)
        #expect(storage.values[keys.appSettings] != nil)
    }

    @Test("Missing optional fields default and unknown string identifiers stay safe")
    func missingOptionalFieldsAndUnknownIdentifiers() {
        let storage = MemoryPersistenceStorage()
        let keys = EnginePersistenceStore.Keys.self
        storage.values[keys.appSettings] = Data("""
        {
          "schemaVersion": 2,
          "entries": {
            "com.example.partial": {
              "volume": 1.25,
              "eqPresetID": "unknown-persisted-identifier"
            }
          }
        }
        """.utf8)
        storage.values[keys.masterState] = Data("""
        {"schemaVersion": 2, "entries": {"muted": true}}
        """.utf8)

        let loaded = storage.makeStore().load()
        let partial = loaded.appSettings?["com.example.partial"]
        #expect(partial?.volume == 1.25)
        #expect(partial?.muted == false)
        #expect(partial?.preferredOutputUID == "default")
        #expect(partial?.eqPresetID == "unknown-persisted-identifier")
        #expect(partial?.eqEnabled == true)
        #expect(partial?.bandsDB == Array(repeating: 0, count: 10))
        #expect(partial?.highPassHz == EQPreset.defaultHighPassHz)
        #expect(partial?.stereoPan == 0)
        #expect(partial?.overdriveEnabled == false)
        #expect(partial?.magicBoost == false)
        #expect(partial?.pinned == false)

        #expect(loaded.masterState == PersistedMasterState(
            volume: PersistedMasterState.standard.volume,
            muted: true,
            balance: PersistedMasterState.standard.balance
        ))
    }

    @Test("Snapshot tracker encodes only changed persistence domains")
    func snapshotTrackerDirtyDomains() {
        var tracker = PersistenceSnapshotTracker()
        let settings = AppAudioSettings.standard
        let preset = EQPreset(
            id: "custom-snapshot",
            name: "Snapshot",
            preampDB: 0,
            bandsDB: Array(repeating: 0, count: 10),
            highPassHz: 120,
            isCustom: true
        )
        let master = PersistedMasterState(volume: 0.6, muted: false, balance: 0)
        tracker.reset(
            appSettings: ["com.example.app": settings],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: master
        )
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": settings],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: master
        ).isEmpty)

        // Runtime-only pid fallback entries never dirty persisted app settings.
        var withPID = settings
        withPID.volume = 2
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": settings, "pid.123": withPID],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: master
        ).isEmpty)

        let nextMaster = PersistedMasterState(volume: 0.4, muted: false, balance: 0)
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": settings],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: nextMaster
        ) == .masterState)
        tracker.markMasterStatePersisted(nextMaster)
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": settings],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: nextMaster
        ).isEmpty)

        var changedSettings = settings
        changedSettings.volume = 1.5
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": changedSettings],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: nextMaster
        ) == .appSettings)
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": settings],
            customPresets: [],
            forceSoftware: ["usb": true],
            masterState: nextMaster
        ) == .customPresets)
        #expect(tracker.dirtyFlags(
            appSettings: ["com.example.app": settings],
            customPresets: [preset],
            forceSoftware: ["usb": false],
            masterState: nextMaster
        ) == .forceSoftware)

        tracker.markAppSettingsPersisted(["com.example.app": changedSettings])
        #expect(!tracker.dirtyFlags(
            appSettings: ["com.example.app": changedSettings],
            customPresets: [preset],
            forceSoftware: ["usb": true],
            masterState: nextMaster
        ).contains(.appSettings))
    }

    @Test("Ephemeral pid fallback settings are never persisted and are pruned on exit")
    func ephemeralPIDSettings() {
        var settings: [String: AppAudioSettings] = [
            "com.example.stable": .standard,
            "pid.100": .standard,
            "pid.200": .standard
        ]
        #expect(EphemeralSettingsPolicy.isEphemeral("pid.100"))
        #expect(EphemeralSettingsPolicy.isEphemeral("pid.42.helper"))
        #expect(!EphemeralSettingsPolicy.isEphemeral("com.example.stable"))
        #expect(EphemeralSettingsPolicy.persistentSubset(settings).keys.sorted() == ["com.example.stable"])

        // Process 200 exits; its fallback settings disappear immediately.
        let removed = EphemeralSettingsPolicy.pruneStaleEphemeral(
            &settings,
            liveBundleIDs: ["com.example.stable", "pid.100"]
        )
        #expect(removed == ["pid.200"])
        #expect(settings.keys.sorted() == ["com.example.stable", "pid.100"])

        // Both live fallback and an exited fallback are pruned on the next pass;
        // a new process reusing PID 100 starts from standard defaults.
        #expect(EphemeralSettingsPolicy.pruneStaleEphemeral(
            &settings,
            liveBundleIDs: ["com.example.stable"]
        ) == ["pid.100"])
        #expect(settings["pid.100"] == nil)
        #expect(settings.keys.sorted() == ["com.example.stable"])

        // Persistence round-trip filters runtime pid.* keys even if present in
        // engine state or in older stored payloads.
        let storage = MemoryPersistenceStorage()
        let store = storage.makeStore()
        var loudPID = AppAudioSettings.standard
        loudPID.volume = 2
        store.saveAppSettings(["com.example.stable": .standard, "pid.100": loudPID])
        let saved = storage.makeStore().load()
        #expect(saved.appSettings?.keys.sorted() == ["com.example.stable"])

        let keys = EnginePersistenceStore.Keys.self
        storage.values[keys.appSettings] = Data("""
        {
          "schemaVersion": 2,
          "entries": {
            "com.example.stable": {"volume": 1.0},
            "pid.300": {"volume": 2.0}
          }
        }
        """.utf8)
        let loaded = storage.makeStore().load()
        #expect(loaded.appSettings?.keys.sorted() == ["com.example.stable"])
    }

    @Test("Validation rejects non-finite records and clamps finite ranges")
    func validationClampsAndRejectsInvalidRecords() {
        var settings = AppAudioSettings.standard
        settings.volume = .nan
        #expect(settings.validatedForPersistence() == nil)

        settings = .standard
        settings.preampDB = .infinity
        #expect(settings.validatedForPersistence() == nil)

        settings = .standard
        settings.bandsDB = [0, 0]
        #expect(settings.validatedForPersistence() == nil)

        settings = .standard
        settings.volume = 9
        settings.preampDB = 99
        settings.bandsDB = Array(repeating: 99, count: 10)
        settings.highPassHz = 500
        settings.stereoPan = -9
        settings.preferredOutputUID = ""
        settings.eqPresetID = ""
        settings.overdriveEnabled = false
        let clamped = settings.validatedForPersistence()
        #expect(clamped?.volume == 2)
        #expect(clamped?.preampDB == 12)
        #expect(clamped?.bandsDB == Array(repeating: 12, count: 10))
        #expect(clamped?.highPassHz == 240)
        #expect(clamped?.stereoPan == -1)
        #expect(clamped?.preferredOutputUID == "default")
        #expect(clamped?.eqPresetID == "flat")

        settings.overdriveEnabled = true
        settings.volume = 3.5
        #expect(settings.validatedForPersistence()?.volume == 3.5)
        settings.volume = 9
        #expect(settings.validatedForPersistence()?.volume == 4)

        var preset = EQPreset(id: "p", name: "P", preampDB: 0, bandsDB: [0, 0], isCustom: true)
        #expect(preset.validatedForPersistence() == nil)
        preset = EQPreset(
            id: "p",
            name: "P",
            preampDB: -20,
            bandsDB: Array(repeating: -20, count: 10),
            highPassHz: 500,
            isCustom: true
        )
        let clampedPreset = preset.validatedForPersistence()
        #expect(clampedPreset?.preampDB == -12)
        #expect(clampedPreset?.bandsDB == Array(repeating: -12, count: 10))
        #expect(clampedPreset?.highPassHz == 240)
        #expect(EQPreset(id: "", name: "P", preampDB: 0, bandsDB: Array(repeating: 0, count: 10)).validatedForPersistence() == nil)
        #expect(EQPreset(id: "p", name: "   ", preampDB: 0, bandsDB: Array(repeating: 0, count: 10)).validatedForPersistence() == nil)

        #expect(PersistedMasterState(volume: .nan, muted: true, balance: .infinity).validated()
            == PersistedMasterState(volume: 0.75, muted: true, balance: 0))
        #expect(PersistedMasterState(volume: 5, muted: false, balance: -9, inputVolume: .nan).validated()
            == PersistedMasterState(volume: 1, muted: false, balance: -1, inputVolume: 0.8))
        #expect(PersistedMasterState(volume: 0.5, muted: false, balance: 0, inputVolume: 3, inputMuted: true).validated()
            == PersistedMasterState(volume: 0.5, muted: false, balance: 0, inputVolume: 1, inputMuted: true))
    }
}

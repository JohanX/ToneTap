# Persistence Schema & Recovery (F3)

ToneTap stores engine preferences in `UserDefaults` through
`EnginePersistenceStore` (`Sources/ToneTapCore/Audio/EnginePersistence.swift`).

## Schema history

| Schema | Keys | Format |
|---|---|---|
| 1 (legacy, read-only) | `tonetap.appSettings.v1`, `tonetap.customPresets.v1`, `tonetap.forceSoftwareByUID.v1`, `tonetap.masterState.v1` | Raw `[String: AppAudioSettings]`, `[EQPreset]`, `[String: Bool]`, `PersistedMasterState` JSON produced before versioned envelopes |
| 2 (current) | `tonetap.appSettings.v2`, `tonetap.customPresets.v2`, `tonetap.forceSoftwareByUID.v2`, `tonetap.masterState.v2` | `{"schemaVersion": 2, "entries": …}` envelope |

Current version: `EnginePersistenceStore.currentSchemaVersion == 2`.

### Migration

- On launch, each domain loads its v2 key first.
- If no v2 payload exists but a legacy v1 key does, the legacy payload is
  decoded entry-by-entry, validated, and written as a v2 envelope. The legacy
  v1 payload is never modified or deleted, so it remains a durable backup.
- Schema 1 remains supported for migration. Envelope versions newer than 2 are
  treated as unsupported: the app logs a diagnostic, backs up the payload, and
  falls back to defaults without overwriting until a later save (the backup key
  keeps the original bytes).
- Unreadable v2 payloads are copied to `<v2-key>.backup` (first corrupt payload
  wins; existing backup is not overwritten), diagnosed, and ignored in favor of
  defaults. A subsequent save writes fresh v2 data while the backup remains.

## Validation rules

Each entry is decoded independently so one malformed app or preset does not
discard other valid entries. Invalid records are dropped and counted in
diagnostics.

- `AppAudioSettings`: finite required values; volume clamped to `0...2` (or
  `0...4` with overdrive); preamp and exactly 10 bands finite and clamped to
  `-12...12`; high-pass `20...240 Hz`; stereo pan `-1...1`; empty
  `preferredOutputUID`/`eqPresetID` fall back to `"default"`/`"flat"`.
- `EQPreset`: non-empty id and name; finite preamp/bands (exactly 10 bands) and
  high-pass, clamped to the same ranges. Missing optional `highPassHz` decodes
  to `20` (`EQPreset.defaultHighPassHz`).
- `PersistedMasterState`: finite volume clamped to `0...1`, finite balance
  clamped to `-1...1`, finite input volume clamped to `0...1`; non-finite
  values fall back to standard defaults. `inputVolume`/`inputMuted` are
  optional for older payloads (defaults `0.8`/`false`).
- `[String: Bool]` force-software overrides: non-empty device UID keys with a
  JSON boolean value; malformed entries are dropped.
- Ephemeral `pid.<pid>` fallback app settings are never saved and are filtered
  from loaded payloads; runtime entries are pruned when their process leaves
  the live app list (`EphemeralSettingsPolicy`).
- Missing optional fields in `AppAudioSettings` and `PersistedMasterState`
  decode to standard defaults for backward compatibility.

## Diagnostics

`EnginePersistenceStore` records `PersistenceDiagnostic` values and logs
domain, schema version, failure category, and dropped-entry counts only. Raw
payloads, bundle identifiers, and user data are never written to logs.

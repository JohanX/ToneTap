import Foundation
import Testing
@testable import ToneTapCore

@Suite("Models & presets")
struct ModelTests {
    @Test("Theme override resolves system mode from the current system appearance")
    func themeResolution() {
        #expect(ThemeMode.resolveIsDark(override: "dark", systemIsDark: false))
        #expect(ThemeMode.resolveIsDark(override: "dark", systemIsDark: true))
        #expect(!ThemeMode.resolveIsDark(override: "light", systemIsDark: false))
        #expect(!ThemeMode.resolveIsDark(override: "light", systemIsDark: true))
        #expect(ThemeMode.resolveIsDark(override: "system", systemIsDark: true))
        #expect(!ThemeMode.resolveIsDark(override: "system", systemIsDark: false))
        // Unknown persisted values fall back to system rather than forcing dark.
        #expect(!ThemeMode.resolveIsDark(override: "invalid", systemIsDark: false))
        #expect(ThemeMode.resolveIsDark(override: "invalid", systemIsDark: true))
    }

    @Test("Built-in presets are complete and uniquely identified")
    func builtInPresets() {
        let presets = BuiltInPresets.all
        #expect(presets.count == 10)
        #expect(Set(presets.map(\.id)).count == presets.count)
        #expect(presets.first?.id == "flat")
        #expect(presets.allSatisfy { !$0.isCustom })
        #expect(presets.allSatisfy { $0.bandsDB.count == 10 })
        #expect(presets.allSatisfy { $0.highPassHz == EQPreset.defaultHighPassHz })
        #expect(presets.allSatisfy { $0.bandsDB.allSatisfy { (-12...12).contains($0) } })
        #expect(presets.allSatisfy { (-12...12).contains($0.preampDB) })

        let bassBoost = presets.first { $0.id == "bass-boost" }
        #expect(bassBoost != nil)
        #expect(bassBoost?.bandsDB.first == 6.0)
        #expect(bassBoost?.preampDB == -3.0)
    }

    @Test("Default app settings are unity pass-through")
    func unityPassThrough() {
        var settings = AppAudioSettings.standard
        #expect(settings.isUnityPassThrough)

        settings.volume = 2.0
        #expect(!settings.isUnityPassThrough)

        settings.volume = 1.0
        settings.muted = true
        #expect(!settings.isUnityPassThrough)

        settings.muted = false
        settings.bandsDB[0] = 3.0
        #expect(!settings.isUnityPassThrough)

        settings.bandsDB[0] = 0.0
        settings.magicBoost = true
        #expect(!settings.isUnityPassThrough)

        settings.magicBoost = false
        settings.preferredOutputUID = "some-device"
        #expect(!settings.isUnityPassThrough)

        settings.preferredOutputUID = "default"
        settings.stereoPan = -0.5
        #expect(!settings.isUnityPassThrough)
    }

    @Test("Overdrive ceiling clamps volume at engine boundaries")
    func overdriveCeiling() {
        var settings = AppAudioSettings.standard
        settings.volume = 3.5
        settings.enforceVolumeRange()
        #expect(settings.volume == 2.0)

        settings.overdriveEnabled = true
        settings.volume = 3.5
        settings.enforceVolumeRange()
        #expect(settings.volume == 3.5)

        settings.volume = 9.0
        settings.enforceVolumeRange()
        #expect(settings.volume == 4.0)

        settings.volume = -1.0
        settings.enforceVolumeRange()
        #expect(settings.volume == 0.0)

        // Disabling overdrive after boosting must re-clamp.
        settings.volume = 3.0
        settings.overdriveEnabled = false
        settings.enforceVolumeRange()
        #expect(settings.volume == 2.0)

        // Non-finite persisted values fall back safely instead of trapping.
        settings.volume = .nan
        settings.enforceVolumeRange()
        #expect(settings.volume == 1.0)
    }

    @Test("Preset apply carries high-pass state and Flat resets it")
    func presetHighPassConsistency() {
        var settings = AppAudioSettings.standard
        settings.highPassHz = 120
        var preset = EQPreset(
            id: "custom-hpf",
            name: "HPF Preset",
            preampDB: -2,
            bandsDB: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            highPassHz: 160,
            isCustom: true
        )
        let encoded = try? JSONEncoder().encode(preset)
        #expect(encoded != nil)
        if let encoded,
           let decoded = try? JSONDecoder().decode(EQPreset.self, from: encoded) {
            preset = decoded
            #expect(decoded.highPassHz == 160)
        }

        settings.apply(preset: preset)
        #expect(settings.eqPresetID == "custom-hpf")
        #expect(settings.eqEnabled)
        #expect(settings.highPassHz == 160)

        settings.eqEnabled = false
        settings.apply(preset: BuiltInPresets.all[0])
        #expect(settings.eqPresetID == "flat")
        #expect(settings.eqEnabled)
        #expect(settings.highPassHz == EQPreset.defaultHighPassHz)
        #expect(settings.bandsDB.allSatisfy { $0 == 0 })

        // Reset behaves like selecting Flat.
        settings.highPassHz = 180
        settings.eqEnabled = false
        settings.resetEQ()
        #expect(settings.eqPresetID == "flat")
        #expect(settings.eqEnabled)
        #expect(settings.highPassHz == EQPreset.defaultHighPassHz)
    }

    @Test("Legacy presets without highPassHz decode with HPF disabled")
    func legacyPresetDecode() throws {
        let json = """
        {"id":"custom-old","name":"Old","preampDB":-1,"bandsDB":[0,0,0,0,0,0,0,0,0,0],"isCustom":true}
        """
        let preset = try JSONDecoder().decode(EQPreset.self, from: Data(json.utf8))
        #expect(preset.highPassHz == EQPreset.defaultHighPassHz)
        #expect(preset.isCustom)
    }

    @Test("AppAudioSettings round-trips through JSON")
    func settingsCodableRoundTrip() throws {
        var settings = AppAudioSettings.standard
        settings.volume = 1.75
        settings.muted = true
        settings.preferredOutputUID = "m-audio-air-192-4"
        settings.bandsDB = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
        settings.highPassHz = 120
        settings.stereoPan = 0.25
        settings.overdriveEnabled = true
        settings.magicBoost = true
        settings.pinned = true

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppAudioSettings.self, from: data)
        #expect(decoded == settings)
    }

    @Test("Settings delta classifies control changes by audio impact")
    func settingsDeltaClassification() {
        let base = AppAudioSettings.standard

        var volume = base
        volume.volume = 1.5
        let volumeDelta = AppSettingsDelta(old: base, new: volume)
        #expect(volumeDelta.gainChanged)
        #expect(!volumeDelta.dspChanged && !volumeDelta.routingChanged && !volumeDelta.balanceChanged)
        #expect(volumeDelta.affectsAudioProcessing)

        var muted = base
        muted.muted = true
        #expect(AppSettingsDelta(old: base, new: muted).gainChanged)

        var pan = base
        pan.stereoPan = -0.4
        let panDelta = AppSettingsDelta(old: base, new: pan)
        #expect(panDelta.balanceChanged && !panDelta.dspChanged)

        var eq = base
        eq.bandsDB[2] = 4.0
        let eqDelta = AppSettingsDelta(old: base, new: eq)
        #expect(eqDelta.dspChanged && !eqDelta.gainChanged)
        var bypass = base
        bypass.eqEnabled = false
        #expect(AppSettingsDelta(old: base, new: bypass).dspChanged)
        var boost = base
        boost.magicBoost = true
        #expect(AppSettingsDelta(old: base, new: boost).dspChanged)
        var hpf = base
        hpf.highPassHz = 120
        #expect(AppSettingsDelta(old: base, new: hpf).dspChanged)

        var route = base
        route.preferredOutputUID = "com.example.device"
        #expect(AppSettingsDelta(old: base, new: route).routingChanged)

        var pin = base
        pin.pinned = true
        pin.eqPresetID = "bass-boost"
        pin.overdriveEnabled = true
        let metadataDelta = AppSettingsDelta(old: base, new: pin)
        #expect(metadataDelta.metadataChanged && !metadataDelta.affectsAudioProcessing)

        #expect(AppSettingsDelta(old: base, new: base).isEmpty)
    }

    @Test("Custom preset IDs are unique UUIDs independent of slug and preserve legacy IDs")
    func customPresetIDs() throws {
        let fixedUUID = UUID(uuidString: "12345678-1234-5678-1234-567812345678")!
        let first = CustomPresetID.make(existingIDs: [], uuid: fixedUUID)
        #expect(first == "custom-12345678-1234-5678-1234-567812345678")
        #expect(first != "custom-my-song-1700000000")

        // Same UUID/second/slug collision falls back to a unique suffix.
        let second = CustomPresetID.make(existingIDs: [first], uuid: fixedUUID)
        let third = CustomPresetID.make(existingIDs: [first, second], uuid: fixedUUID)
        #expect(second == first + "-1")
        #expect(third == first + "-2")
        #expect(Set([first, second, third]).count == 3)

        // Random IDs for names that would slug-collide are distinct.
        let a = CustomPresetID.make(existingIDs: [first, second, third])
        let b = CustomPresetID.make(existingIDs: [first, second, third, a])
        #expect(a != b)
        #expect(a.hasPrefix("custom-"))
        #expect(b.hasPrefix("custom-"))

        // Legacy IDs remain loadable and selection/deletion can target by exact ID.
        let legacyJSON = """
        {"id":"custom-my-song-1700000000","name":"My Song","preampDB":0,"bandsDB":[0,0,0,0,0,0,0,0,0,0],"isCustom":true}
        """
        let legacy = try JSONDecoder().decode(EQPreset.self, from: Data(legacyJSON.utf8))
        #expect(legacy.id == "custom-my-song-1700000000")
        #expect(legacy.id != first)
        #expect(legacy.name == "My Song")
    }

    @Test("Status item presentation deduplicates rounded percent and mute state")
    func statusItemPresentation() {
        let normal = StatusItemPresentation.make(volume: 0.604, muted: false)
        #expect(normal.title == " 60%")
        #expect(normal.symbolName == "slider.horizontal.3")
        #expect(normal.percent == 60)
        #expect(StatusItemPresentation.make(volume: 0.6004, muted: false) == normal)

        // First hardware volume step above zero (1/16) must display 6%, not 0%.
        let firstStep = StatusItemPresentation.make(volume: 0.0625, muted: false)
        #expect(firstStep.title == " 6%")
        #expect(firstStep.percent == 6)
        #expect(!firstStep.muted)

        let muted = StatusItemPresentation.make(volume: 0.604, muted: true)
        #expect(muted.title == " Muted")
        #expect(muted.symbolName == "speaker.slash.fill")
        #expect(muted != normal)

        // Integral state changes are distinct; non-finite input formats safely.
        #expect(StatusItemPresentation.make(volume: 0.62, muted: false) != normal)
        let safeNaN = StatusItemPresentation.make(volume: .nan, muted: false)
        #expect(safeNaN.title == " 0%")
        #expect(safeNaN.percent == 0)
    }

    @Test("EQProcessor exposes the standard 10-band frequency grid")
    func eqFrequencies() {
        #expect(EQProcessor.frequencies == [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
    }
}

@MainActor
private final class PersisterWriteBox {
    var count = 0
}

@Suite("Debounced persistence")
struct DebouncedPersisterTests {
    @Test("High-frequency edits coalesce and flush writes the latest value")
    @MainActor
    func coalescesAndFlushesLatestValue() async throws {
        var value = 0
        var writes: [Int] = []
        let persister = DebouncedPersister(delay: .milliseconds(30)) {
            writes.append(value)
        }

        value = 1
        persister.schedule()
        value = 2
        persister.schedule()
        value = 3
        persister.schedule()
        #expect(writes.isEmpty)

        // Wait for the trailing write without relying on a tight fixed sleep.
        for _ in 0..<200 where writes.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(writes == [3])

        // A pending debounce followed by flush must persist the latest value
        // immediately and cancel the trailing write.
        value = 4
        persister.schedule()
        persister.flush()
        #expect(writes == [3, 4])
        try await Task.sleep(for: .milliseconds(60))
        #expect(writes == [3, 4])
    }

    @Test("Flush and cancel perform no write when nothing is pending")
    @MainActor
    func flushOnlyPending() async throws {
        let box = PersisterWriteBox()
        let persister = DebouncedPersister(delay: .milliseconds(20)) {
            box.count += 1
        }

        persister.flush()
        persister.cancel()
        persister.flush()
        #expect(box.count == 0)
        #expect(!persister.hasPendingWrite)

        persister.schedule()
        #expect(persister.hasPendingWrite)
        persister.cancel()
        #expect(!persister.hasPendingWrite)
        persister.flush()
        try await Task.sleep(for: .milliseconds(50))
        #expect(box.count == 0)

        persister.schedule()
        persister.flush()
        #expect(box.count == 1)
        #expect(!persister.hasPendingWrite)
        persister.flush()
        try await Task.sleep(for: .milliseconds(50))
        #expect(box.count == 1)
    }
}

import Foundation
import Testing
@testable import ToneTapCore

@Suite("Models & presets")
struct ModelTests {
    @Test("Built-in presets are complete and uniquely identified")
    func builtInPresets() {
        let presets = BuiltInPresets.all
        #expect(presets.count == 10)
        #expect(Set(presets.map(\.id)).count == presets.count)
        #expect(presets.first?.id == "flat")
        #expect(presets.allSatisfy { !$0.isCustom })
        #expect(presets.allSatisfy { $0.bandsDB.count == 10 })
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

    @Test("EQProcessor exposes the standard 10-band frequency grid")
    func eqFrequencies() {
        #expect(EQProcessor.frequencies == [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
    }
}

import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Persistence

extension AudioTapEngine {
    // MARK: - Persistence

    struct PersistedMasterState: Codable {
        let volume: Float
        let muted: Bool
        let balance: Float
    }

    /// Coalesces high-frequency UI edits (slider drags) into a single write while
    /// keeping persistence responsive. Call `flushPendingPersistence()` before quit.
    func schedulePersistState() {
        persistenceScheduler.schedule()
    }

    func flushPendingPersistence() {
        persistenceScheduler.flush()
    }

    func persistState() {
        if let data = try? JSONEncoder().encode(appSettings) {
            defaults.set(data, forKey: settingsKey)
        }
        if let data = try? JSONEncoder().encode(customPresets) {
            defaults.set(data, forKey: customPresetsKey)
        }
        if let data = try? JSONEncoder().encode(forceSoftwareByUID) {
            defaults.set(data, forKey: forceSoftwareKey)
        }
        let master = PersistedMasterState(volume: masterVolume, muted: masterMuted, balance: masterBalance)
        if let data = try? JSONEncoder().encode(master) {
            defaults.set(data, forKey: masterStateKey)
        }
    }

    func loadPersistedState() {
        if let data = defaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode([String: AppAudioSettings].self, from: data) {
            var sanitized = decoded
            for (bundleID, var settings) in sanitized {
                settings.enforceVolumeRange()
                sanitized[bundleID] = settings
            }
            appSettings = sanitized
        }
        if let data = defaults.data(forKey: customPresetsKey),
           let decoded = try? JSONDecoder().decode([EQPreset].self, from: data) {
            customPresets = decoded
        }
        if let data = defaults.data(forKey: forceSoftwareKey),
           let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) {
            forceSoftwareByUID = decoded
        }
        if let data = defaults.data(forKey: masterStateKey),
           let decoded = try? JSONDecoder().decode(PersistedMasterState.self, from: data) {
            masterVolume = decoded.volume
            masterMuted = decoded.muted
            masterBalance = decoded.balance
        }
    }
}

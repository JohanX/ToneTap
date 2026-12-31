import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Persistence

extension AudioTapEngine {
    // MARK: - Persistence

    /// Coalesces high-frequency UI edits (slider drags) into a single write while
    /// keeping persistence responsive. Call `flushPendingPersistence()` before quit.
    func schedulePersistState() {
        persistenceScheduler.schedule()
    }

    func flushPendingPersistence() {
        persistenceScheduler.flush()
    }

    func persistState() {
        let store = persistenceStore
        store.saveAppSettings(appSettings)
        store.saveCustomPresets(customPresets)
        store.saveForceSoftware(forceSoftwareByUID)
        store.saveMasterState(PersistedMasterState(
            volume: masterVolume,
            muted: masterMuted,
            balance: masterBalance,
            inputVolume: inputVolume,
            inputMuted: inputMuted
        ))
    }

    func loadPersistedState() {
        let loaded = persistenceStore.load()
        if let appSettings = loaded.appSettings {
            self.appSettings = appSettings
        }
        if let customPresets = loaded.customPresets {
            self.customPresets = customPresets
        }
        if let forceSoftwareByUID = loaded.forceSoftwareByUID {
            self.forceSoftwareByUID = forceSoftwareByUID
        }
        if let masterState = loaded.masterState {
            masterVolume = masterState.volume
            masterMuted = masterState.muted
            masterBalance = masterState.balance
            inputVolume = masterState.inputVolume
            inputMuted = masterState.inputMuted
        }
    }
}

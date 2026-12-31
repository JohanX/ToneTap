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

    /// Persists immediately and cancels any pending debounced write so a
    /// mutation that already schedules persistence cannot double-write.
    func persistImmediately() {
        persistenceScheduler.cancel()
        persistState()
    }

    func currentMasterState() -> PersistedMasterState {
        PersistedMasterState(
            volume: masterVolume,
            muted: masterMuted,
            balance: masterBalance,
            inputVolume: inputVolume,
            inputMuted: inputMuted
        )
    }

    func persistState() {
        let store = persistenceStore
        let master = currentMasterState().validated()
        let dirty = persistenceTracker.dirtyFlags(
            appSettings: appSettings,
            customPresets: customPresets,
            forceSoftware: forceSoftwareByUID,
            masterState: master
        )
        if dirty.contains(.appSettings),
           store.saveAppSettings(appSettings) {
            persistenceTracker.markAppSettingsPersisted(appSettings)
        }
        if dirty.contains(.customPresets),
           store.saveCustomPresets(customPresets) {
            persistenceTracker.markCustomPresetsPersisted(customPresets)
        }
        if dirty.contains(.forceSoftware),
           store.saveForceSoftware(forceSoftwareByUID) {
            persistenceTracker.markForceSoftwarePersisted(forceSoftwareByUID)
        }
        if dirty.contains(.masterState),
           store.saveMasterState(master) {
            persistenceTracker.markMasterStatePersisted(master.validated())
        }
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
        // Seed dirty tracking with the state that was loaded (or engine
        // defaults when no payload existed), so the first write encodes only
        // domains that actually change after launch.
        persistenceTracker.reset(
            appSettings: appSettings,
            customPresets: customPresets,
            forceSoftware: forceSoftwareByUID,
            masterState: currentMasterState()
        )
    }
}

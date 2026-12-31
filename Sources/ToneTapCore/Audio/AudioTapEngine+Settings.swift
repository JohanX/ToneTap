import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import Foundation
import OSLog

// MARK: - Per-App Settings, Presets & EQ

extension AudioTapEngine {
    // MARK: - Per-App Settings, Routing & EQ

    public func settings(for bundleID: String) -> AppAudioSettings {
        appSettings[bundleID] ?? .standard
    }

    public func deviceDisplayName(for outputUID: String) -> String {
        if outputUID == "default" {
            return "Default"
        }
        return outputDevices.first(where: { $0.uid == outputUID })?.name ?? "Disconnected"
    }

    public func presetDisplayName(for presetID: String) -> String {
        if let preset = allPresets.first(where: { $0.id == presetID }) {
            return preset.name
        }
        return "Custom"
    }

    public func updateSettings(for bundleID: String, mutate: (inout AppAudioSettings) -> Void) {
        var current = settings(for: bundleID)
        let previous = current
        mutate(&current)
        current.enforceVolumeRange()
        guard current != previous else { return }

        appSettings[bundleID] = current
        schedulePersistState()
        defer { syncPollingState() }

        let delta = AppSettingsDelta(old: previous, new: current)
        guard delta.affectsAudioProcessing else { return }
        guard let app = runningApps.first(where: { $0.bundleID == bundleID }) else { return }

        if delta.routingChanged || current.isUnityPassThrough {
            reconcileTap(for: app)
            return
        }

        if let existing = activeTaps[bundleID] {
            var updated = existing
            if delta.dspChanged {
                let desiredDSP = TapDSPConfiguration(settings: current)
                if updated.appliedDSP != desiredDSP {
                    let result = updated.processor.configure(
                        bandsDB: current.bandsDB,
                        preampDB: current.preampDB,
                        highPassHz: current.highPassHz,
                        enabled: current.eqEnabled,
                        magicBoost: current.magicBoost
                    )
                    // Only record the desired DSP state when the processor accepted
                    // it; a failed setup allocation leaves appliedDSP stale so the
                    // next reconciliation pass retries.
                    if result == .applied {
                        updated.appliedDSP = desiredDSP
                    }
                }
            }
            if delta.gainChanged || delta.balanceChanged {
                let desiredGain = tapProcessorGain(
                    targetDeviceUID: updated.targetDeviceUID,
                    settings: current
                )
                if updated.appliedGainBalance != desiredGain {
                    applyAppTapGainAndBalance(
                        to: updated.processor,
                        targetDeviceUID: updated.targetDeviceUID,
                        settings: current
                    )
                    updated.appliedGainBalance = desiredGain
                }
            }
            activeTaps[bundleID] = updated
        } else {
            reconcileTap(for: app)
        }
    }

    public func updateVolume(for app: RunningAudioApp, gain: Float) {
        updateSettings(for: app.bundleID) { s in
            s.volume = gain
            s.enforceVolumeRange()
            if s.volume > 0 && s.muted { s.muted = false }
        }
    }

    public func toggleMute(for app: RunningAudioApp) {
        updateSettings(for: app.bundleID) { s in
            s.muted.toggle()
        }
    }

    public func routeApp(_ app: RunningAudioApp, toDeviceUID deviceUID: String) {
        updateSettings(for: app.bundleID) { s in
            s.preferredOutputUID = deviceUID
        }
    }

    public func applyPreset(_ preset: EQPreset, to app: RunningAudioApp) {
        updateSettings(for: app.bundleID) { s in
            s.apply(preset: preset)
        }
    }

    public func resetAppEQ(_ app: RunningAudioApp) {
        updateSettings(for: app.bundleID) { s in
            s.resetEQ()
        }
    }

    public func saveCustomPreset(name: String, from app: RunningAudioApp) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Enter a preset name." }
        guard trimmed.count <= 32 else { return "Keep the name under 32 characters." }
        if allPresets.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "A preset with that name already exists."
        }
        let s = settings(for: app.bundleID)
        let slug = trimmed.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        let preset = EQPreset(
            id: "custom-\(slug)-\(Int(Date().timeIntervalSince1970))",
            name: trimmed,
            preampDB: s.preampDB,
            bandsDB: s.bandsDB,
            highPassHz: s.highPassHz,
            isCustom: true
        )
        customPresets.append(preset)
        updateSettings(for: app.bundleID) { $0.eqPresetID = preset.id }
        persistImmediately()
        return nil
    }

    public func deleteCustomPreset(id: String) {
        customPresets.removeAll { $0.id == id }
        for (bundleID, var s) in appSettings where s.eqPresetID == id {
            s.eqPresetID = "custom-modified"
            appSettings[bundleID] = s
        }
        persistImmediately()
    }
}

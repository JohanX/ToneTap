# ToneTap Code Review Report

**Project:** ToneTap — macOS per-app audio volume/EQ mixer (Swift 6, SwiftUI/AppKit, CoreAudio process taps)
**Review date:** 2026-12-31
**Review method:** 4 parallel read-only reviewers — performance, security, edge cases, open exploration — followed by code-level verification of every High/Medium finding, deduplication, and prioritization.
**Companion checklist:** `docs/REVIEW_TODO.md` (same 29 items, checkbox form)
**Unified plan (includes external ChatGPT review + items U1–U5):** `docs/UNIFIED_REMEDIATION_PLAN.md`

---

## 1. Executive Summary

| Severity | Unique items | Summary |
|---|---:|---|
| **High (P0)** | 2 | Hardware volume/mute not neutralized in software-volume mode (double attenuation / silence); HUD walks the Accessibility tree on every volume key repeat |
| **Medium (P1)** | 12 | Persistence validation & migration gaps, hardened runtime missing, stale DSP after sample-rate change, preset/HPF state inconsistency, side drawer orphaned on app quit, input sync asymmetry, `pid.*` settings leak, process-object liveness/PID-reuse, no global-tap retry after permission grant, listener UID reuse, overdrive clamp bypass, HUD AX force-casts/private API |
| **Medium/Low Perf (P2)** | 10 | EQ curve recompute & missing Magic Boost, meter row invalidation, RT callback hot path, device refresh stale state, listener retry, status item churn, eager HUD, persistence churn, poll allocations, full device re-probe |
| **Low (P3)** | 5 | Stale `lastError`, mute key repeat toggling, preset ID collisions, test script toolchain mixing, test coverage gaps / README overstatement |

**Raw findings:** 37 across the four reviewers → **29 unique items** after deduplication (8 duplicates merged).
**False positives:** none. Several findings were calibrated down in severity/confidence (see §6).

**Overall:** The audio architecture is well designed — real-time lock discipline, tap/aggregate/IOProc failure cleanup, buffer bounds handling, and polling/metering gating are solid. The most important defects are state-management gaps at mode/route boundaries (hardware↔software, device sample rate, app exit, permission grant) and persistence input hardening.

---

## 2. Priority Definitions

| Priority | Meaning | Action |
|---|---|---|
| **P0 — High** | User-visible audio corruption (double attenuation/silence) or main-thread input stalls | Fix immediately, release blocker |
| **P1 — Medium** | Correctness bugs, crash/trap vectors, local security hardening, medium performance impact | Fix in current cycle |
| **P2 — Medium/Low perf** | Measurable CPU/UI/IO waste or edge-case state staleness with limited blast radius | Fix next cycle / opportunistic |
| **P3 — Low** | Low-impact bugs, maintainability/tooling, tests & docs | Backlog |

---

## 3. Findings & Remediation by Priority

Each item lists source IDs from the original reviews (`P` performance, `S` security, `E` edge cases, `R` random exploration), verified locations, evidence, and remediation. Effort: **S** ≤ half day, **M** 1–2 days, **L** 3+ days.

### P0 — High

#### F1. Hardware volume/mute not neutralized when entering software-volume mode — `E1` · Effort M
- **Location:** `Sources/ToneTapCore/Audio/MasterOutputPolicy.swift:181-212`, `Sources/ToneTapCore/Audio/AudioTapEngine+Volume.swift:345-385`
- **Finding:** `MasterOutputController.apply` enters `.softwareVolume` (balance ≥ 0.01, Force software, or hardware-write fallback) and starts the global tap with gain `masterVolume`, but never writes hardware volume `1.0` or clears hardware mute. The device's existing hardware attenuation stays in series. Example: hardware at 0.5 → software at 0.5 results in 0.25 output; hardware muted before switching → silence even when unmuted in software. Partial hardware-write failures (unmute OK / volume fail, or volume OK / mute fail) take the fallback path with the same problem.
- **Remediation:** On entering `.softwareVolume` (including fallback), write hardware unity volume and unmuted state using the device's mute mechanism before/after starting the tap; normalize hardware when a hardware write fails partway. Optionally remember prior hardware state for restoration on return to `.hardwareVolume`. Add controller tests covering mode transitions and partial-write fallbacks.

#### F2. HUD walks the Accessibility tree on every volume key / key repeat — `P1` · Effort M
- **Location:** `Sources/ToneTap/App/VolumeHUDController.swift:137-149, 218-249, 264-329`, `Sources/ToneTap/App/MediaKeyMonitor.swift:198-203`
- **Finding:** `show()` calls `positionPanel()` in both visible and newly-visible branches. `menuBarAnchorMidX(on:)` calls `AXIsProcessTrusted()`, scans running apps, creates an AX element for Control Center, and performs ~5 synchronous AX IPC calls per menu-bar child on the main thread — on every volume key event and every key repeat (each dispatched as its own `Task { @MainActor }`).
- **Remediation:** Cache the resolved sound/Control Center anchor X per screen, invalidated on `NSApplication.didChangeScreenParametersNotification` / display changes. Skip repositioning when the HUD is already visible and the cached anchor is valid. Coalesce repeated key events before calling `show()`.

### P1 — Medium

#### F3. Persisted state is unvalidated and silently discarded — `S2 + E4 + R9` · Effort M
- **Location:** `Sources/ToneTapCore/Audio/AudioTapEngine+Persistence.swift:29-64`; crash sinks `ToneTapAppDelegate.swift:237`, `ToneTapMainWindowView.swift:495,548`, `ToneTapSideWindowView.swift:196,424`
- **Finding:** `loadPersistedState()` decodes with `try?` into synthesized `Codable` and no range/finiteness checks. A huge finite `masterVolume` traps on `Int((volume * 100).rounded())` at launch; out-of-range app volume/preamp/bands/HPF/pan bypass intended clamps until later use. One malformed entry in `[String: AppAudioSettings]` or `[EQPreset]` invalidates the whole collection and silently resets to defaults; corrupt JSON is discarded without logging, backup, or schema migration.
- **Remediation:** Validate and clamp on decode: finite checks; `masterVolume 0...1`, `masterBalance -1...1`, app `volume 0...4` (≤2 when overdrive disabled), `preampDB`/bands `-12...12` with exactly 10 finite bands, `highPassHz 20...240`, `stereoPan -1...1`; drop invalid entries. Decode collections entry-by-entry. Log failures, keep/back up unreadable payloads, add schema version + custom `Decodable` defaults on `AppAudioSettings`/`EQPreset`. Guard `Int` formatting sites. Tests: corrupt JSON, legacy payload, out-of-range/NaN, mixed valid/invalid entries.

#### F4. Ad-hoc signed build omits hardened runtime — `S1` · Effort S
- **Location:** `build-app.sh:19`
- **Finding:** `codesign --force --sign - --timestamp=none "$APP_DIR"` produces `flags=0x2(adhoc)` with no hardened runtime/entitlements. ToneTap holds System Audio Recording and Accessibility permissions; without hardened runtime, `DYLD_INSERT_LIBRARIES` injection into ToneTap can inherit those grants (requires same-user local code execution).
- **Remediation:** `codesign --force --options runtime --sign - --timestamp=none "$APP_DIR"`. Do not add `disable-library-validation`. For distribution use Developer ID signing + notarization.

#### F5. Stale EQ/HPF coefficients after output sample-rate change — `E3 + R1` · Effort M
- **Location:** `Sources/ToneTapCore/Audio/TapReconciliation.swift:47-63`, `AudioTapEngine+Taps.swift:139`, `AudioTapEngine+Discovery.swift:47`, `AudioTapEngine+Listeners.swift:13-80,263-276`, `EQProcessor.swift:49`
- **Finding:** `EQProcessor` captures the sample rate once at creation. `TapTargetResolver.action` returns `.keep` when target UID and process IDs are unchanged, and no listener observes `kAudioDevicePropertyNominalSampleRate`. After a 44.1→96 kHz change, biquad/HPF coefficients remain tuned to the old rate.
- **Remediation:** Store the applied sample rate in `ActiveTapHandle`; include it in reconciliation so a mismatch triggers `.restart` (or rebuild coefficients). Observe `kAudioDevicePropertyNominalSampleRate` for the active target(s). Add reconciliation tests for unchanged UID/processes with new rate.

#### F6. Presets ignore high-pass state; Flat leaves HPF engaged — `R2 + E10` · Effort S/M
- **Location:** `Sources/ToneTapCore/Audio/AudioTapEngine+Settings.swift:105-121`, `Sources/ToneTapCore/Models/EQPreset.swift`, `ToneTapSideWindowView.swift:214-227`
- **Finding:** `applyPreset` sets ID, `eqEnabled`, preamp, bands — never `highPassHz`. Selecting Flat after enabling a 120 Hz HPF leaves audio filtered while UI shows Flat. Custom presets can't store HPF. `resetAppEQ` doesn't set `eqEnabled = true`, unlike `applyPreset` (consistency question, minor).
- **Remediation:** Add `highPassHz` to `EQPreset` with backward-compatible default `20`; save in `saveCustomPreset`, apply in `applyPreset` (or at minimum reset to 20 for Flat). Align `resetAppEQ` semantics with `applyPreset`. Tests for Flat/HPF/custom preset round-trip.

#### F7. Side drawer becomes blank and uncloseable when selected app exits — `R3 + E11` · Effort S
- **Location:** `Sources/ToneTap/App/ToneTapAppDelegate.swift:159-167, 350-385`, `Sources/ToneTap/UI/ToneTapSideWindowView.swift:20-31`
- **Finding:** `$runningApps` sink only updates the main panel frame. If the selected app disappears, `drawer` stays `.app(bundleID)`; the side view's `if let app` has no `else`, rendering an empty panel with no close button. Side-panel frame also isn't resynced when content height changes (e.g. preset error).
- **Remediation:** In the `$runningApps` sink, if `drawer` is `.app(id)` and the app is gone, set `.none` (or show an explicit fallback with close button) and call `syncSidePanelVisibilityAndFrame()`. Resync frame on other content-height changes.

#### F8. Input volume read/write asymmetry and mute clobbering — `R4 + E12` · Effort M
- **Location:** `Sources/ToneTapCore/Audio/AudioTapEngine+Volume.swift:185-245`, `AudioTapEngine+Persistence.swift:13-17`
- **Finding:** Writes fall back from main element to element `1`, but `syncInputStateFromHardware` reads only main with no fallback. Mute is implemented as volume 0; sync reads 0 into `inputVolume` without inferring mute, so unmuting restores silence. `setDefaultInputDevice` silently ignores failure. Input state is absent from `PersistedMasterState`.
- **Remediation:** Shared read/write helper with the same main→element-1 fallback; prefer a real hardware mute property when available; don't overwrite stored `inputVolume` with 0 while muted; log/surface device-switch failures; persist input state if intended.

#### F9. `pid.<pid>` fallback settings persist and leak across PID reuse — `R5` · Effort S/M
- **Location:** `Sources/ToneTapCore/Audio/AudioTapEngine+Discovery.swift:230-251,306-309`, `AudioTapEngine+Settings.swift:31-43`, `AudioTapEngine+Persistence.swift:29-32`
- **Finding:** Unattributed processes use `pid.<pid>` as their `bundleID`, which keys `appSettings` and is persisted. When a process exits, only its tap is stopped; entries are never pruned. A future unrelated process reusing the PID inherits old volume/EQ/routing; dictionary grows indefinitely.
- **Remediation:** Treat `pid.*` keys as ephemeral: prune when the process disappears, exclude from persisted settings, or use a stable bundle/executable identity. Test prune-on-exit.

#### F10. Process-object liveness accepts reused IDs; per-poll HAL queries — `E7 + P3` · Effort M
- **Location:** `Sources/ToneTapCore/Models/ProcessObjectResolver.swift:34-55`, `AudioTapEngine+Taps.swift:13-23`, `AudioTapEngine+Listeners.swift:321-329`, `AudioTapEngine+Discovery.swift:475-525,553-566`
- **Finding:** `isProcessObjectAlive` only checks `pid > 0`; a stale candidate ID reused by another process is accepted, and target/process sets can still match so the tap is kept. Separately, every 2 s poll re-queries HAL liveness per candidate even though `refreshRunningApps()` just enumerated live process objects.
- **Remediation:** Build a live `objectID → pid` map from `queryAudioProcessObjects()` and pass it into resolution/reconciliation; accept a candidate only if live and matching expected app PID(s); reuse the map to avoid redundant HAL calls. Test PID-reuse mismatch triggers restart/fallback.

#### F11. Manual Refresh/poll never retries failed global software tap — `E5` · Effort S/M
- **Location:** `ToneTapMainWindowView.swift:44-47`, `AudioTapEngine+Discovery.swift:13-32,107`, `AudioTapEngine+Volume.swift:281-297`
- **Finding:** If the initial global tap fails (permission not yet granted), `applyMasterOutputState` fails and shows the banner. Refresh only calls `refreshDevices()` + `refreshRunningApps()`; `updateSoftwareVolumeMode()` only recomputes the flag. The 2 s poll never calls `applyMasterOutputState`. The tap stays absent after granting permission until the user changes volume/balance/force/device or relaunches.
- **Remediation:** Have explicit refresh and device/app reconciliation invoke `applyMasterOutputState()` (or retry when software volume is required and `globalTapHandle == nil`); optionally retry with backoff during polling.

#### F12. Hardware listener planner ignores device UID changes on object-ID reuse — `E2` · Effort S
- **Location:** `Sources/ToneTapCore/Audio/HardwareOutputSync.swift:29-31, 55-122`, `AudioTapEngine+Listeners.swift:128-153`
- **Finding:** `HardwareOutputListenerKey` contains `deviceObjectID` but not `deviceUID`; planner `update` diffs key sets only. Device A removed and Device B appearing with the same object ID, mechanism, and mute element yields an empty delta. If CoreAudio clears the old registration on destruction, Device B gets no listener (the doc comment claims reuse produces fresh registration, but the code doesn't). Stale block cache entry also prevents reinstall.
- **Remediation:** Compare full target identity (including `deviceUID`) in the planner and tear down/re-register on change, or include UID in listener identity. Add planner test for same objectID + new UID.

#### F13. Disabling overdrive via engine API does not clamp volume to 2× — `R6` · Effort S
- **Location:** `Sources/ToneTapCore/Models/AppSettingsDelta.swift:28-33`, `AudioTapEngine+Settings.swift:31-48,85-91`, `ToneTapSideWindowView.swift:169-170`
- **Finding:** `overdriveEnabled` is classified as metadata-only; only the side-panel button closure clamps `volume` to 2.0. Calling `updateSettings` via engine API or loading `overdriveEnabled == false, volume == 3.0` leaves 300% gain active while slider max is 2.0.
- **Remediation:** Enforce the ceiling in `updateSettings` when overdrive is disabled and classify the resulting clamp as a gain change; validate on load too (see F3). Test through engine API.

#### F14. HUD AX force-casts, unsafe screen indexing, private glass selectors — `S3 + R11` · Effort S
- **Location:** `Sources/ToneTap/App/VolumeHUDController.swift:173-188, 251-260, 264-329`
- **Finding:** `AXExtrasMenuBar` value is force-cast `as! AXUIElement` and position/size values `as! AXValue`; another local process claiming `com.apple.controlcenter` could return an unexpected CFType and trap ToneTap. `NSScreen.screens[0]` is force-indexed. Private `NSGlassEffectView` KVC selectors (`set_variant:`, etc.) are `responds(to:)`-guarded so they degrade gracefully, but are fragile across OS updates.
- **Remediation:** Replace `as!` with guarded `as?`; optionally verify Control Center by bundle path; safe screen fallback without indexing; keep private styling optional with graceful fallback. Coordinate with F2 (same file).

### P2 — Medium/Low Performance

#### F15. EQ curve recomputed in `body`; Magic Boost missing from response — `P2 + E13` · Effort M
- **Location:** `EqCurveCanvas.swift:26-34`, `Sources/ToneTapCore/Audio/EQResponse.swift:14-96`, `ToneTapSideWindowView.swift:243-248`
- **Finding:** `responseCurveDB(steps: 72)` runs inside `body`; parent observes the whole engine, so any `@Published` change (including volume/pan drags) recomputes 73 points × sections, with `cos`/`sin` per point per section inside `magnitudeDB`. Also `EQResponse`/canvas have no `magicBoost` input, though `EQProcessor` applies an independent +2.5 dB stage even when EQ is bypassed — the graph understates output by 2.5 dB and shows flat 0 dB while bypassed audio is boosted.
- **Remediation:** Cache curve in `@State` or an `Equatable` child, recomputing only when `(bands, preamp, enabled, highPassHz, magicBoost)` change; hoist per-point trig out of the section loop. Add `magicBoost: Bool = false` to `EQResponse.responseDB`/`responseCurveDB`, include boost in enabled and bypass paths, pass from view. Tests for bypass+boost.

#### F16. Shared meter model invalidates every row on any change — `P4` · Effort M
- **Location:** `MeterLevelsModel.swift:42-55`, `SegmentedLevelMeter.swift:25-36`, `AudioTapEngine+Listeners.swift:332-364`
- **Finding:** One `@Published [String: Int]` observed via `@ObservedObject` by every `SegmentedLevelMeter`; at ~11 Hz any single app's quantized level change reassigns the dictionary and invalidates all rows. The "row-scoped" comment is not reflected in implementation.
- **Remediation:** Per-bundleID row observable (or per-row published values) updated only when that row's quantized value changes.

#### F17. Real-time audio callback hot path inefficiencies — `P5` · Effort M/L
- **Location:** `Sources/ToneTapCore/Audio/EQProcessor.swift:259-385`
- **Finding:** Every block `memset`s all output buffers, then `memcpy`s input over them (redundant double write). Then a scalar Swift loop runs over every sample calling `limitSample` (`tanh` on loud samples) and computing peak; Swift arrays/dictionaries (`setupsL`, `delayL`, etc.) are indexed in the callback with `&delayL[band]` inout pointers.
- **Remediation:** Remove the initial `memset` on fully-written paths; compute peak with `vDSP_maxmgv` and skip the limiter loop when below threshold; apply limiting only to the over-threshold tail (vForce/vectorized); build flat `UnsafeMutablePointer` setup/delay tables in `configure()`.

#### F18. Device refresh early-returns on error/empty list, leaving stale devices/taps — `E14` · Effort S
- **Location:** `Sources/ToneTapCore/Audio/AudioTapEngine+Discovery.swift:13-32`
- **Finding:** `refreshDevices()` returns immediately if `AudioObjectGetPropertyDataSize` fails or `dataSize == 0`, without updating device lists, defaults, or reconciling taps. Removed last output device or transient CoreAudio failure leaves stale devices published and taps targeting them.
- **Remediation:** Treat `dataSize == 0` as an empty device list and run state update/reconciliation; on query error log/surface and explicitly clear/reconcile stale state.

#### F19. Hardware listener installation failure is never retried — `E8` · Effort S
- **Location:** `AudioTapEngine+Listeners.swift:143-178`
- **Finding:** Planner records desired keys in `activeKeys` before `addHardwareOutputListener` runs. If `AudioObjectAddPropertyListenerBlock` fails, no block is stored; later updates see an empty delta because keys are already active, so the listener never installs while the target is unchanged.
- **Remediation:** Commit planner state only on successful registration (return success from install), or track desired vs installed separately and retry on next update. Coordinate with F12.

#### F20. Status item rebuilds image/attributed string on every volume tick — `P6` · Effort S
- **Location:** `ToneTapAppDelegate.swift:122-128, 231-242`
- **Finding:** Every `masterVolume`/`masterMuted` emission — including each slider drag tick/key repeat — rebuilds `NSImage.SymbolConfiguration`, a new SF Symbol image, an `NSAttributedString`, and reassigns even when displayed percent/symbol are unchanged. Also redundant `.receive(on: .main)` hop.
- **Remediation:** Cache the two symbol images; drop redundant receive; deduplicate on `(muted, Int((volume * 100).rounded()))` before updating.

#### F21. HUD panel constructed eagerly at launch — `P7` · Effort S
- **Location:** `ToneTapAppDelegate.swift:200-202`, `VolumeHUDController.swift:29-85`
- **Finding:** `bindMediaKeys()` unconditionally creates `VolumeHUDController`, which builds the `NSPanel`, glass view, hosting view, and observable model at launch even on hardware-volume devices where it is never shown.
- **Remediation:** Lazily instantiate on first `show()` or when `softwareVolumeActive` becomes true; guard `onAction` for nil HUD.

#### F22. Persistence re-encodes all state on each debounce; double write on preset save — `P8` · Effort M
- **Location:** `AudioTapEngine+Persistence.swift:29-43`, `DebouncedPersister.swift:16-28`, `AudioTapEngine+Settings.swift:139-141`, `AudioTapEngine.swift:222`
- **Finding:** Each debounced save JSON-encodes app settings, custom presets, force-software map, and master state even if only one changed. `saveCustomPreset` calls `persistState()` right after `updateSettings` scheduled another persist (duplicate full encode ~250 ms later). `DebouncedPersister.schedule()` cancels/allocates a fresh `Task` per slider tick. `shutdownAllTaps()` → `flushPendingPersistence()` encodes everything even with nothing pending.
- **Remediation:** Dirty-key tracking so only changed payloads are encoded; cancel/skip scheduled persist when persisting immediately; flush only when a save is pending; reuse one timer/task. Coordinate with F3.

#### F23. Poll rebuilds string signatures and does per-process AppKit lookups — `P9` · Effort S
- **Location:** `AudioTapEngine+Discovery.swift:174-181, 183-191, 291-300`, `AudioTapEngine+Listeners.swift:303-329`
- **Finding:** Every 2 s poll builds `"app:\(bundleID):\(pid)"` / `"proc:..."` strings to compare owner cache signature; calls `NSRunningApplication(processIdentifier:)` for every audio process before checking the in-memory `byBundle[proc.bundleID]`; sort comparator calls `settings(for:)` (copying a struct with arrays/strings) per comparison.
- **Remediation:** Use an Equatable/Hashable struct signature instead of strings; check `proc.bundleID` against `byBundle` first; pre-read pinned/tapped flags before sorting.

#### F24. Default-output change re-probes every audio device — `P10` · Effort S
- **Location:** `AudioTapEngine+Discovery.swift:39-77`, `AudioTapEngine+Listeners.swift:251-256`
- **Finding:** `handleDefaultOutputChanged` calls `refreshDevices()`, which re-queries UID/name/transport/sample rate/channel counts and hardware volume/mute capabilities for every device even though only the default flag changed.
- **Remediation:** Update default flags from the cached device list on default-device changes, or cache capability probes until `kAudioHardwarePropertyDevices` changes.

### P3 — Low

#### F25. Stale / cross-cleared `lastError` — `R8 + E6` · Effort S
- **Location:** `AudioTapEngine+Taps.swift:82-88,218`, `AudioTapEngine+Volume.swift:397-399`
- **Finding:** One global error string. `applyMasterOutputState` only copies non-nil controller errors, so controller recovery never clears the engine error; a failed app tap's message persists after that tap stops/exits; any successful app-tap start sets `lastError = nil`, potentially erasing an unrelated global/device error.
- **Remediation:** Track errors per source (master/device vs per-app), mirror controller `lastError` including `nil` when the master path is active, clear app error when its tap stops.

#### F26. Holding the mute key repeatedly toggles mute — `R7` · Effort S
- **Location:** `Sources/ToneTap/App/MediaKeyMonitor.swift:198-204`
- **Finding:** Every parsed phase except `.up` invokes `onAction`, including `.repeatKey`. Volume repeats are desired; `toggleMute` flips on each repeat while held.
- **Remediation:** Skip `onAction` for `.repeatKey` when `parsed.action == .toggleMute`, while still consuming the event.

#### F27. Custom preset IDs can collide — `E9` · Effort S
- **Location:** `AudioTapEngine+Settings.swift:123-151`
- **Finding:** ID is `"custom-\(slug)-\(Int(Date().timeIntervalSince1970))"`; two punctuation-differing names with the same slug saved in the same second (or names reducing to empty slug) produce duplicate IDs, breaking `ForEach` identity, lookup, and `deleteCustomPreset(id:)`.
- **Remediation:** Use `UUID().uuidString` or check uniqueness against existing IDs. Test same-second duplicate-slug saves.

#### F28. Test script can mix CLT and Xcode toolchains — `R12` · Effort S
- **Location:** `Scripts/test.sh:8-16`
- **Finding:** Adds Command Line Tools framework/rpath flags whenever CLT `Testing.framework` exists, even when Xcode is the selected toolchain, risking mixed Swift Testing libraries.
- **Remediation:** Only add CLT paths when `xcode-select -p` points to Command Line Tools; otherwise use the active toolchain's `Testing.framework`.

#### F29. Test coverage gaps and README overstatement — `R10` + edge-review test gaps · Effort M/L
- **Location:** `README.md:47-53`, `Tests/ToneTapCoreTests/`
- **Finding:** README claims "settings persistence/codability" coverage, but tests only round-trip `AppAudioSettings` JSON and `DebouncedPersister`. No tests for persistence load/migration/validation, preset HPF/ID behavior, overdrive clamp, input hardware sync, sample-rate tap updates, hardware normalization/fallback, listener UID reuse/retry, error recovery, Magic Boost response, or UI lifecycle edge cases.
- **Remediation:** Add the tests listed per item above, plus persistence corruption/legacy payload tests; correct README wording to match actual coverage.

---

## 4. Remediation Plan

### Sequencing principles
1. **Audio correctness first** — anything causing wrong output or silence (F1, F5, F6, F8, F13) before optimizations.
2. **Shared code areas grouped** to avoid churn/merge conflicts:
   - HUD: **F2 + F14** (and F21 lazy creation) — one pass over `VolumeHUDController`.
   - Reconciliation/taps: **F5 + F10 + F11** — same engine files.
   - Hardware observation: **F12 + F19** — planner + listener installation.
   - Persistence: **F3 + F9 + F22** — load/save paths.
   - EQ response/UI: **F15** (caching + Magic Boost), presets **F6 + F27**.
3. **Tests with each fix**; F28 first if the test script is broken on the working machine; F29 tracks remaining coverage.

### Phase 1 — Critical fixes (target: 2–3 days)
| Order | Item | Effort | Depends on |
|---|---|---|---|
| 1 | **F1** Hardware normalization in software mode | M | — |
| 2 | **F2** HUD anchor caching / key coalescing | M | — |
| 3 | **F4** Hardened runtime signing flag | S | — |
| 4 | **F13** Engine-level overdrive clamp | S | — (re-validate with F3) |
| 5 | **F6** Preset/HPF + Flat consistency | S/M | — |
| 6 | **F7** Side drawer when app exits | S | — |
| 7 | **F11** Retry global software tap after permission grant | S/M | — |

Exit criteria: audible output correct across hardware↔software mode transitions with balance/force/fallback; HUD responsive under key repeat; Flat clears HPF; quitting selected app closes drawer; Refresh recovers after granting permission; `codesign -dv` shows hardened runtime.

### Phase 2 — Robustness, state & safety (target: 4–6 days)
| Order | Item | Effort | Depends on |
|---|---|---|---|
| 8 | **F3** Persistence validation, entry-wise decode, versioning/backup | M | — |
| 9 | **F5** Sample-rate change triggers tap restart; observe nominal rate | M | — |
| 10 | **F10** Live process map for liveness + remove per-poll HAL queries | M | — |
| 11 | **F8** Input volume/mute unified read/write | M | — |
| 12 | **F9** Ephemeral `pid.*` settings cleanup | S/M | F3 for persisted filter |
| 13 | **F12 + F19** Listener planner UID identity + install retry | S | — |
| 14 | **F14** HUD safe casts / screen fallback / private selector containment | S | Coordinate with F2 (Phase 1) |
| 15 | **F18** Device refresh empty/failure reconciliation | S | — |

Exit criteria: fuzzed/corrupt preferences load safely or recover with log/backup; sample-rate switch keeps EQ/HPF centered; no stale `pid.*` entries; PID-reuse test passes; hardware listeners survive device swap and failed registration; device disappearance clears stale state.

### Phase 3 — Performance & UI polish (target: 3–5 days)
| Order | Item | Effort |
|---|---|---|
| 16 | **F15** EQ curve caching + vectorization + Magic Boost parity | M |
| 17 | **F16** Per-row meter observables | M |
| 18 | **F17** RT callback fast path (vDSP peak/limiter, remove memset, flat tables) | M/L |
| 19 | **F20** Status item update dedupe/caching | S |
| 20 | **F21** Lazy HUD controller | S |
| 21 | **F22** Persistence dirty-key/coalescing fixes | M |
| 22 | **F23** Poll signature structs + lookup order | S |
| 23 | **F24** Avoid full device re-probe on default change | S |

Exit criteria: no AX IPC during repeat-volume HUD updates; EQ graph updates only on DSP changes and reflects Magic Boost; meter updates invalidate only changed rows; RT callback has no per-sample Swift limiter loop in the common case; volume dragging does not rebuild status images or spawn persistence Tasks per tick.

### Phase 4 — Low-priority cleanup, tooling, tests (target: 2–3 days)
| Order | Item | Effort |
|---|---|---|
| 24 | **F25** Per-source error state / clear on recovery | S |
| 25 | **F26** Ignore mute key repeats | S |
| 26 | **F27** UUID custom preset IDs | S |
| 27 | **F28** Toolchain-aware `Scripts/test.sh` | S |
| 28 | **F29** Fill test gaps + README correction | M/L |

---

## 5. Verification Strategy

- **Automated:** `swift test` / `Scripts/test.sh` after each phase. Add unit tests alongside each fix (refactor pure policies where needed so hardware/device state is injectable, as `MasterOutputController` and `HardwareOutputObservationPlanner` already are).
- **Build:** `./build-app.sh`, verify `codesign -dv --verbose=4 build/ToneTap.app` shows `runtime` flag.
- **Manual smoke matrix:**
  1. Hardware-volume device: set hardware 50% → enable balance ≥ 0.01 or Force software → confirm output is not double-attenuated; mute in hardware mode then switch/unmute in software → audio returns.
  2. Toggle overdrive off at 300% (via UI and via engine API/fixture) → volume clamps to 200%.
  3. Enable HPF 120 Hz → select Flat preset → HPF off in UI and audio; save/apply custom preset preserving HPF.
  4. Change sample rate in Audio MIDI Setup while audio plays through a tap → EQ frequencies stay accurate (tap restarts/reconfigures).
  5. Revoke/regrant System Audio Recording permission → click Refresh → software tap starts without relaunch.
  6. Open per-app drawer → quit target app → drawer closes/cleanly recoverable.
  7. Input-only-element-1 device: set/mute/unmute input volume, switch default input and back → values persist/sync correctly.
  8. Rapidly hold volume/mute keys → HUD smooth, mute doesn't chatter; status item updates only on visible change.
  9. Launch with corrupted/out-of-range preferences → no crash, safe clamped defaults, diagnostics logged/backup retained.
  10. Swap/remove/add output devices and re-register listeners → hardware volume keys/buttons still sync.

---

## 6. Judgment & Calibration Notes

- **No rejected/false-positive findings.** Every P0/P1 item was verified directly in the cited code; P2/P3 spot-checked.
- **Calibrated down:**
  - **F12 (`E2`)**: definite planner/doc mismatch; real-world impact depends on CoreAudio dropping old object's listeners on destruction with object-ID reuse.
  - **F14 (`R11`)**: private glass-view KVC selectors are `responds(to:)`-guarded, so graceful degradation exists; this is fragility/maintainability rather than active breakage. The force-casts and `screens[0]` are concrete potential traps.
  - **F4 (`S1`)**: requires same-user local code execution; still a one-line defense-in-depth win for an app holding TCC audio/accessibility grants.
  - **F10 (`E7`)**: PID-reuse race is medium confidence; the perf half (`P3`) is unambiguous.
- **Consistency, not defect:** `R2`'s note that `resetAppEQ` doesn't force `eqEnabled = true` is folded into F6 as optional alignment; the concrete bug is HPF surviving preset application.
- **Confirmed healthy:** real-time lock discipline and setup swapping; tap/aggregate/IOProc failure cleanup; audio buffer/pointer bounds; tap-exclusion policy; polling/metering gating; `Info.plist` permissions/description; build/test script quoting. No network/update surface or credential logging. No unbounded growth beyond the `pid.*` settings issue (F9).

---

## 7. Deduplication Map (37 raw → 29 unique)

| Final item | Raw source IDs |
|---|---|
| F1 | E1 |
| F2 | P1 |
| F3 | S2, E4, R9 |
| F4 | S1 |
| F5 | E3, R1 |
| F6 | R2, E10 |
| F7 | R3, E11 |
| F8 | R4, E12 |
| F9 | R5 |
| F10 | E7, P3 |
| F11 | E5 |
| F12 | E2 |
| F13 | R6 |
| F14 | S3, R11 |
| F15 | P2, E13 |
| F16 | P4 |
| F17 | P5 |
| F18 | E14 |
| F19 | E8 |
| F20 | P6 |
| F21 | P7 |
| F22 | P8 |
| F23 | P9 |
| F24 | P10 |
| F25 | R8, E6 |
| F26 | R7 |
| F27 | E9 |
| F28 | R12 |
| F29 | R10 + edge-review test-gap list |

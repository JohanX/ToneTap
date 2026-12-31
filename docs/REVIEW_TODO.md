# ToneTap Review — Deduplicated Fix TODO

Sources: 4 parallel read-only reviews (performance `P#`, security `S#`, edge cases `E#`, open exploration `R#`).
All High/Medium items were spot-checked against the code before inclusion. Duplicates were merged (see mapping at the end).

Priority key: **P0** = fix first (correctness / user-visible), **P1** = important correctness, safety, or medium perf, **P2** = medium/low performance, **P3** = low-priority bugs, hardening, tooling, tests.

---

## P0 — High

- [ ] **1. Neutralize hardware volume/mute when entering software-volume mode** — `E1` (verified)
  - Where: `Sources/ToneTapCore/Audio/MasterOutputPolicy.swift:181-212`, `Sources/ToneTapCore/Audio/AudioTapEngine+Volume.swift:345-385`
  - Problem: Switching to `.softwareVolume` (balance ≥ 0.01, Force software, or hardware-write fallback) starts the global tap but leaves hardware attenuation/mute in place → double attenuation or silence. Partial hardware-write failures do the same.
  - Fix: Before/after starting the tap in `.softwareVolume` (including fallback), write hardware volume 1.0 and unmute (using the device's mute mechanism). Normalize hardware if a hardware write fails partway. Optionally restore the prior hardware state when returning to `.hardwareVolume`.
  - Tests: MasterOutputController transitions and partial-write failure fallback.

- [ ] **2. Stop walking the Accessibility tree on every volume key / HUD show** — `P1` (verified)
  - Where: `Sources/ToneTap/App/VolumeHUDController.swift:137-149, 218-249, 264-329`, `Sources/ToneTap/App/MediaKeyMonitor.swift:198-203`
  - Problem: `show()` calls `positionPanel()` on every call (visible or not); `menuBarAnchorMidX` does ~5 synchronous AX IPC round trips per menu-bar child on the main thread per key event, including key repeats.
  - Fix: Cache the resolved sound/Control Center anchor X per screen, invalidate on `NSApplication.didChangeScreenParametersNotification`/display change. Skip repositioning if already visible with a valid cached anchor. Coalesce repeated key events before calling `show()`.

---

## P1 — Medium (correctness, security, medium perf)

- [ ] **3. Harden persisted-state loading** — `S2 + E4 + R9` (merged; verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Persistence.swift:29-64`; crash sinks at `ToneTapAppDelegate.swift:237`, `ToneTapMainWindowView.swift:495,548`, `ToneTapSideWindowView.swift:196,424`
  - Problem: Decoded values are not validated/clamped. Out-of-range/huge finite values trap on `Int(...)` during launch/UI render; one malformed entry in `[String: AppAudioSettings]` or `[EQPreset]` fails the whole collection and silently resets everything; no schema version/migration; corrupt payloads are discarded without logging/backup.
  - Fix: Validate finite values and clamp documented ranges (`masterVolume 0...1`, `masterBalance -1...1`, app `volume 0...4` (≤2 if overdrive off), `preampDB`/bands `-12...12` with exactly 10 bands, `highPassHz 20...240`, `stereoPan -1...1`); drop invalid entries. Decode collections entry-by-entry. Log decode failures, keep/back up unreadable payloads, add a schema version with custom `Decodable` defaults for new fields.
  - Tests: corrupt JSON, legacy JSON missing newer fields, out-of-range/NaN values, invalid single entry among valid ones.

- [ ] **4. Enable hardened runtime in the app signing step** — `S1` (verified)
  - Where: `build-app.sh:19`
  - Fix: `codesign --force --options runtime --sign - --timestamp=none "$APP_DIR"`. Do not add `disable-library-validation`. For distribution, use Developer ID + notarization.

- [ ] **5. Restart/reconfigure taps when the output sample rate changes** — `E3 + R1` (merged; verified)
  - Where: `Sources/ToneTapCore/Audio/TapReconciliation.swift:47-63`, `AudioTapEngine+Taps.swift:139`, `AudioTapEngine+Discovery.swift:47`, `AudioTapEngine+Listeners.swift:13-80,263-276`, `EQProcessor.swift:49`
  - Problem: `EQProcessor` captures sample rate at creation; reconciliation keeps the tap when target UID + process IDs match; no listener observes `kAudioDevicePropertyNominalSampleRate`. Biquad/HPF coefficients go stale after a rate change.
  - Fix: Store the applied sample rate in `ActiveTapHandle`; include it in reconciliation so a mismatch returns `.restart` (or rebuild processor coefficients). Observe `kAudioDevicePropertyNominalSampleRate` for the active target device(s).
  - Tests: `TapTargetResolver`/reconciliation with same UID/process set and changed sample rate.

- [ ] **6. Carry high-pass state through presets; make Flat/reset consistent** — `R2 + E10` (merged; verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Settings.swift:105-121`, `Sources/ToneTapCore/Models/EQPreset.swift`, `Sources/ToneTap/UI/ToneTapSideWindowView.swift:214-227`
  - Problem: `applyPreset` never touches `highPassHz`; selecting Flat leaves a 120 Hz high-pass engaged while UI shows Flat; custom presets cannot save HPF; `resetAppEQ` doesn't set `eqEnabled = true` unlike `applyPreset`.
  - Fix: Add `highPassHz` to `EQPreset` with backward-compatible default 20, save it in `saveCustomPreset`, apply it in `applyPreset`. Align `resetAppEQ` EQ-enable semantics with `applyPreset`. Tests for Flat/HPF/custom preset round-trip.

- [ ] **7. Handle selected app quitting while side drawer is open** — `R3 + E11` (merged; verified)
  - Where: `Sources/ToneTap/App/ToneTapAppDelegate.swift:159-167, 350-385`, `Sources/ToneTap/UI/ToneTapSideWindowView.swift:20-31`
  - Problem: `$runningApps` sink only updates the main panel; drawer stays `.app(bundleID)` and the view renders an empty panel with no close button. Side frame is also not resynced when content height changes (e.g. preset error).
  - Fix: In the `$runningApps` sink, if `state.drawer` is `.app(id)` and the app is gone, reset to `.none` (or show an explicit fallback with close button) and call `syncSidePanelVisibilityAndFrame()`. Resync side frame when content height can change.

- [ ] **8. Unify input volume read/write and fix input mute handling** — `R4 + E12` (merged; verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Volume.swift:185-245`, `AudioTapEngine+Persistence.swift:13-17`
  - Problem: Writes fall back to element 1, reads only main element; mute is implemented as volume 0 but sync doesn't infer/handle mute, so syncing after mute writes 0 into `inputVolume` and unmuting restores silence; device-switch failures are silently ignored; input state is not persisted.
  - Fix: Shared read/write helper with the same main→element-1 fallback; prefer real hardware mute property where available; don't overwrite saved `inputVolume` with 0 while muted; log/surface `setDefaultInputDevice` failures; persist input state if it should survive relaunch.

- [ ] **9. Prevent `pid.<pid>` settings from leaking across PID reuse** — `R5` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Discovery.swift:230-251,306-309`, `AudioTapEngine+Settings.swift:31-43`, `AudioTapEngine+Persistence.swift:29-32`
  - Problem: Unattributed processes use `pid.<pid>` as a persisted settings key; entries are never pruned, so a future process reusing that PID inherits old volume/EQ/routing and the dictionary grows.
  - Fix: Treat `pid.*` keys as ephemeral — prune when the process disappears and filter them from persisted app settings (or use a stable bundle/executable identity). Test prune-on-exit.

- [ ] **10. Validate process-object liveness against a fresh process set; stop per-poll HAL queries** — `E7 + P3` (merged; verified)
  - Where: `Sources/ToneTapCore/Models/ProcessObjectResolver.swift:34-55`, `AudioTapEngine+Taps.swift:13-23`, `AudioTapEngine+Listeners.swift:321-329`, `AudioTapEngine+Discovery.swift:475-525,553-566`
  - Problem: `isProcessObjectAlive` only checks `pid > 0` (accepts an object ID reused by another process); every 2 s poll calls it per candidate even though `refreshRunningApps` just enumerated live objects.
  - Fix: Build a live `objectID → pid` map from `queryAudioProcessObjects` and pass it into resolution/reconciliation; accept a candidate only if it is live and belongs to the expected app PID(s); reuse the map instead of extra HAL calls. Test PID-reuse mismatch triggers restart/fallback.

- [ ] **11. Retry a required global software tap after permission grant / manual refresh** — `E5` (verified)
  - Where: `Sources/ToneTap/UI/ToneTapMainWindowView.swift:44-47`, `AudioTapEngine+Discovery.swift:13-32,107`, `AudioTapEngine+Volume.swift:281-297`
  - Problem: After a failed global-tap start (missing permission), Refresh and the 2 s poll only refresh lists; they never call `applyMasterOutputState()`, so the tap stays absent until another user action or relaunch.
  - Fix: Make explicit refresh and device/app reconciliation invoke `applyMasterOutputState()` (or retry when required and `globalTapHandle == nil`); optionally retry with backoff during polling.

- [ ] **12. Make hardware-output listener planning aware of device UID reuse** — `E2` (verified; impact depends on HAL clearing listeners on device destruction)
  - Where: `Sources/ToneTapCore/Audio/HardwareOutputSync.swift:29-31, 55-122`, `AudioTapEngine+Listeners.swift:128-153`
  - Problem: Planner compares listener-key sets that omit `deviceUID`; a new device reusing an old object ID with the same mechanism produces an empty delta and no fresh registration (the comment claims reuse is handled, but it isn't).
  - Fix: Treat a change in full target identity (including `deviceUID`) as teardown + re-register, or include UID in installed-listener identity. Add planner test for same objectID + new UID.

- [ ] **13. Enforce the 2× ceiling whenever overdrive is disabled in the engine** — `R6` (verified)
  - Where: `Sources/ToneTapCore/Models/AppSettingsDelta.swift:28-33`, `AudioTapEngine+Settings.swift:31-48,85-91`, `ToneTapSideWindowView.swift:169-170`
  - Problem: `overdriveEnabled` is metadata-only; only the UI toggle clamps volume. Engine API calls or loaded state with `overdriveEnabled == false, volume == 3` keep 300% gain while the UI slider caps at 2.
  - Fix: In `updateSettings` (and on load), when `overdriveEnabled == false` clamp `volume` to 2.0 and classify it as a gain change so audio updates. Test through the engine API.

- [ ] **14. Harden HUD AX/glass code** — `S3 + R11` (merged; verified)
  - Where: `Sources/ToneTap/App/VolumeHUDController.swift:173-188, 251-260, 264-329`
  - Problem: Force-casts `as! AXUIElement` / `as! AXValue` can trap on unexpected IPC values from another process claiming Control Center's bundle ID; `NSScreen.screens[0]` force-index; private `NSGlassEffectView` KVC selectors (currently `responds(to:)`-guarded, so graceful, but fragile across OS releases).
  - Fix: Use guarded `as?` casts; optionally verify Control Center by bundle path; avoid force-indexing screens; keep private styling optional and degrade gracefully.

---

## P2 — Medium/Low performance

- [ ] **15. Cache/optimize the EQ response curve and include Magic Boost** — `P2 + E13` (merged; verified)
  - Where: `Sources/ToneTap/UI/Controls/EqCurveCanvas.swift:26-34`, `Sources/ToneTapCore/Audio/EQResponse.swift:14-96`, `Sources/ToneTap/UI/ToneTapSideWindowView.swift:243-248`
  - Problem: Curve is recomputed in `body` (parent observes whole engine, so any published change recomputes 73 points × sections with redundant `cos`/`sin` per section), and `EQResponse`/canvas omit Magic Boost's +2.5 dB stage, so the curve is wrong (especially flat 0 dB when bypassed + Magic Boost).
  - Fix: Cache curve in `@State`/recompute only on `(bands, preamp, enabled, highPassHz, magicBoost)` change; hoist per-point trig out of the section loop; add `magicBoost: Bool = false` to `EQResponse` APIs, apply boost in both enabled and bypass paths, pass from view. Tests for bypass+boost.

- [ ] **16. Scope meter updates per row** — `P4` (verified)
  - Where: `Sources/ToneTapCore/Audio/MeterLevelsModel.swift:42-55`, `Sources/ToneTap/UI/Controls/SegmentedLevelMeter.swift:25-36`, `AudioTapEngine+Listeners.swift:332-364`
  - Problem: One `@Published` dictionary observed by every row invalidates all meter rows at 11 Hz whenever any app's level changes.
  - Fix: Per-bundleID row observable (or per-row published value) updated only when that row's quantized value changes.

- [ ] **17. Optimize the real-time audio callback hot path** — `P5` (verified)
  - Where: `Sources/ToneTapCore/Audio/EQProcessor.swift:259-385`
  - Problem: Every block `memset`s output then `memcpy`s input over it; scalar Swift sample loop calls `limitSample`/`tanh` per sample and indexes Swift arrays per callback.
  - Fix: Remove redundant `memset` in fully-written paths; compute peak with `vDSP_maxmgv` and skip the limiter loop when below threshold; vectorize limiting only for over-threshold tail; prepare flat `UnsafeMutablePointer` setup/delay tables during `configure()`.

- [ ] **18. Do not leave stale device state on empty/failed device queries** — `E14` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Discovery.swift:13-32`
  - Problem: `refreshDevices()` early-returns on query error or `dataSize == 0` (e.g. last output removed, transient failure), leaving stale `outputDevices`/`defaultOutputDevice` and taps running.
  - Fix: Treat `dataSize == 0` as an empty list and proceed through state update/reconciliation; on query error, log/surface and explicitly reconcile/clear stale state.

- [ ] **19. Retry failed hardware output listener installation** — `E8` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Listeners.swift:143-178`
  - Problem: Planner records the key as active before registration succeeds; on failure no block is stored, future updates have empty delta, so listeners never install until target changes.
  - Fix: Commit planner state only on success, or track desired vs installed keys and retry on subsequent updates; surface the error.

- [ ] **20. Reduce status-item update churn** — `P6` (verified)
  - Where: `Sources/ToneTap/App/ToneTapAppDelegate.swift:122-128, 231-242`
  - Problem: Rebuilds SF Symbol image/config and attributed title on every volume/mute emission, even when the displayed percentage/symbol is unchanged; redundant main-queue hop.
  - Fix: Cache the two symbol images; drop redundant `receive(on:)`; deduplicate on `(muted, rounded percent)` before updating. Follow-up `df192c1`: use emitted Combine volume/muted values directly (reading `@Published` inside the synchronous sink saw the previous value and left the display one step behind).

- [ ] **21. Create HUD panel lazily** — `P7` (verified)
  - Where: `Sources/ToneTap/App/ToneTapAppDelegate.swift:200-202`, `VolumeHUDController.swift:29-85`
  - Problem: HUD panel/glass view/SwiftUI hosting view are built at launch even when software volume mode (and therefore HUD) is never used.
  - Fix: Instantiate `VolumeHUDController` lazily on first `show()` or when `softwareVolumeActive` becomes true.

- [ ] **22. Reduce persistence encode/write churn** — `P8` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Persistence.swift:29-43`, `DebouncedPersister.swift:16-28`, `AudioTapEngine+Settings.swift:139-141`, `AudioTapEngine.swift:222`
  - Problem: Every debounced save re-encodes all four payloads; `saveCustomPreset` triggers an immediate full write plus a scheduled duplicate; a new `Task` is allocated per slider tick; shutdown flush encodes even when nothing is pending.
  - Fix: Dirty-key tracking to encode only changed payloads; cancel/skip the scheduled write when persisting immediately; flush only when a save is pending; reuse a single debounce task/timer.

- [ ] **23. Trim per-poll allocations and AppKit lookups** — `P9` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Discovery.swift:174-181, 183-191, 291-300`, `AudioTapEngine+Listeners.swift:303-329`
  - Problem: Owner cache signature built from interpolated strings every 2 s; `NSRunningApplication(processIdentifier:)` created for every audio process before checking in-memory `byBundle[proc.bundleID]`; sort comparator calls `settings(for:)` copying structs per comparison.
  - Fix: Use an Equatable/Hashable struct signature; check `proc.bundleID` against `byBundle` first; precompute pinned/tapped flags before sorting.

- [ ] **24. Avoid re-probing all devices on default-output change** — `P10` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Discovery.swift:39-77`, `AudioTapEngine+Listeners.swift:251-256`
  - Problem: `handleDefaultOutputChanged` calls `refreshDevices()`, which re-queries UID/name/transport/sample rate/channels and hardware volume/mute capabilities for every device even when only the default flag changed.
  - Fix: Update default flags from cached devices on default-device changes, or cache capability probes until `kAudioHardwarePropertyDevices` changes.

---

## P3 — Low priority (bugs, hardening, tooling, tests)

- [ ] **25. Fix stale / cross-cleared `lastError`** — `R8 + E6` (merged; verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Taps.swift:82-88,218`, `AudioTapEngine+Volume.swift:397-399`
  - Problem: A single global error string: controller recovery (`lastError == nil`) never clears the engine error; an app-tap error survives stopping/exiting; a successful app-tap start clears an unrelated global error.
  - Fix: Track errors per source (master/device vs per-app) or mirror controller `lastError` including `nil` when the master path is active and clear the app error when its tap stops.

- [ ] **26. Ignore mute-key repeat events** — `R7` (verified by code; medium confidence on exact HID repeat behavior)
  - Where: `Sources/ToneTap/App/MediaKeyMonitor.swift:198-204`
  - Problem: Every phase except `.up` (including `.repeatKey`) invokes the action; holding mute toggles mute repeatedly.
  - Fix: Skip `onAction` for `.repeatKey` when `parsed.action == .toggleMute` while still consuming the event.

- [ ] **27. Ensure unique custom preset IDs** — `E9` (verified)
  - Where: `Sources/ToneTapCore/Audio/AudioTapEngine+Settings.swift:123-151`
  - Problem: ID is `custom-<slug>-<epoch-seconds>`; same-name-slug presets saved in the same second collide, breaking `ForEach` identity, lookup, and delete.
  - Fix: Use `UUID().uuidString` (or check uniqueness against existing IDs). Test same-second/duplicate-slug saves.

- [ ] **28. Fix CLT/Xcode toolchain mixing in test script** — `R12` (verified)
  - Where: `Scripts/test.sh:8-16`
  - Problem: Adds Command Line Tools framework paths whenever they exist, even when Xcode is the selected toolchain, risking mixed Testing.framework/runtime libs.
  - Fix: Only add CLT paths when `xcode-select -p` points at Command Line Tools; otherwise use the active toolchain's `Testing.framework`.

- [ ] **29. Close test coverage gaps and correct README claims** — `R10` + edge reviewer test gaps
  - Where: `README.md:47-53`, `Tests/ToneTapCoreTests/`
  - Problem: README claims settings persistence coverage, but tests only round-trip `AppAudioSettings` JSON and `DebouncedPersister`. High-risk transitions are untested.
  - Fix: Add tests for: persistence validation/migration/corrupt JSON; hardware normalization and partial-write fallback; listener UID reuse + install failure retry; sample-rate tap restart; preset HPF + ID collision; overdrive clamp via engine API; input read/write fallback + mute; error clearing; Magic Boost response; PID reuse liveness. Update README wording to match actual coverage.

---

## Deduplication map (raw report IDs → todo item)

| Todo | Merged source IDs |
|---|---|
| 1 | E1 |
| 2 | P1 |
| 3 | S2, E4, R9 |
| 4 | S1 |
| 5 | E3, R1 |
| 6 | R2, E10 |
| 7 | R3, E11 |
| 8 | R4, E12 |
| 9 | R5 |
| 10 | E7, P3 |
| 11 | E5 |
| 12 | E2 |
| 13 | R6 |
| 14 | S3, R11 |
| 15 | P2, E13 |
| 16 | P4 |
| 17 | P5 |
| 18 | E14 |
| 19 | E8 |
| 20 | P6 |
| 21 | P7 |
| 22 | P8 |
| 23 | P9 |
| 24 | P10 |
| 25 | R8, E6 |
| 26 | R7 |
| 27 | E9 |
| 28 | R12 |
| 29 | R10 + test-gap list |

## Judgment notes

- **No finding was rejected as a false positive.** Each merged item above was checked against the cited code.
- **Calibrated lower:** `E2` (real code/documentation mismatch, but observable impact depends on whether CoreAudio drops listeners when an object is destroyed and the ID reused); `R11` private glass selectors (currently guarded by `responds(to:)`, so a maintainability/fragility concern rather than an active crash); `S1` (local-only precondition, but a one-line hardening win); `E7` (PID-reuse race, medium confidence).
- **Not a bug:** `R2`'s note that `resetAppEQ` does not set `eqEnabled = true` is a consistency question rather than a clear defect; it is folded into item 6 as an optional alignment, while the real defect is HPF surviving preset/Flat application.
- **Healthy areas confirmed by reviewers:** real-time lock discipline and setup swapping, tap/aggregate/IOProc failure cleanup, buffer/pointer bounds handling, tap-exclusion policy, polling/metering gating, and build-script quoting. No unbounded growth, network/update surface, or credential logging was found beyond the `pid.*` settings growth (item 9).

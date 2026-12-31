# ToneTap Unified Remediation — Completion Report

Baseline: `42861c1` (docs committed in `c50492e`). All fixes below were
implemented item-by-item, tested, committed, and pushed to `origin/main`.
Authoritative checklist and per-item progress are in
[`docs/UNIFIED_REMEDIATION_PLAN.md`](UNIFIED_REMEDIATION_PLAN.md).

## A. Verified findings

Classifications reflect re-verification against the codebase and post-fix
behavior; full pre-fix evidence is in [`docs/REVIEW_REPORT.md`](REVIEW_REPORT.md).

| Item | Classification | Key symbols / evidence | Resolution |
|---|---|---|---|
| F1 | Confirmed bug | `MasterOutputPolicy.MasterOutputController.neutralizeHardwareIfNeeded` | Hardware normalized once per software-volume device/session only after tap active; tests added |
| F2 | Confirmed perf/UI | `VolumeHUDController` anchor cache, `MediaKeyMonitor` batch drain | Cache invalidated on screen/app activation, visible HUD reposition skipped, key actions batched |
| F3 | Confirmed robustness | `EnginePersistenceStore`, `AppAudioSettings.validatedForPersistence`, `EQPreset.validatedForPersistence` | Versioned v2 envelopes, v1 migration retained, entry-wise lossy decode, validation/clamping, backups/diagnostics without payloads |
| F4 | Confirmed security | `build-app.sh` | Hardened runtime ad-hoc signing verified (`flags=0x10002(adhoc,runtime)`); release docs added |
| F5 | Confirmed DSP bug | `TapTargetResolver`, `SampleRateObservationPlanner`, `ActiveTapHandle.appliedSampleRate` | Rate listeners per active target; unchanged UID/processes with new rate restarts tap/global tap |
| F6 | Confirmed bug | `EQPreset.highPassHz`, `AppAudioSettings.apply/resetEQ` | HPF stored/applied/decoded with legacy default 20 Hz; Flat/reset clears HPF |
| F7 | Confirmed UI bug | `ToneTapAppDelegate.handleRunningAppsChanged`, `SideContentHeightKey` | Stale drawer resets to `.none`; fallback close UI; panel frame resync |
| F8 | Confirmed bug | `InputVolumeControl`, `InputStateReconciliation`, input engine sync/write | Shared main→element-1 helpers, hardware input mute when available, muted-read volume preserved, switch errors surfaced, input state persisted |
| F9 | Confirmed leak/robustness | `EphemeralSettingsPolicy` | `pid.*` keys excluded from save/load and pruned when process exits |
| F10 | Confirmed bug/perf | `ProcessObjectResolution.resolve(livePIDs:…)`, `RunningAudioApp.processObjectPIDs` | Fresh object→PID map validates expected PIDs; per-candidate HAL liveness queries removed |
| F11 | Confirmed bug | `AudioTapEngine.retryRequiredGlobalSoftwareTap`, `PlayingStatePollingPolicy` | Refresh retries immediately; polling stays alive and retries with exponential backoff |
| F12 | Confirmed bug | `HardwareOutputListenerKey.deviceUID`, `HardwareOutputObservationPlanner` | Full target identity in listener key; UID reuse forces teardown/re-registration |
| F13 | Confirmed bug | `AppAudioSettings.enforceVolumeRange` | Ceiling enforced in update path and persisted load (2× / 4× with overdrive) |
| F14 | Confirmed safety | `VolumeHUDController` AX helpers, screen fallback | CF type-ID checks replace force-casts; Control Center path verified; safe screen lookup |
| F15 | Confirmed correctness/perf | `EQResponse.responseDB/responseCurveDB`, `EqCurveCanvas` Equatable graph | Magic Boost parity in bypass/enabled graph; curve recomputes only on DSP/palette/drag/size changes |
| F16 | Confirmed perf | `MeterRowModel`, `MeterLevelsModel`, `AppLevelMeterView` | Per-bundle row observables; only changed row publishes |
| F17 | Confirmed perf | `EQProcessor.process/configure` | Flat setup/delay/scratch tables, memset skipped when fully written, maxmgv skip + vectorized limiter; modest measured gains recorded |
| F18 | Confirmed robustness | `DeviceRefreshPolicy`, `AudioTapEngine.refreshDevices` | Empty/zero-size query reconciles empty state; query failure logs/surfaces and clears stale devices/observers |
| F19 | Confirmed robustness | `HardwareOutputObservationPlanner.markInstalled/markRemoved` | Only successful listener installs active; failed add/remove remains pending and retries |
| F20 | Confirmed perf | `StatusItemPresentation`, `ToneTapAppDelegate.updateStatusItem` | Cached symbol images/font, redundant `receive(on:)` removed, updates deduplicated; follow-up `df192c1` uses emitted volume/muted values so the display stays in sync with hardware changes |
| F21 | Confirmed perf | `ToneTapAppDelegate.ensureVolumeHUDController` | HUD created lazily on first media key/software-volume activation |
| F22 | Confirmed perf | `PersistenceSnapshotTracker`, `DebouncedPersister` | Dirty-domain encoding/writes; immediate saves cancel debounce (no double write); flush only pending |
| F23 | Confirmed perf | `ProcessOwnerCacheSignature`, `refreshRunningApps` | Structured signature replaces interpolated strings; bundle-ID fast path; precomputed sort flags |
| F24 | Confirmed perf | `DefaultDeviceRefreshPolicy`, default-change handlers | Cached default flags update without capability re-probe; full refresh fallback only when cache misses |
| F25 | Confirmed bug | `EngineErrorStore`, `updateError` | Per-source errors prevent cross-clearing; controller nil error mirrored; app-tap error clears on stop/success |
| F26 | Confirmed bug | `VolumeKeyPolicy.shouldApply`, `MediaKeyMonitor` | Mute `.repeatKey` ignored while event still consumed; volume repeats still apply |
| F27 | Confirmed bug | `CustomPresetID.make`, `saveCustomPreset` | UUID-based unique IDs independent of slug/time; legacy IDs preserved |
| F28 | Confirmed tooling bug | `Scripts/test.sh` | CLT `Testing.framework` flags only on CLT-only installs; Xcode path uses plain `swift test` |
| F29 | Confirmed coverage/docs gap | `DSPResponseTests`, README | Added deterministic DSP/HPF matrix and updated README coverage claim |
| U1 | Confirmed robustness/design | `EQProcessor.process`, `isSupportedTapFormat`, `tapFormatValidationError`, `docs/AUDIO_FORMAT_INVENTORY.md` | Explicit interleaved/planar/mono mapping, pre-IOProc tap format validation, deterministic silence fallback, full layout tests |
| U2 | Confirmed robustness | `EQProcessor.configure` + `ConfigurationResult` + factory seam | Atomic setup allocation, previous filter retained on failure, partial setups destroyed once, engine only marks `appliedDSP` on success |
| U3 | Validation gap | `StagedTeardown`, wake observer, `docs/LIFECYCLE_VALIDATION.md` | Audit + idempotent reverse-order rollback seam + 12-scenario manual matrix (manual execution pending) |
| U4 | Confirmed hardening gap | `MediaKeyMonitor.teardownTapResources`, `deinit`, `docs/MEDIA_KEY_LIFETIME.md` | Idempotent disable→remove-source→invalidate teardown; deinit guard; ownership/behavior documented + manual checklist |
| U5 | Process gap | `Sources/ToneTapBench`, `docs/PROFILING.md` | Profiling harness + baseline/after measurements; remaining UI/CoreAudio metrics listed as manual |

## B. Changes made

- **Audio correctness & DSP:** hardware normalization in software volume mode;
  input volume/mute unified sync/persistence; tap format/layout validation and
  explicit channel mapping; atomic EQ setup failure handling with result status;
  sample-rate reconciliation and rate listeners; EQ response Magic Boost parity
  and fast callback path; overdrive ceiling enforcement; HPF preset persistence.
- **Engine lifecycle/state:** live process map validation against expected PIDs;
  ephemeral `pid.*` settings; device-refresh empty/error reconciliation; hardware
  listener UID identity + install/remove retry; staged reverse-order rollback
  for per-app/global tap creation; wake refresh trigger; per-source error store
  with master-controller nil mirroring; global software-tap retry/backoff.
- **Persistence:** versioned schema-2 envelopes + legacy schema-1 migration with
  originals preserved, entry-by-entry decoding, validation/clamping, corrupt or
  future payload backup/diagnostics without payload contents, dirty-domain
  snapshots, pending-only debounce flush, input state persisted with defaults.
- **UI/perf:** HUD AX hardening, anchor cache/visible skip, lazy HUD creation,
  batched media-key HUD updates, per-row meter observables, Equatable EQ curve
  graph, status item image/title caching/dedupe, media-key mute-repeat handling.
- **Post-remediation follow-ups:** stable local development signing
  (`Scripts/setup-dev-signing.sh`, `build-app.sh`) keeps TCC grants across
  rebuilds; status item update fix (`df192c1`) uses emitted Combine values;
  GitHub releases `v1.1.0` and `v1.1.1` published from main.
- **Tooling/docs:** hardened runtime signing, toolchain-aware test script,
  profiling harness/report, persistence schema, audio format inventory,
  lifecycle manual matrix, media-key lifetime audit, release signing/notarization
  and entitlements audit docs, README coverage update.

Compatibility/migration: legacy `tonetap.*.v1` payloads are read and copied into
`tonetap.*.v2` envelopes while v1 remains untouched; legacy preset IDs and
`highPassHz` defaults remain supported; new persisted input fields are optional
for older payloads; listener identity now includes device UID; no on-disk
database/external format changes.

## C. Tests

Exact commands and results:

- `./Scripts/test.sh` → **113 tests in 16 suites passed** (final run).
- `swift run -c release ToneTapBench 2000` → microbenchmarks recorded in
  `docs/PROFILING.md` (baseline and after-item numbers; e.g. bypassed DSP block
  1.52 µs → 0.89 µs; 10-band 56.0 µs → 54.4 µs; overdrive 57.5 µs → 56.3 µs).
- `./build-app.sh` → succeeded; `codesign -dv --verbose=4 build/ToneTap.app`
  reports `flags=0x10002(adhoc,runtime)`; `codesign --verify --deep --strict
  build/ToneTap.app` succeeded.
- `Scripts/test.sh` Xcode-toolchain branch verified with stub
  `xcode-select`/`swift` (emits plain `test --filter foo`); real CLT run used
  the CLT Testing.framework flags and passed.
- `git grep` credential/secret pattern scan was clean.

Not run (and why):

- Real-macOS hardware/device/TCC/sleep-wake/manual UI matrix (headless CLI
  environment, no audio devices or user grants) — tracked in
  `docs/LIFECYCLE_VALIDATION.md`.
- Manual media-key pass-through/repeat/mode-switch checks — tracked in
  `docs/MEDIA_KEY_LIFETIME.md`.
- Instruments/CoreAudio callback timing and missed-cycle counters, UI-open CPU,
  default-change refresh timing, menu-bar CPU — listed in `docs/PROFILING.md`.
- Developer ID notarization/stapling — documentation added; no distribution
  credentials in this environment.

## D. macOS manual validation still required

Mac-generic (any real Mac build with permissions):

1. All 12 `U3` lifecycle matrix rows: output disconnect/reconnect, default
   output change, target app kill/restart, sleep/wake, sample-rate change,
   rapid tap toggles, multiple app + global taps, permission revoke/regrant then
   Refresh, quit during playback, repeated launch/quit cycles.
2. Media-key checklist: repeated interception enable/disable, timeout/user-input
   tap re-enable, stop while events delivered, deallocate after stop, hardware
   vs software mode switch, unrelated brightness/playback pass-through,
   permission revocation/regrant.
3. UI/perf Instruments captures listed in `docs/PROFILING.md` (HUD smoothness
   under held keys, panel-open CPU, meter updates with multiple apps, idle CPU
   with HUD lazy creation, slider drag, refresh count/timing, callback missed
   cycles, global tap recreation, memory growth).

Hardware-specific (requires actual output/input devices):

4. Verify ASBD/layout inventory (`docs/AUDIO_FORMAT_INVENTORY.md`) on real
   per-app/global taps and bidirectional aggregates; confirm sample-rate
   listener recovery on 44.1/48/96 kHz changes.
5. Confirm hardware-volume normalization on devices with hardware volume/mute
   and input mute behavior on devices exposing `kAudioDevicePropertyMute` vs
   volume-zero fallback.

## E. Risks and deferred work

- Hardware behavior is not proven by unit tests; all CoreAudio/TCC/sleep-wake
  and real-device matrix items remain pending manual validation.
- Measured DSP micro-optimizations were modest for filter-heavy paths (~2–3%);
  bypassed path improved ~41% with memset skip. No optimization showed a
  regression beyond noise; `F15` trig hoist was within noise and retained as
  structural clarity while Equatable graph caching provides the UI benefit.
- Runtime UI/CoreAudio performance metrics require real macOS Instruments runs;
  thresholds were documented per `docs/PROFILING.md` as no regression beyond
  ~10% microbenchmark noise for accepted optimizations.
- Sleep/wake recovery relies on `didWakeNotification` refresh; actual CoreAudio
  behavior across sleep must be verified manually.
- `F3` backups are retained under `.backup` keys and legacy v1 keys are kept;
  no automatic cleanup of old backups is implemented (intentional preservation).
- Developer ID signing/notarization is documented but not executed; App Sandbox
  is not enabled and no entitlements file is currently required.
- No third-party dependencies were added. Existing Swift compiler warning in a
  debounce test closure (`value` mutated after capture) is pre-existing test
  style noise, not a failure.

## F. Diff summary

- **New source files:** `EnginePersistence.swift`, `EngineErrorState.swift`,
  `InputVolumeControl.swift`, `DeviceRefreshPolicy.swift`,
  `EphemeralSettingsPolicy.swift`, `CoreAudioLifecycle.swift`,
  `StatusItemPresentation.swift`, `Sources/ToneTapBench/main.swift`.
- **Engine/UI updates:** `AudioTapEngine*.swift`, `EQProcessor.swift`,
  `EQResponse.swift`, `HardwareOutputSync.swift`, `MasterOutputPolicy.swift`,
  `MeterLevelsModel.swift`, `PlayingStatePollingPolicy.swift`,
  `TapReconciliation.swift`, `VolumeKeyControl.swift`, models
  (`AppAudioSettings`, `EQPreset`, `AudioDevice`, `ProcessObjectResolver`,
  `RunningAudioApp`), `EqCurveCanvas.swift`, `SegmentedLevelMeter.swift`,
  `ToneTapMainWindowView.swift`, `ToneTapSideWindowView.swift`,
  `ToneTapAppDelegate.swift`, `MediaKeyMonitor.swift`, `build-app.sh`,
  `Scripts/test.sh`, `Package.swift`, `README.md`.
- **Tests:** 12 existing suites expanded + new `PersistenceTests`,
  `InputVolumeControlTests`, `DeviceRefreshPolicyTests`,
  `CoreAudioLifecycleTests`, `EngineErrorStateTests`, `DSPResponseTests`
  (113 tests / 16 suites).
- **Docs:** `AUDIO_FORMAT_INVENTORY.md`, `PERSISTENCE_SCHEMA.md`,
  `PROFILING.md`, `LIFECYCLE_VALIDATION.md`, `MEDIA_KEY_LIFETIME.md`,
  `RELEASE_HARDENING.md`, `COMPLETION_REPORT.md`, updated
  `UNIFIED_REMEDIATION_PLAN.md`.
- **Migrations:** persistence schema v1→v2 envelopes with retained legacy keys
  and corrupt/future backups; legacy preset IDs/HPF defaults supported; input
  fields optional in `PersistedMasterState`.

## G. Recommended next step

Run the real-macOS validation pass: execute the 12-scenario
`docs/LIFECYCLE_VALIDATION.md` matrix and media-key checklist on a signed build
with real output/input devices and permissions, and capture the Instruments
metrics listed in `docs/PROFILING.md`. Fix any hardware discrepancies as new
tracked tasks before enabling Developer ID notarization per
`docs/RELEASE_HARDENING.md`.

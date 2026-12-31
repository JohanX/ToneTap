# CoreAudio Lifecycle Audit & Manual Validation Matrix (U3)

This document records ownership, transition, and teardown rules for ToneTap's
CoreAudio resources, plus the macOS hardware matrix that must be executed on a
real desktop before release. The automated test environment is headless (no
audio hardware, no System Audio Recording/Accessibility grants), so hardware
scenarios below are intentionally marked **Pending manual macOS validation**.

## Resource ownership

| Resource | Created by | Owner | Teardown |
|---|---|---|---|
| Process tap (`AudioObjectID`) | `AudioHardwareCreateProcessTap` in `AudioTapEngine+Taps.startTap` / `AudioTapEngine+Volume.startGlobalSoftwareVolumeTap` | `ActiveTapHandle.tapID` (or staged rollback before commit) | `AudioHardwareDestroyProcessTap` exactly once |
| Private aggregate device | `AudioHardwareCreateAggregateDevice` | `ActiveTapHandle.aggregateID` | `AudioHardwareDestroyAggregateDevice` after IOProc destruction |
| IOProc callback | `AudioDeviceCreateIOProcIDWithBlock` | `ActiveTapHandle.ioProcID` | `AudioDeviceStop`, then `AudioDeviceDestroyIOProcID` |
| Per-app tap dictionary entry | `startTap` success | `activeTaps[bundleID]` | `stopTap` removes entry before teardown so repeated stop/exit is a no-op |
| Global software tap | `MasterOutputController` via `startGlobalSoftwareVolumeTap` | `globalTapHandle` | `stopGlobalSoftwareTap` stops IOProc, destroys IOProc/aggregate/tap, clears exclusions and count |
| Hardware output listeners | `AudioObjectAddPropertyListenerBlock` | `hardwareOutputListenerBlocks` keyed by `HardwareOutputListenerKey` (includes device UID) | Planner diff removes old keys; failed add/remove remain pending for retry |
| Sample-rate listeners | `AudioObjectAddPropertyListenerBlock` | `sampleRateListenerBlocks` keyed by `SampleRateObserverKey` (object ID + UID) | `updateSampleRateObservers` removes non-target keys; `deinit` removes remaining blocks |
| System/workspace listeners | `installListeners` | `hardwareListenerBlock`, `defaultOutputListenerBlock`, `defaultInputListenerBlock`, `processListListenerBlock`, `workspaceObservers` | `deinit` removes CoreAudio blocks and workspace observers |
| Poll/meter/refresh tasks | `startPollingPlayingState`, `startMeteringLoop`, `scheduleRefresh` | `pollTask`, `meterTask`, `refreshCoalesceTask` | Cancelled on shutdown/deinit; poll task exits when `shouldPollPlayingState()` false |

## State transition audit

- **Staged creation failure:** `StagedTeardown` records each acquired resource's
  destroy closure in acquisition order (tap → aggregate → IOProc). Any failure
  (format validation, EQ configure, aggregate, IOProc, start) calls `rollback()`,
  which runs closures in reverse order exactly once and clears the list.
  `rollback()` is idempotent. Success calls `commit()`, transferring ownership to
  `ActiveTapHandle`. `CoreAudioLifecycleTests` verify reverse order, idempotence,
  and commit behavior without hardware.
- **Start failure after IOProc creation:** `rollback()` destroys IOProc,
  aggregate, then tap (matching prior explicit cleanup). `AudioDeviceStop` is
  invoked on active handles in `stopTap`/`stopGlobalSoftwareTap` before IOProc
  destruction.
- **App/process exits:** `refreshRunningApps` refreshes `liveAudioProcessPIDs`
  and per-app expected PIDs; `resolvedProcessObjectIDs` rejects reused/mismatched
  IDs (F10). Taps for missing apps are stopped in `refreshRunningApps` and
  `reconcileActiveTapsForDeviceChange`; ephemeral `pid.*` settings are pruned
  (F9).
- **Output/input device removal:** `refreshDevices` treats zero-size/empty query
  as an empty valid list and clears published devices/defaults, stops/reconciles
  taps and global software tap, and removes sample-rate listeners (F18/F5/F12).
  Hardware output listener keys include device UID so object-ID reuse tears down
  and re-registers (F12).
- **Default output/input changes:** `handleDefaultOutputChanged` and input
  selection update flags from cached devices (falling back to full refresh if
  unknown) and reconcile app/global taps; global tap restarts if target UID or
  sample rate changed (F24/F5/F1/F11).
- **Sample-rate changes:** per-target `kAudioDevicePropertyNominalSampleRate`
  listeners trigger refresh/reconciliation; `ActiveTapHandle.appliedSampleRate`
  mismatch restarts the tap/global tap (F5).
- **Sleep/wake:** `NSWorkspace.didWakeNotification` schedules coalesced device
  list + running-app refresh so hardware/device changes missed while listeners
  were suspended are reconciled. This is a recovery trigger; actual sleep/wake
  behavior still requires manual validation.
- **Rapid start/stop and teardown:** all lifecycle mutations run on
  `@MainActor`; `stopTap` removes the dictionary entry before touching CoreAudio
  so duplicate stop calls cannot double-destroy; global flags/counts are updated
  after successful creation or removal. `activeTapCount` is always recomputed as
  `activeTaps.count + (globalTapHandle != nil ? 1 : 0)` on those transitions.
- **Exit during teardown:** `applicationWillTerminate` invalidates media
  monitor/HUD, then `AudioTapEngine.shutdownAllTaps()` stops every app tap and
  global tap and flushes pending persistence. Hosting views are released when
  panels close.
- **Multiple app taps + global tap:** each app tap owns its own
  tap/aggregate/IOProc/processor; global tap has a separate handle and exclusion
  set. `refreshGlobalTapExclusionsIfNeeded` updates exclusions when app taps
  change. Manual validation still required for concurrent audio behavior.

## Automated verification (headless)

- `./Scripts/test.sh` — 113 tests / 16 suites pass after U3 and final follow-ups.
- Staged teardown and failure ordering: `CoreAudioLifecycleTests`.
- Device removal/default/sample-rate/PID-reuse/owner-cache policies:
  `DeviceRefreshPolicyTests`, `ReconciliationTests`, `AudioEnginePolicyTests`.
- These tests validate pure policies and staged cleanup bookkeeping; they do
  **not** prove hardware/CoreAudio timing, sleep/wake, or permission behavior.

## Manual macOS validation matrix

Status legend: **Pending manual** = not executable in this headless environment.
Run on a Mac with built `ToneTap.app`, System Audio Recording and Accessibility
permissions granted, and at least one output device plus a target audio app.
Record pass/fail and attach Console/Instruments notes.

| # | Scenario | Steps | Expected | Status |
|---|---|---|---|---|
| 1 | Disconnect current output device | Play audio through ToneTap; disconnect USB/Bluetooth output (or use Audio MIDI Setup to remove) | No permanent silence, stale active state, or leaked tap; banner/error actionable; `activeTapCount` reflects stopped tap | **Pending manual** |
| 2 | Reconnect output device | Reconnect the same device after #1 | Audio recovers when device returns/default restored; no duplicate taps/listeners | **Pending manual** |
| 3 | Change default output device | Switch default output between built-in and external while apps are tapped | Routing/volume update consistently; global software tap restarts if needed; no double attenuation | **Pending manual** |
| 4 | Kill target app | Force quit the tapped app while playing | Tap + state cleaned up; `runningApps` updates; meter clears; `pid.*` ephemeral settings gone | **Pending manual** |
| 5 | Restart target app | Relaunch the app after #4 | New process discovered and tappable; settings restored from bundle ID settings; no stale PID tap | **Pending manual** |
| 6 | Sleep/wake Mac | Play audio/tapped app; sleep; wake | Taps/listeners recover or fail visibly and safely; no stuck global tap or stale device list | **Pending manual** |
| 7 | Change sample rate | Switch output device sample rate (e.g., 44.1 ↔ 96 kHz) while tapped | Coefficients/tap target refreshed (F5); EQ/HPF remain centered; no crash | **Pending manual** |
| 8 | Rapidly toggle taps | Quickly enable/disable/toggle app EQ/tap repeatedly | No duplicate resources, crashes, or stuck lifecycle state; `activeTapCount` consistent | **Pending manual** |
| 9 | Start/stop several taps | Start multiple app taps + global software tap | Global audio stable; no unexplained mute/crash; CPU/memory bounded | **Pending manual** |
| 10 | Revoke/regrant audio permission → Refresh | Revoke System Audio Recording permission, then grant and press Refresh | Software tap retries/recover (F11); errors clear after successful refresh; no stale error | **Pending manual** |
| 11 | Quit during active playback | Quit ToneTap while app/global taps are running | Teardown completes once; no lingering helper processes/taps; pending state flushed | **Pending manual** |
| 12 | Repeated launch/quit cycles | 20+ launch/quit cycles with taps | Memory/tap/resource counts return to baseline; no leaks (cross-check `U5` profiling) | **Pending manual** |

Any failure becomes a new tracked task with reproduction steps and evidence.

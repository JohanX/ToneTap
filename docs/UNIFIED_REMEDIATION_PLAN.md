# ToneTap — Unified Remediation Plan

**Sources merged:**
1. `docs/REVIEW_REPORT.md` — internal 4-agent review (performance, security, edge cases, explorer), 37 raw findings → 29 unique items `F1`–`F29`.
2. External ChatGPT review — 9 workstreams (§2–§10) + process guidance (§11–§13); fully merged into this plan and removed from the repo after completion.

**Reconciliation baseline:** current checkout at commit `42861c1` (only the review docs are untracked). Re-verify each item against HEAD before changing code.
**Result:** 29 existing unique items + 5 new items (`U1`–`U5`) = **34 unified backlog items**. No existing finding was invalidated; the external report adds depth in DSP layout validation, filter failure handling, lifecycle validation, input-event lifetime, and measurement discipline.

---

## 1. Execution Rules

These combine the constraints from both reviews and apply to every task below.

- **Verify first.** Trace each finding end-to-end in the current source; classify it as *Confirmed bug*, *Robustness risk*, *Enhancement*, or *Not applicable / already fixed* (with file + symbol evidence). Do not re-implement fixed items; add a regression test instead.
- **No broad refactors.** Preserve the existing architecture unless a concrete defect requires changing it. Keep patches small and reviewable per item/group.
- **Real-time safety is non-negotiable.** No allocation, blocking locks/waits, main-queue dispatch, file I/O, logging, or Swift runtime-heavy work added to the render callback. The existing try-lock/setup-swap discipline must be preserved.
- **Preserve user data.** Persistence changes must be backward-compatible or include a safe migration; never overwrite unreadable data before migration/recovery succeeds.
- **Evidence over claims.** Performance changes need before/after measurements (see `U5`); hardware-dependent behavior must be validated manually on macOS and never marked passed from unit tests alone.
- **No secrets or fake signing.** Never commit credentials, certificates, or fake identities to scripts/repo.
- **Tests accompany fixes.** Each fix adds/updates deterministic tests near the behavior it verifies, without weakening assertions to make failures pass.
- **Required final deliverable** (after implementation): report sections A–G — verified findings, changes made, tests run (exact commands + counts), macOS manual validation still required, risks/deferred work, diff summary, recommended next step.

---

## 2. Reconciliation & Deduplication

### External report mapping

| External § | Topic | Disposition | Unified ID(s) | Notes from code check |
|---|---|---|---|---|
| §2 | Audio buffer-layout validation & channel mapping | **New** | `U1` | Existing tests cover stereo interleaved 1/1, non-interleaved 2-buffer, and input-offset skipping; no format validation, explicit layout policy, mismatched-layout, multichannel, or zero/nil-buffer handling. Robustness risk (needs real ASBD confirmation). |
| §3 | EQ & high-pass DSP response tests | **Partial overlap → extended** | `F29` | Existing `EQResponseTests.matchesMeasuredDSP` already compares graph vs measured `EQProcessor` output at 40/120/1k/4k/8k Hz with representative bands + HPF, and `EQProcessorTests.eqBypassAndMagicBoostMatrix` checks 1 kHz band/preamp/Magic Boost/bypass. Remaining gaps: individual low/mid/high band boost/cut, band isolation, standalone HPF attenuation/passband via processor, enabled-flat, silence/non-finite, extreme settings, sample-rate matrix, unsupported layouts. |
| §4 | Collision-resistant custom preset IDs | **Duplicate** | `F27` (= E9) | Same second-resolution slug+timestamp ID bug. External adds preservation/compat test requirements. |
| §5 | Versioned & recoverable persistence | **Duplicate** | `F3` (= S2 + E4 + R9) | External adds: atomic/safe writes, preserve original payload until migration succeeds, diagnostics without logging payload contents, versioned schemas. |
| §6 | Filter setup failure handling | **New** | `U2` | `vDSP_biquad_CreateSetup` returns optional; current `configure()` stores `nil` and still advances configured/applied state in callers. Robustness risk (allocation failure). |
| §7 | CoreAudio tap lifecycle & device-transition validation | **Partial overlap → new validation workstream** | `U3` (overlaps `F5`, `F10`, `F18`, `F11`, `F12`, `F19`, `F1`) | Staged cleanup for create/aggregate/IOProc failures was verified healthy. Missing: ownership audit across sleep/wake, rapid toggles, exit-during-start, kill-during-teardown, device unplug/replug, and real-hardware validation matrix. |
| §8 | Media-key event-tap lifetime | **New** | `U4` | `MediaKeyMonitor` passes `Unmanaged.passUnretained(self)` as tap `userInfo`. `ToneTapAppDelegate.applicationWillTerminate` calls `invalidate()` then nils the monitor, so the current teardown order looks safe, but there is no defensive deinit teardown and no test/verification of no-callback-after-teardown. Robustness hardening. |
| §9 | Performance profiling (measure before optimizing) | **New process gate** | `U5` | Applies to `F2`, `F15`–`F24`. No optimization accepted without before/after measurements; correctness-only part of `F15` (Magic Boost parity) is mandatory regardless. |
| §10 | Packaging & release hardening | **Partial overlap → extended** | `F4` (+ release docs subtask) | `F4` already covers `--options runtime`. External adds: entitlements audit, reproducible artifacts, documented Developer ID + notarization workflow, no committed credentials. |
| §11 | Cross-cutting code-quality expectations | **Process** | §1 / §6 | Adopted as execution/review criteria. |
| §12 | Required final report (A–G) | **Process deliverable** | §6 | Adopted verbatim as completion format. |
| §13 | Suggested execution strategy | **Process** | §4 phases | Integrated below (recon → DSP/format validation → fixes → profile → lifecycle/manual validation → final report). |

**Resulting counts:** 29 `F` items + 5 `U` items = 34. External report gave 2 pure duplicates, 3 partial overlaps (2 extended, 1 producing extended validation work), and 5 genuinely new items.

---

## 3. Unified Backlog (34 items)

| ID | Priority | Effort | Title | Source | Phase |
|---|---|---|---|---|---:|
| F1 | P0 | M | Neutralize hardware volume/mute in software-volume mode | E1 | 1 |
| F2 | P0 | M | Cache HUD menu-bar anchor; stop AX tree walk per key event | P1 | 1 |
| F14 | P1 | S | HUD safe AX casts / screen fallback / private-selector containment | S3 + R11 | 1 |
| F4 | P1 | S(+M) | Hardened runtime signing + release hardening docs | S1 + ext §10 | 1 (+4 docs) |
| F13 | P1 | S | Enforce 2× volume ceiling when overdrive disabled (engine-level) | R6 | 1 |
| F6 | P1 | S/M | Preset/Flat high-pass state consistency | R2 + E10 | 1 |
| F7 | P1 | S | Side drawer when selected app exits | R3 + E11 | 1 |
| F11 | P1 | S/M | Retry required global software tap after permission grant/refresh | E5 | 1 |
| U1 | P1 | M/L | Validate audio buffer formats/layouts; explicit channel mapping | ext §2 | 2 |
| U2 | P2 | M | Filter setup failure handling (no false "applied", keep last valid) | ext §6 | 2 |
| F5 | P1 | M | Restart/reconfigure taps on output sample-rate change | E3 + R1 | 2 |
| F3 | P1 | M | Persistence validation, entry-wise decode, versioning, recovery | S2 + E4 + R9 + ext §5 | 2 |
| F8 | P1 | M | Unify input volume read/write fallback; fix input mute handling | R4 + E12 | 2 |
| F9 | P1 | S/M | Make `pid.<pid>` fallback settings ephemeral/pruned | R5 | 2 |
| F10 | P1 | M | Process liveness from fresh live map (PID-reuse fix + drop HAL queries) | E7 + P3 | 2 |
| F12 | P1 | S | Hardware listener planning aware of device UID reuse | E2 | 2 |
| F19 | P2 | S | Retry failed hardware listener installation | E8 | 2 |
| F18 | P2 | S | Handle empty/failed device query without stale state | E14 | 2 |
| U5 | P2 | M | Profiling gate: baseline + before/after metrics for perf work | ext §9 | 3 (baseline in 0) |
| F15 | P2 | M | Cache/optimize EQ curve; include Magic Boost in response | P2 + E13 | 3 |
| F16 | P2 | M | Per-row meter invalidation | P4 | 3 |
| F17 | P2 | M/L | Real-time callback hot-path optimization | P5 | 3 |
| F20 | P2 | S | Status item update dedupe/caching | P6 | 3 |
| F21 | P2 | S | Lazy HUD controller creation | P7 | 3 |
| F22 | P2 | M | Persistence dirty-key/debounce efficiency | P8 | 3 |
| F23 | P2 | S | Poll signature structs + AppKit lookup order | P9 | 3 |
| F24 | P2 | S | Avoid full device re-probe on default-output change | P10 | 3 |
| U3 | P2 | M | CoreAudio lifecycle audit + manual device-transition matrix | ext §7 | 4 |
| U4 | P3 | S | Media-key event-tap lifetime verification/hardening | ext §8 | 4 |
| F25 | P3 | S | Fix stale/cross-cleared `lastError` | R8 + E6 | 4 |
| F26 | P3 | S | Ignore mute-key repeat events | R7 | 4 |
| F27 | P3 | S | Collision-resistant custom preset IDs (UUID + compat) | E9 + ext §4 | 4 |
| F28 | P3 | S | Toolchain-aware `Scripts/test.sh` | R12 | 4 |
| F29 | P3 | M/L | Close test gaps (incl. expanded DSP/HPF matrix) + README fixes | R10 + ext §3 | 4 |

Priority counts: **P0 = 2**, **P1 = 13**, **P2 = 13**, **P3 = 6**.

---

## 4. Phased Remediation Plan

### Phase 0 — Reconnaissance & baseline (before edits)

- [x] **0.1 Repo state:** baseline on `42861c1`, 64 tests passing; toolchain/build/test discovery documented (Swift 6, CLT flags later made toolchain-aware in F28). **DONE**
- [x] **0.2 Re-verify findings:** findings re-verified in `docs/REVIEW_REPORT.md` / unified plan; each item tracked through fixes/tests. **DONE**
- [x] **0.3 Audio format inventory (feeds `U1`):** source-derived ASBD/layout inventory documented in `docs/AUDIO_FORMAT_INVENTORY.md`; real-device format capture remains part of manual validation. **DONE (automated/source)**
- [x] **0.4 Baseline profiling (starts `U5`):** `ToneTapBench` baseline captured in `docs/PROFILING.md`; hardware/UI runtime metrics require manual macOS Instruments capture (documented checklist). **DONE (microbenchmark baseline; manual metrics listed)**
- [x] **0.5 Dependency check:** ordering followed (U1 layouts before F17, F3 persistence before F27/F22, listener identity before lifecycle audit, etc.). **DONE**

**Phase 0 exit:** short verification note + baseline metrics saved in the working notes/PR description.

---

### Phase 1 — Critical fixes & immediate hardening (target 2–3 days)

- [x] **F1 — Hardware normalization in software-volume mode** (P0, M) — **DONE**
  - In `MasterOutputPolicy` / `AudioTapEngine+Volume`, when entering `.softwareVolume` (balance threshold, Force software, hardware-write fallback), normalize hardware volume to `1.0` and unmute via the device's mute mechanism; handle partial hardware-write failures the same way; optionally preserve/restore prior hardware state on return to `.hardwareVolume`.
  - Tests: controller transitions + partial-failure fallback; manual smoke on a hardware-volume device (hardware 50% → enable balance/force software → no double attenuation; hardware mute → software unmute audible).
- [x] **F2 — HUD anchor caching / key-repeat coalescing** (P0, M) — **DONE**
  - Cache sound/Control Center anchor X per screen, invalidate on screen parameter change; reposition only when hidden or anchor invalid; coalesce repeated key events before `show()`.
  - Tests/manual: hold volume key — HUD stays smooth; no AX IPC storm (profile in `U5`).
- [x] **F14 — HUD hardening** (P1, S — same file as F2, do together) — **DONE**
  - Replace `as! AXUIElement`/`as! AXValue` with guarded casts; optional Control Center path verification; eliminate `NSScreen.screens[0]` force-index; keep private glass styling optional/graceful.
- [x] **F4 — Hardened runtime signing** (P1, S) — **DONE**
  - `build-app.sh`: `codesign --force --options runtime --sign - --timestamp=none "$APP_DIR"`. Do not add `disable-library-validation`. Verify with `codesign -dv --verbose=4`. Release-distribution/notarization documentation tracked in Phase 4.
- [x] **F13 — Engine-level overdrive clamp** (P1, S) — **DONE**
  - When `overdriveEnabled == false`, clamp `volume` to `2.0` and report as gain change (not metadata-only); apply on load too. Test via engine/updateSettings path.
- [x] **F6 — Preset/Flat HPF consistency** (P1, S/M) — **DONE**
  - Add `highPassHz` to `EQPreset` (decode default `20` for backward compatibility), persist/save/apply it; ensure Flat resets HPF; align `resetAppEQ` enabled-state semantics with `applyPreset`.
- [x] **F7 — Side drawer when selected app exits** (P1, S) — **DONE**
  - On `runningApps` update, reset stale `.app(bundleID)` drawer (or show explicit fallback with close button) and call `syncSidePanelVisibilityAndFrame()`; resync frame on content height changes.
- [x] **F11 — Retry required global software tap** (P1, S/M) — **DONE**
  - Refresh button, reconciliation, and (optionally with backoff) polling retry `applyMasterOutputState()` when software volume is required and `globalTapHandle == nil`.

**Phase 1 exit criteria:** audio correct across hardware↔software transitions; HUD smooth under held volume keys; no AX force-cast traps; hardened runtime flag present; overdrive clamp holds through engine API; Flat clears HPF; quitting selected app closes drawer; permission-grant + Refresh recovers software volume.

---

### Phase 2 — Audio engine, persistence & state robustness (target 5–7 days)

- [x] **U1 — Buffer layout/format validation & explicit channel mapping** (P1, M/L — new, external §2) — **DONE**
  - See detailed spec in §5.1. Format inventory in `docs/AUDIO_FORMAT_INVENTORY.md`; tap format validated before IOProc; explicit interleaved/planar/mono mapping with deterministic silence fallback; full layout test matrix added.
- [x] **U2 — Filter setup failure handling** (P2, M — new, external §6) — **DONE**
  - See §5.2. `configure()` is all-or-nothing, returns `ConfigurationResult`, keeps last valid filter/state, destroys partial setups once, logs failure outside callback; engine only records `appliedDSP` on `.applied`; injectable factory test seam + failure/recovery test added.
- [x] **F5 — Sample-rate change reconciliation** (P1, M) — **DONE**
  - `ActiveTapHandle` stores `appliedSampleRate`; resolver restarts when UID/process set is unchanged but rate differs beyond 0.5 Hz; per-device `kAudioDevicePropertyNominalSampleRate` listeners planned by UID+objectID (re-registered on ID reuse) for app and global tap targets; global tap recreates at new rate; pure resolver/planner tests added.
- [x] **F3 — Persistence hardening & recovery** (P1, M — expanded per external §5) — **DONE**
  - `EnginePersistenceStore`: v2 versioned envelopes + legacy v1 migration (v1 retained), per-entry lossy decoding, validation/clamping/non-finite drops, custom `Decodable` defaults, corrupt/future payload backup + diagnostics without payload contents, atomic per-key writes; `docs/PERSISTENCE_SCHEMA.md`; full migration/corruption/round-trip test suite.
- [x] **F8 — Input volume/mute sync unification** (P1, M) — **DONE**
  - Shared main→element-1 read/write helpers and pure reconcile/write policy; probes cache input volume elements + hardware mute element; hardware mute used when available with volume-zero fallback; stored volume preserved across muted reads; `setDefaultInputDevice` surfaces failure; input volume/mute persisted in master state with schema-compatible defaults; tests added.
- [x] **F9 — Ephemeral `pid.*` settings cleanup** (P1, S/M) — **DONE**
  - `EphemeralSettingsPolicy` excludes `pid.*` keys from persistence and from loaded payloads; runtime refresh prunes entries whose process is no longer live (and clears meter state); test covers exit, PID reuse, save/load filtering.
- [x] **F10 — Live process map for liveness + poll query removal** (P1, M) — **DONE**
  - `refreshRunningApps` stores fresh `objectID → pid` map and per-app expected process PIDs on `RunningAudioApp`; resolution uses live map + expected PID match (main or helper PIDs), rejecting reused object IDs; removed per-candidate HAL liveness queries and fallback uses live map; PID-reuse tests added.
- [x] **F12 + F19 — Hardware listener planner identity + install retry** (P1/P2, S — one pass) — **DONE**
  - `HardwareOutputListenerKey` now includes `deviceUID`; planner distinguishes desired vs successfully installed keys with `markInstalled`/`markRemoved`; add/remove return success and failures stay pending for retry (also retried on poll cadence); callback validates key/device UID; same-object-ID/new-UID and simulated install/removal failure tests added.
- [x] **F18 — Device refresh empty/failure handling** (P2, S) — **DONE**
  - `DeviceRefreshPolicy` treats zero-size or empty fetch as valid empty device list so `refreshDevices()` clears stale devices/defaults/observers; size/fetch errors log and surface via `lastError` while still clearing stale state; recovery clears the query error; policy tests added (plus existing removal-of-last-output controller test).
- [x] **F14 follow-up / scheduler:** no Phase 1 HUD items were deferred; `F2`/`F14`/`F21` completed without conflicts. **DONE (N/A)**

**Phase 2 exit criteria:** malformed preferences never crash and recover valid entries; format/layout matrix and filter-failure tests pass; sample-rate switch keeps EQ/HPF centered; hardware listeners survive UID/ID reuse and install failures; process exit prunes state; no PID-reuse stale tap acceptance; permission/refresh and device-empty paths verified.

---

### Phase 3 — Performance & UI polish (target 4–6 days; gated by `U5`)

- [x] **U5 — Profiling gate & before/after measurement** (P2, M — new, external §9) — **DONE (benchmarks + documented manual metrics)**
  - `docs/PROFILING.md` records baseline/after numbers for `ToneTapBench` hot paths and structural/perf evidence per F15–F24; manual UI/CoreAudio Instruments metrics are explicitly listed as pending on a real macOS session (headless environment).
- [x] **F15 — EQ curve caching/optimization + Magic Boost parity** (P2, M) — **DONE**
  - `magicBoost` added to `EQResponse.responseDB`/`responseCurveDB` (bypass returns boost only; enabled adds boost + preamp/bands/HPF) and passed from side panel; graph split into `Equatable` child keyed on DSP inputs/palette/drag/size so unrelated engine updates skip recompute; trig hoisted per curve point; parity tests for bypass/enabled graph vs DSP; baseline/after recorded in `docs/PROFILING.md` (trig hoist negligible; caching structural).
- [x] **F16 — Per-row meter observables** (P2, M) — **DONE**
  - `MeterLevelsModel` owns per-bundleID `MeterRowModel` observables; `AppLevelMeterView` observes only its row; test verifies sibling rows do not publish on another row's change; manual UI CPU capture remains on the validation checklist (`docs/PROFILING.md`).
- [x] **F17 — Real-time callback hot path** (P2, M/L) — **DONE**
  - Flat preallocated setup/delay tables + scratch buffers; redundant `memset` skipped on fully written common paths; `vDSP_maxmgv` peak skips limiter loop below threshold; over-threshold chunks vectorized (`vvtanhf` + sign restore); chunk-parity test; measured bypass 1.52→0.89 µs, 10-band 56.0→54.4 µs, overdrive 57.5→56.3 µs (`docs/PROFILING.md`); Instruments callback/missed-cycle validation remains manual.
- [x] **F20 — Status item dedupe/caching** (P2, S) — **DONE**
  - Cached menu-bar symbol images/font; removed redundant `receive(on:)` on main-actor publisher; deduplicated updates via `StatusItemPresentation` (muted/rounded percent derived symbol+title; non-finite safe); follow-up `df192c1` passes emitted volume/muted values into the update because synchronous `@Published` sinks observe pre-write values; tests updated; manual menu-bar CPU capture pending.
- [x] **F21 — Lazy HUD creation** (P2, S) — **DONE**
  - `VolumeHUDController` created via `ensureVolumeHUDController()` only on first media-key action or software-volume activation; removed launch-time HUD creation; app build verified; manual idle-memory capture pending.
- [x] **F22 — Persistence write efficiency** (P2, M) — **DONE**
  - `PersistenceSnapshotTracker` + dirty-domain checks encode/write only changed payloads on successful save; immediate engine saves cancel pending debounce and write once (no `saveCustomPreset` double write); `DebouncedPersister` tracks pending state, flush/cancel are no-ops when idle, single task slot; snapshot and debounce tests added.
- [x] **F23 — Poll allocations/lookups** (P2, S) — **DONE**
  - Structured `ProcessOwnerCacheSignature` replaces per-poll interpolated strings; CoreAudio `proc.bundleID` checked against `byBundle` before `NSRunningApplication` lookup; pinned/tapped sort flags precomputed once per refresh; signature tests added; manual refresh-timing capture pending.
- [x] **F24 — Default-device change device probing** (P2, S) — **DONE**
  - `DefaultDeviceRefreshPolicy` updates output/input default flags + ordering from cached devices (preserving capabilities/UIDs) and falls back to full refresh only when new default is missing; default output/input handlers use cache; tests added; manual default-change timing capture pending.

**Phase 3 exit criteria:** each perf item has before/after evidence; EQ graph reflects Magic Boost and updates only on DSP change; meters update per-row; RT callback has no common-case per-sample Swift limiter loop and no RT-safety regressions; UI drag/refresh idle CPU improved or unchanged (no regressions accepted without data).

---

### Phase 4 — Lifecycle validation, cleanup, tooling & tests (target 3–5 days)

- [x] **U3 — CoreAudio lifecycle audit + manual device-transition matrix** (P2, M — new, external §7) — **AUTOMATED/AUDIT DONE; MANUAL MATRIX PENDING**
  - `StagedTeardown` reverse-order/idempotent rollback seam used by both per-app and global tap creation; wake refresh trigger added; `docs/LIFECYCLE_VALIDATION.md` records ownership/transition audit, automated coverage, and 12-scenario manual matrix (Pending manual due headless environment). 3 lifecycle tests added.
- [x] **U4 — Media-key event-tap lifetime verification/hardening** (P3, S — new, external §8) — **CODE/DOC DONE; MANUAL MEDIA-KEY CHECKS PENDING**
  - Audited tap ownership/callback context; added idempotent `teardownTapResources()` (disable tap → remove run-loop source → invalidate port) used by `invalidate()` and defensive `deinit`; applicationWillTerminate invalidate-then-nil order preserved; `docs/MEDIA_KEY_LIFETIME.md` records invariants, pass-through/batch behavior, and manual validation checklist.
- [x] **F25 — Stale/cross-cleared `lastError`** (P3, S) — **DONE**
  - `EngineErrorStore` isolates master-output, device-query, output/input-switch, and per-app-tap errors; `lastError` mirrors deterministic priority; `applyMasterOutputState` mirrors controller `lastError` including nil on active path; app-tap errors clear on successful tap/start/stop; test covers cross-source clear isolation.
- [x] **F26 — Ignore mute-key repeats** (P3, S) — **DONE**
  - `VolumeKeyPolicy.shouldApply` ignores `.toggleMute` `.repeatKey` while keeping volume repeats; `MediaKeyMonitor` queues only applicable events but still consumes ignored repeats/key-ups; test added.
- [x] **F27 — Custom preset IDs** (P3, S — duplicate of ext §4) — **DONE**
  - `CustomPresetID.make` generates `custom-<uuid>` with collision suffix check independent of slug/time; `saveCustomPreset` uses it; legacy `custom-slug-timestamp` IDs load/select/delete unchanged by exact ID; tests cover UUID collision, distinct random IDs, legacy decode.
- [x] **F28 — Toolchain-aware test script** (P3, S) — **DONE**
  - `Scripts/test.sh` adds CLT `Testing.framework` search paths only when `xcode-select -p` points at `/Library/Developer/CommandLineTools`; Xcode/custom toolchain uses plain `swift test` (verified with stub `xcode-select`/`swift` and real CLT run).
- [x] **F29 — Test coverage & README** (P3, M/L — expanded per ext §3) — **DONE**
  - Added deterministic DSP/HPF noise/response matrix (`DSPResponseTests`): low/mid/high band boost/cut magnitudes, band isolation, standalone HPF attenuation/passband, flat response, bypass+Magic Boost graph parity, silence safety, extreme settings across sample rates; existing U1 layout matrix + engine/state tests retained; README test coverage updated; 113 tests / 16 suites passing.
- [x] **F4 release hardening follow-through** (P3, docs) — **DONE**
  - `docs/RELEASE_HARDENING.md` documents Developer ID hardened signing, notarytool submit/staple, Gatekeeper verification, provenance steps, entitlements audit (no unnecessary entitlements; no library-validation exception), and credential hygiene; README links it; ad-hoc `./build-app.sh` flow unchanged; repo/scripts secret grep clean.

**Phase 4 exit criteria:** lifecycle matrix executed with results recorded (including failures as tasks); media-key lifetime invariant documented/tested; low-priority bugs fixed; `Scripts/test.sh` robust on Xcode + CLT-only installs; full test suite passes; README accurate; final report A–G produced.

---

### 4.5 Dependencies & Grouping

- **Persistence cluster:** `F3` ↔ `F6` ↔ `F27` ↔ `F9` ↔ `F22` ↔ `F13` (load validation). Land `F3`'s decode/versioning foundation before ID/preset migrations and dirty-key writes.
- **HUD cluster:** `F2` + `F14` + `F21` (same files; coordinate edits).
- **Tap reconciliation cluster:** `F5` + `F10` + `F11` (+ `F1` mode transitions).
- **Hardware observation cluster:** `F12` + `F19`.
- **DSP cluster:** `U1` + `U2` + `F17` (all touch `EQProcessor`; land `U1` layout policy before callback optimization).
- **Validation cluster:** `U3` depends on `F1`, `F5`, `F7`, `F10`, `F11`, `F12`, `F18`, `F19`; `F29` runs continuously as tests are added per item, with final sweep at end.
- **Measurement gate:** `U5` baseline informs `F2`, `F10`, `F15`–`F24`; performance acceptance requires data.

---

## 5. Detailed Specs for New & Expanded Items

### 5.1 `U1` — Audio buffer-layout / format validation and channel mapping (P1, M/L)

**Concern:** `EQProcessor.process` special-cases 1 input / 1 output (stereo interleaved) and otherwise pairs input/output buffers by index up to `min(inCount, outCount)` treating each as mono. This is safe from buffer overruns (`min` byte sizes + output zeroing) but does not validate that input/output layouts are compatible. Mismatched layouts (e.g., interleaved stereo in → 2 non-interleaved out, or vice versa), multichannel, unsupported sample formats, or different channel counts can produce wrong channel mapping or silent dropped channels without any signal.

**Required work:**
1. Use Phase 0 format inventory to document supported formats (ASBD: linear PCM float32, mono/stereo, interleaved or non-interleaved as actually produced by Tap + Aggregate configuration, expected buffer counts, sample-rate handling).
2. Validate stream formats before processing/callback (where format is discoverable at setup: e.g., tap/aggregate stream format properties; at minimum validate buffer geometry defensively in `process`). Store the negotiated layout description for the processor.
3. Make channel mapping explicit. Do not assume buffer index equals logical channel when layouts differ. Define behavior for supported layouts and a deliberate fallback for unsupported ones (e.g., safe zero/silence or documented controllable bypass) that never partially processes without a defined output.
4. Ensure every output buffer is initialized/written per fallback policy even on early returns (keep the zero-init behavior for unwritten regions).
5. Validate frame counts and byte sizes before reads/writes; respect sample format width and buffer capacity; handle null `mData`, zero-length buffers, mismatched buffer counts, and offsets.
6. No allocation, blocking, logging, or UI work added inside the render callback.
7. Test matrix (deterministic, no hardware): mono non-interleaved; stereo interleaved; stereo non-interleaved; multichannel if supported; zero frames/empty buffers; missing/mismatched buffers; different in/out buffer counts (both directions); in-place processing if supported; non-zero `inputBufferOffset`; unsupported format/layout; left-only/right-only signals to detect swaps/duplication; verify every output region initialized.

**Acceptance:** supported layouts enumerated and tested; unsupported layouts cannot cause OOB access, undefined output, or silent partial channel processing; mapping documented; existing pass-through/gain/balance/limiter/layout tests still pass; no RT safety regression.

### 5.2 `U2` — Filter setup failure handling (P2, M)

**Concern (verified in `EQProcessor.configure`):** `vDSP_biquad_CreateSetup` returns optional. Current code replaces old setups with possibly-nil new setups, increments allocation count only when non-nil, and unconditionally updates `configuredBandsDB`, `configuredHighPassHz`, `eqEnabled`, `hpfEnabled`; callers then set `appliedDSP = desiredDSP`. A failed allocation can silently drop a band/HPF while UI/engine treats the configuration as applied, and the old valid setup was destroyed.

**Required work:**
1. Trace creation/replacement/locking/destruction. Treat `configure` as successful only if all required new setups were created.
2. On failure (any band L/R or HPF L/R), keep the previously valid filter state usable; destroy only setups replaced successfully; avoid applying half a band/HPF.
3. Do not advance configured/applied state on failure; return a result/status so `AudioTapEngine` (`appliedDSP`) knows the desired configuration is not actually applied (so reconciliation retries later).
4. Log diagnostic outside the RT callback; define bounded retry policy (next config/reconciliation pass, no unbounded loop).
5. Keep old filter state alive until safe to free (existing lock/unlock discipline).
6. Tests with narrow injectable setup-creation seam simulating failure: existing filter retained; partial L/R failure doesn't apply half; failed config not marked applied; later valid update recovers; old resources released exactly once; no blocking in callback.

**Acceptance:** failed setup can never masquerade as success; last valid audio config remains deterministic; recovery works after transient failure; RT safety preserved.

### 5.3 `F3` — Persistence expansion (from external §5)

Merge into the existing `F3` spec:
- Schema versioning + explicit migration for older payloads (and compatibility boundary documentation if any older version unsupported).
- Decode independent records entry-by-entry where practical (one malformed preset/app setting must not destroy all valid ones).
- Preserve original stored payload until migration/recovery succeeds (backup/don't overwrite on failure); note UserDefaults writes are atomic per key, but failure/migration behavior still needs explicit handling and no destructive overwrite.
- Diagnostics: log failure category + schema/version info, never full settings payloads or sensitive user data.
- Validation/clamping ranges from `REVIEW_REPORT` F3 remain required (finite checks, ranges, 10 finite bands, etc.).
- Tests: current schema loads; older schema migrates; missing optional uses intended default; unknown enum handled safely; one malformed preset preserves valid presets; fully invalid payload controlled fallback + diagnostic; failed migration doesn't overwrite original; save→load round-trip; existing custom presets and force-software overrides survive upgrade.

### 5.4 `U3` — CoreAudio lifecycle audit & manual matrix (P2, M)

**Scope:** tap/aggregate/IOProc creation & teardown, global + per-app taps, listener registration, device refresh, sleep/wake, event ordering. Existing cleanup was verified for basic staged failures; this workstream proves the remaining transitions.

**Required work:**
1. Enumerate every state transition and ownership rule: tap OK/aggregate fail; aggregate OK/IOProc fail; start fail; source process exits mid-creation; output device disappears during playback; default output changes during playback; sample-rate/channel configuration change; sleep/wake; rapid start/stop; exit during teardown; app termination during teardown; multiple app taps + global tap simultaneously. (Cross-reference fixes `F1`, `F5`, `F10`, `F11`, `F12`, `F18`, `F19`.)
2. Confirm each CoreAudio resource has clear owner + exactly-once teardown; callbacks cannot access state after destruction; no contradictions in `activeTaps`/`globalTapHandle`/`activeTapCount`.
3. Add test seams around CoreAudio calls (where practical) to test failure ordering/cleanup without hardware; don't claim unit tests prove hardware behavior.
4. Run manual macOS matrix and record results; any failure becomes a new tracked task:

| Scenario | Expected |
|---|---|
| Disconnect current output device | No permanent silence, stale active state, or leaked tap |
| Reconnect output device | Audio recovers or clear actionable error state |
| Change default output device | Routing/volume update consistently |
| Kill target app | Tap + state cleaned up |
| Restart target app | New process discovered and tappable |
| Sleep/wake Mac | Taps/listeners recover or fail visibly and safely |
| Change sample rate | Coefficients/format state refreshed (F5) |
| Rapidly toggle taps | No duplicate resources or stuck lifecycle state |
| Start/stop several taps | Global audio stable; no unexplained mute/crash |
| Revoke/regrant audio permission → Refresh | Software tap retries/recover (F11) |

**Acceptance:** ownership/teardown rules documented; repeated/overlapping lifecycle requests can't leak or leave contradictory state; device/process disappearance explicit; unverified hardware behavior documented as such.

### 5.5 `U4` (event-tap lifetime) and `U5` (profiling metrics)

**U4 — Media-key event-tap lifetime (P3, S):**
- Trace tap creation, enable/disable, invalidate, run-loop source removal, monitor release. Establish ownership of callback context (`Unmanaged.passUnretained(self)`).
- Ensure teardown prevents further callbacks before owner dealloc; `applicationWillTerminate` currently calls `invalidate()` then nils monitor — preserve/verify that order; consider defensive `deinit` teardown or retain-through-tap-lifetime strategy and document invariant.
- Confirm unrelated keyboard/media events pass through unchanged; callback does minimal work; confirm no recursion/double-apply when switching hardware/software volume paths.
- Validation: repeated start/stop, stop while events delivered, dealloc immediately after stop, mode switches, unrelated events unaffected.

**U5 — Profiling gate (P2, M):**
- Metrics to collect (baseline in Phase 0, after in Phase 3): main-thread responsiveness with many audio processes; duration of process discovery/refresh phases; refresh requests vs executions in bursts; CPU idle / one tap / several taps; callback execution time + missed-cycle/deadline behavior (Instruments/CoreAudio diagnostics); UI open vs closed CPU; rapid EQ slider drag CPU/behavior; global tap recreation cost on exclusion change; memory growth across repeated start/stop cycles.
- Every performance task (`F2`, `F10`, `F15`–`F24`) must report before/after numbers or be deferred; no RT-safety regression; correctness is never traded for speed. `F15` Magic Boost curve parity is mandatory regardless of measurements.

### 5.6 `F29` — Expanded test matrix (from external §3 + existing gaps)

**Already covered (verified):**
- `EQResponseTests.matchesMeasuredDSP`: graph vs measured `EQProcessor` response at 40, 120, 1k, 4k, 8k Hz with representative multi-band + HPF config, 48 kHz.
- `EQResponseTests.edgeCasesAndSampleRates`: HPF/band response across 44.1/48/96 kHz (graph math), extremes finite.
- `EQProcessorTests.eqBypassAndMagicBoostMatrix`: 1 kHz band + preamp ± Magic Boost, bypass, gain/balance; limiter and layout parity (stereo interleaved/non-interleaved); concurrent parameter stress checks finite/bounded output.

**Add (deterministic signal tests; use RMS/amplitude, exclude transients, suitable tolerances):**
- Low-band boost, mid-band cut, high-band boost measured through `EQProcessor` (each direction + approximate magnitude).
- Band isolation: sine well outside selected band matches expected Q/design.
- Standalone high-pass via processor: strong attenuation below cutoff, passband preserved; above-cutoff near-unity.
- Flat EQ enabled (all gains 0, preamp 0, HPF off) approximately flat.
- Bypass + Magic Boost matrix (cross-check `F15` graph parity).
- Silence input → no NaN/infinity/unexpected signal; extreme allowed settings + supported sample rates → finite, bounded, stable synthesis.
- Layout matrix from `U1`.
- Engine/state tests: persistence validation/migration/corrupt/legacy; preset IDs + HPF round-trip; overdrive clamp via engine API; input read/write fallback + mute; error clearing; sample-rate restart; PID-reuse liveness; hardware normalization/fallback; listener UID reuse/install retry; refresh-after-permission (seam); side-panel/UI edge cases where testable.
- Update `README.md` coverage wording to match actual tests.

---

## 6. Verification & Reporting

**Automated commands (record exact output):**
- `Scripts/test.sh` (or `swift test` if `F28` not yet applied) after each phase; capture pass/fail counts.
- `./build-app.sh`; `codesign -dv --verbose=4 build/ToneTap.app` shows `runtime` flag; `codesign --verify --deep --strict`.
- Manual smoke matrix: `REVIEW_REPORT.md` §5 ten-point list + `U3` lifecycle matrix table above (deduplicated where overlapping).

**Completion report (required sections):**
- **A. Verified findings:** classification (confirmed/robustness/enhancement/not applicable) per `F1`–`F29`, `U1`–`U5`, with files/symbols and reasoning.
- **B. Changes made:** substantive changes, reasons, compatibility/migration implications.
- **C. Tests:** exact commands, pass/fail counts, anything not run and why. Never claim unexecuted tests passed.
- **D. macOS manual validation still required:** hardware/device scenarios not run; distinguish Mac-generic vs specific-hardware tests.
- **E. Risks and deferred work:** unresolved issues, assumptions, intentionally not changed; perf items dropped/deferred per `U5` measurements.
- **F. Diff summary:** changed files, concise patch summary, migrations introduced.
- **G. Recommended next step:** single highest-value next engineering task based on actual results, not this plan's ordering.

---

## 7. Traceability Index

- Full evidence/remediation for `F1`–`F29`: `docs/REVIEW_REPORT.md` §3 (and checkbox list in `docs/REVIEW_TODO.md`).
- Original external review text: removed after incorporating all workstreams into this plan (external section references remain in §2).
- Raw-ID dedupe map for internal report (`E/P/S/R` → `F#`): `docs/REVIEW_REPORT.md` §7.
- External-to-unified mapping: this file §2.

---

## 8. Progress Log

Update this log after each committed fix so work can resume after an interruption.

| Item | Status | Commit | Notes |
|---|---|---|---|
| Phase 0 baseline | Done | — | 64 tests passing on `42861c1`; docs committed in `c50492e` |
| F1 hardware normalization | Done | `85d1281` | Neutralize hardware once tap active; tests added; 66 tests pass |
| F14 HUD hardening | Done | `0a37644` | CF type-ID checks replace force-casts; safe screen fallback; Control Center path verification; 66 tests pass |
| F2 HUD anchor caching/coalescing | Done | `36db605` | Per-display AX anchor cache + visible-HUD reposition skip + notification invalidation; media-key actions batched per drain; 66 tests pass |
| F4 hardened runtime | Done | `0d72220` | `codesign --options runtime`; verified `flags=0x10002(adhoc,runtime)`; release docs tracked in Phase 4 |
| F13 overdrive clamp | Done | `74fea12` | `AppAudioSettings.enforceVolumeRange()` applied in `updateSettings`, `updateVolume`, and persisted load; test added; 67 tests pass |
| F6 preset/Flat HPF | Done | `ca3ba4c` | `EQPreset.highPassHz` with default 20 for legacy decode; `applyPreset`/`saveCustomPreset`/`resetEQ` include HPF; tests added; 69 tests pass |
| F7 stale side drawer | Done | `9627762` | Reset drawer to `.none` when selected app leaves `runningApps`; fallback close UI; resync side panel frame on content height changes; 69 tests pass |
| F11 retry global tap | Done | `50278ed` | Refresh button retries immediately; polling stays active and retries missing required tap with exponential backoff; policy test updated; 69 tests pass |
| U1 buffer formats/layouts | Done | `f60b742` | Tap ASBD validation before IOProc + runtime layout validation; explicit mono/stereo interleaved/planar mapping; deterministic zero fallback; format inventory doc; layout matrix tests; 74 tests pass |
| U2 filter setup failure | Done | `617359a` | Atomic `configure()` with `ConfigurationResult`; failed allocations leave prior DSP state untouched, partial setups destroyed once, failure logged/returned; engine does not mark `appliedDSP` on failure; factory seam + recovery test; 75 tests pass |
| F5 sample-rate reconciliation | Done | `d92ea11` | Store applied sample rate on tap handles; restart taps when rate changes with unchanged UID/processes; observe nominal sample rate on active app/global tap targets with UID-aware planner; global tap restarts at new rate; tests added; 77 tests pass |
| F3 persistence hardening | Done | `cf5e39e` | Versioned v2 envelopes + v1 migration preserved alongside originals; entry-by-entry decoding, validation/clamps/non-finite drops, custom Decodable defaults; corrupt/unsupported payload backup + diagnostics without payload; schema docs; 7 new persistence tests; 84 tests pass |
| F8 input volume/mute sync | Done | `487374c` | Shared main→element-1 helpers, hardware input mute support with zero-volume fallback, muted-read volume preservation, input switch failure surfaced, input state persisted with legacy defaults; 4 new tests; 88 tests pass |
| F9 ephemeral pid settings | Done | `6549793` | `pid.*` fallback keys excluded from persistence/load and pruned on process exit with meter cleanup; test covers save/load filtering and PID reuse; 89 tests pass |
| F10 live process map | Done | `18436e5` | Fresh objectID→PID map + per-app process PID metadata; resolution rejects mismatched/reused IDs without per-candidate HAL queries; PID-reuse and equality tests; 90 tests pass |
| F12 + F19 listener identity/retry | Done | `03e2712` | Device UID in listener identity; planner tracks desired vs installed, failed add/remove stays pending and retries (poll cadence included); UID reuse + install/removal failure tests; 91 tests pass |
| F18 device refresh empty/failure | Done | `457cb2f` | Zero-size/empty query reconciles empty devices/defaults/observers; query errors log+surface and clear stale state; recovery clears query error; policy tests; 93 tests pass |
| U5 profiling gate | Done (benchmarks + manual list) | `64f6c01` | `ToneTapBench` added (`swift run -c release ToneTapBench`); baseline/after recorded in `docs/PROFILING.md`; runtime/UI CoreAudio metrics require manual macOS validation |
| F15 EQ curve/Magic Boost | Done | `64f6c01` | Magic Boost parity in response/curve + view; Equatable curve child caches recompute; trig hoisted; tests added; bench ~9.1→9.3 µs (noise; caching structural); 94 tests pass |
| F16 per-row meters | Done | `33097e5` | Per-bundleID `MeterRowModel` observables; UI meters observe only their row; publication isolation test added; manual Instruments UI capture pending; 94 tests pass |
| F17 RT hot path | Done | `e7f01ce` | Flat setup/delay/scratch pointers; memset only when unwritten; maxmgv skip + vectorized limiter; parity test; bench bypass -41%, 10-band -3%, overdrive -2%; RT-safety audit; 95 tests pass |
| F20 status item dedupe | Done | `12500b7` | Cached symbol images/font, dropped redundant receive(on:), `StatusItemPresentation` dedupe + test; manual menu-bar CPU capture pending; 96 tests pass |
| F21 lazy HUD | Done | `0ab5742` | HUD created only on first media-key show or software-volume activation; launch-time creation removed; build verified; manual idle-memory capture pending; 96 tests pass |
| F22 persistence efficiency | Done | `1dc450c` | Dirty-domain snapshot tracker; only changed payloads encoded/written; immediate saves cancel debounce (no double write); flush only pending; tests added; 98 tests pass |
| F23 poll allocations/lookups | Done | `9c5ec61` | Structured owner-cache signature, bundle ID fast path before AppKit lookup, precomputed sort flags; tests added; 99 tests pass |
| F24 default-change probing | Done | `54abc2a` | Cached default-flag update without capability re-probe, full-refresh fallback if missing; output/input paths updated; tests added; 100 tests pass |
| U3 lifecycle audit | Automated done; manual pending | `80c4050` | StagedTeardown seam for per-app/global creation cleanup, wake refresh, lifecycle audit doc + manual matrix, 3 lifecycle tests; 103 tests pass; manual matrix marked pending |
| U4 media-key lifetime | Code/doc done; manual pending | `9192b2b` | Defensive idempotent teardown in invalidate + deinit, ownership/lifetime doc with manual media-key checklist; build + 103 tests pass |
| F25 error source isolation | Done | `5943c7a` | `EngineErrorStore` per-source errors, master controller nil clearing mirrored, app tap errors cleared on start/stop; isolation test; 104 tests pass |
| F26 mute-key repeats | Done | `4d567e7` | `VolumeKeyPolicy.shouldApply` ignores toggleMute repeat; monitor still consumes consumed repeats; test; 105 tests pass |
| F27 custom preset IDs | Done | `930e2a8` | UUID-based `CustomPresetID` with collision suffix, engine save uses it, legacy IDs preserved; tests; 106 tests pass |
| F28 toolchain-aware test script | Done | `7d30c1f` | CLT flags only when xcode-select is CLT; verified Xcode-stub path emits plain `test`; real CLT suite 106 tests pass |
| F4 release hardening docs | Done | `fb3d557` | Developer ID signing/notarization/stapling workflow, entitlements audit, reproducible steps, credential hygiene doc; README link; secret grep clean |
| F29 test coverage & README | Done | `925bd49` | DSP/HPF signal matrix (band boost/cut, isolation, standalone HPF, flat, bypass+Magic Boost parity, silence, extreme settings across sample rates); README coverage updated; 113 tests / 16 suites pass |
| Stable local dev signing | Done | `098b909` | Added `Scripts/setup-dev-signing.sh` + automatic stable `ToneTap Local Dev` signing in `build-app.sh` so TCC grants survive rebuilds (ad-hoc fallback retained) |
| Release v1.1.0 / v1.1.1 | Done | `51d429c` / `d486955` | GitHub releases published with fixes; v1.1.1 fixes status item one-step-behind volume display (`df192c1`); 113 tests / 16 suites pass |

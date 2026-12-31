# Profiling Baseline & Gate (U5)

Measurement discipline for Phase 3 (`F15`–`F24`): every performance change
reports before/after numbers. Correctness changes (notably `F15` Magic Boost
response parity) are mandatory regardless of measured impact. Changes that show
no meaningful improvement are kept only when they simplify correctness or are
reverted/deferred.

## Environment

- Host: macOS arm64 (Darwin), Swift 6 release build (`swift run -c release ToneTapBench`).
- Headless CLI environment: no interactive GUI session, no audio hardware
  capture, and no System Audio Recording/Accessibility grants.
- Baseline captured before `F15`–`F24` edits (after Phase 1/2 fixes, commit
  `457cb2f`).

## Command

```bash
swift run -c release ToneTapBench 2000
```

`Sources/ToneTapBench/main.swift` measures deterministic pure/hot paths:
EQ response curve, real-time `EQProcessor.process` (quiet, bypassed, and
overdriven/limiter path), meter quantization, live process-map resolution, and
persistence save+load.

## Baseline (before Phase 3)

| Microbenchmark | Result |
|---|---|
| `EQResponse.responseCurveDB` (73 points) | 9.1 µs/call |
| `EQProcessor.process` 10-band+HPF, 512 frames | 56.0 µs/block (~109 ns/frame) |
| `EQProcessor.process` bypassed, 512 frames | 1.52 µs/block |
| `EQProcessor.process` overdriven/limiter, 512 frames | 57.5 µs/block |
| `MeterLevelQuantizer.activeSegments` 50 apps | 1.43 µs/call |
| `ProcessObjectResolution.resolve` 100 candidates | 5.96 µs/call |
| Persistence save+load, 20 app settings | 463 µs/cycle |

Acceptance thresholds for microbenchmarks: no hot-path regression beyond
measurement noise (~10%) unless traded for a correctness fix, and documented
improvement for optimizations that are accepted. At 48 kHz a 512-frame block is
10.67 ms of audio; the 56 µs block cost is ~0.5% of real-time budget.

## After-item measurements

### F24 — Default-device change device probing

- Structural change: `DefaultDeviceRefreshPolicy` updates `isDefault` flags and
  sorting from the cached device list without re-querying per-device
  capabilities; `handleDefaultOutputChanged`, default input coalescing, and
  `setDefaultInputDevice` use the cache and fall back to full `refreshDevices()`
  only when the new default ID is absent. Flag-preservation and fallback tests
  added; default-change refresh duration capture remains manual.

### F23 — Poll allocations/lookups

- Structural change: owner-cache signature is now a structured
  `ProcessOwnerCacheSignature` equality value instead of interpolated strings;
  CoreAudio-reported `proc.bundleID` is checked against `byBundle` before any
  `NSRunningApplication` lookup; pinned/tapped flags are precomputed once
  before sorting. Signature equality/ambiguity tested; refresh duration with
  many audio processes remains a manual Instruments capture.

### F22 — Persistence write efficiency

- Structural change: `PersistenceSnapshotTracker` compares each domain and
  `persistState()` encodes/writes only dirty domains; successful saves update
  snapshots (failed encodes retry next pass). `DebouncedPersister.flush()`
  writes only when a write is pending and `cancel()` clears pending work.
  Engine immediate saves (`saveCustomPreset`, `deleteCustomPreset`,
  `setForceSoftwareVolume`) cancel the pending debounce before persisting once,
  removing the prior double write. Tracker and debounce behavior are covered by
  deterministic tests; store save+load microbenchmark remains ~456 µs for a
  full 20-app round-trip (unchanged by design).

### F21 — Lazy HUD creation

- `VolumeHUDController` is no longer created in `bindMediaKeys` at launch; it is
  instantiated by `ensureVolumeHUDController()` on the first media-key action or
  when software-volume mode becomes active. Idle launches without software
  volume avoid creating the panel/SwiftUI hosting view. Build verified; idle
  launch memory/CPU capture remains part of manual UI validation.

### F20 — Status item dedupe/caching

- Cached the two menu-bar symbol images and title font; removed redundant
  `receive(on: DispatchQueue.main)` on the `@MainActor` engine pipeline; status
  item updates now compare a `StatusItemPresentation` (symbol/title/muted/
  rounded percent) and skip unchanged updates. Follow-up `df192c1` passes the
  emitted volume/muted values directly because synchronous `@Published` sinks
  read pre-write state. Formatting/dedupe tested; menu-bar CPU capture is part
  of the manual UI validation.

### F17 — Real-time callback hot path

- Changes: flat preallocated setup/delay tables and reusable limiter scratch
  buffers; redundant full-output `memset` skipped when the common path writes
  every output byte; peak via `vDSP_maxmgv` so below-threshold blocks skip the
  limiter loop; over-threshold chunks vectorized with vDSP + `vvtanhf` and a
  sign-restore pass; limiter parity test spans chunk boundaries.
- Benchmarks (`swift run -c release ToneTapBench 2000`):

| Case | Before | After | Change |
|---|---|---|---|
| `EQProcessor.process` 10-band+HPF 512 fr | 56.0 µs | 54.4 µs | ~-3% |
| `EQProcessor.process` bypassed 512 fr | 1.52 µs | 0.89 µs | ~-41% (memset skip) |
| `EQProcessor.process` overdriven 512 fr | 57.5 µs | 56.3 µs | ~-2% |

- RT-safety audit: `process` performs no allocation, no blocking lock (uses
  `trylock`), and no logging; scratch/tables allocated at init. Callback
  timing/missed-cycle validation with Instruments remains in the manual matrix.

### F16 — Per-row meter observables

- Structural change: `MeterLevelsModel` now owns a `MeterRowModel` per bundle ID
  and `AppLevelMeterView` observes only its own row model. A/B row publication
  test verifies that changing one app's segments emits only that row's
  `objectWillChange` (sibling row count unchanged); quantizer microbenchmark
  unchanged (~1.45 µs for 50 apps). Manual Instruments UI-open CPU capture
  remains required per the manual checklist.

### F15 — EQ curve caching + Magic Boost parity

- Correctness: `EQResponse.responseDB`/`responseCurveDB` now include Magic Boost
  in both bypassed and enabled states; `EqCurveCanvas` passes `magicBoost` and
  splits the graph into an `Equatable` child so the curve recomputes only on
  DSP-input/palette/drag/size changes (not on unrelated engine updates).
- Microbenchmark: `EQResponse.responseCurveDB` 73 pts: 9.1 µs before → 9.3 µs
  after (within run-to-run noise; trig hoisting alone is negligible). The
  accepted benefit is avoiding recomputation in SwiftUI body evaluation; the
  trig hoist is retained for clarity with no regression.

## Metrics that require the real macOS app (manual)

These cannot be measured from a headless test runner and must be captured on a
Mac with audio hardware/permissions using Instruments or `sample`/Activity
Monitor; record results in the validation matrix (`docs/LIFECYCLE_VALIDATION.md`):

- Main-thread responsiveness with many audio processes.
- Process discovery/refresh duration; refresh requests vs executions in bursts
  (`F23`/`F24` change these code paths).
- CPU idle / one tap / several taps; UI open vs closed; rapid EQ slider drag
  (`F15`/`F16`/`F17`/`F20`/`F21`).
- Callback execution time and missed-cycle/deadline counters
  (Instruments/CoreAudio diagnostics).
- Global tap recreation cost on exclusion change; memory growth across repeated
  start/stop cycles (`U3`).

For UI/perf items (`F16`, `F20`, `F21`, `F24`), deterministic unit tests assert
the structural behavior (publication counts, caching/lazy creation, probe
counts). Manual Instruments captures remain a required validation step before
release.

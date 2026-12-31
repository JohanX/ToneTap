# ToneTap — DeepSeek Code Review Follow-up and Improvement Plan

**Target repository:** https://github.com/JohanX/ToneTap  
**Target branch:** `main`  
**Review baseline:** Static review performed on 2026-12-31.  
**Purpose:** Use this document as an engineering brief for a local DeepSeek coding session. The goal is to verify the review findings against the current checkout, implement the high-value fixes, and add tests without destabilizing ToneTap's real-time audio path.

---

## Instructions to the coding agent

You are working on ToneTap, a macOS application that uses CoreAudio process taps and real-time DSP to provide per-application audio processing and routing controls.

Treat this document as a **set of hypotheses and engineering priorities, not as unquestionable truth**. The earlier review was a static source review; the application was not built or run as part of that review. The repository may also have changed since the review date.

Before editing anything:

1. Inspect the current `main` checkout and establish the actual repository state. Check `git status`, recent commits, target macOS version, Swift version, build configuration, and test targets.
2. Locate every file and code path mentioned below. Verify that each finding still applies to the current source.
3. Trace the relevant code end-to-end before making a change. Do not fix a symptom without understanding its lifecycle and invariants.
4. Identify any assumptions that cannot be verified without macOS/CoreAudio hardware. Do not pretend static tests prove real-device behavior.
5. Produce a short implementation plan ordered by risk and value. Then implement the work in small, reviewable steps.

### Critical constraints

- **Preserve the existing architecture unless a concrete defect requires changing it.** Do not perform broad refactoring merely for stylistic consistency.
- **Real-time audio callbacks must remain real-time safe.** Do not add blocking locks, waits, dispatch-to-main operations, file I/O, logging with potentially blocking behavior, memory allocation, object creation, or unpredictable work to the render callback.
- Do not introduce third-party dependencies without a compelling, documented reason.
- Preserve existing user settings and custom presets. Any persistence change must be backward-compatible or include a safe migration.
- Do not change audio behavior merely to make a test pass. Tests must reflect the intended DSP behavior.
- Do not silently swallow new failures. Report actionable diagnostics outside the real-time callback.
- Do not claim that a real CoreAudio scenario has been validated unless it was actually run on macOS with the relevant device configuration.
- Avoid unrelated UI redesigns, renaming sprees, and speculative abstractions.

For each finding, classify it as one of:

- **Confirmed bug:** reproducible or logically established from the current source.
- **Robustness risk:** a plausible failure mode that is not proven to occur in supported configurations.
- **Enhancement:** worthwhile quality improvement, not a defect.
- **Not applicable / already fixed:** explain why, with file and symbol references.

If a finding is already fixed in the current branch, do not re-implement it. Add or improve a regression test if appropriate.

---

# 1. Priority overview

Implement in approximately this order, adjusting only when source inspection demonstrates a better dependency order.

| Priority | Work item | Expected impact | Scope |
|---|---|---|---|
| P1 | Validate audio buffer layouts and channel mapping | Prevent incorrect, incomplete, or misrouted audio processing | DSP / audio callback |
| P1 | Add meaningful EQ and high-pass response tests | Verify core audio functionality rather than only pass-through behavior | DSP tests |
| P2 | Make custom preset IDs collision-resistant | Prevent identity collisions and incorrect SwiftUI collection behavior | Presets / persistence |
| P2 | Make persistence versioned and recoverable | Avoid silently losing all settings because one value is malformed or an older schema is encountered | Persistence |
| P2 | Harden filter setup failure handling | Avoid marking a failed filter configuration as applied | DSP configuration |
| P3 | Validate CoreAudio tap lifecycle and device transitions | Prevent orphaned resources, stale state, and audio interruptions | CoreAudio integration |
| P3 | Verify hardware media-key monitor lifetime | Avoid callbacks referencing an object after teardown | Input event lifecycle |
| P4 | Profile process discovery and UI-driven DSP updates | Identify actual performance bottlenecks before optimizing | Performance |
| P4 | Improve release signing and notarization | Improve distribution trust and installation experience | Packaging / release |

Do not attempt all work in one enormous patch. Make separate commits or clearly separated changes, run the relevant tests after each stage, and summarize the resulting diff.

---

# 2. P1 — Audio buffer-layout validation and processing

**Review area:** `Sources/ToneTapCore/Audio/EQProcessor.swift` (verify the current path and file layout; the repository may have changed).

## Concern

The reviewed implementation had a special case for one input buffer and one output buffer, with a general path that paired input and output buffers by index up to the smaller buffer count.

That may be correct for the supported CoreAudio configurations, but it does not by itself establish that input and output layouts are compatible. Potential problem cases include:

- Interleaved versus non-interleaved audio.
- Mono versus stereo.
- Different numbers of input and output buffers.
- Multichannel audio.
- Different channel ordering or channel counts.
- Zero-length or absent buffers.
- Buffer byte sizes that do not match the assumed frame count.
- Format or sample-rate changes after a tap has been created.

Do not assume that every layout is possible for ToneTap's current aggregate-device setup. Inspect the actual AudioStreamBasicDescription and CoreAudio tap configuration to determine the supported layouts.

## Required work

1. Document the audio formats that ToneTap intends to support.
2. Validate the input and output stream descriptions before processing.
3. Make the channel mapping explicit. Do not assume that buffer index always corresponds to the same logical channel.
4. Ensure every output buffer is initialized or copied/processed according to a well-defined fallback policy.
5. Handle unsupported layouts explicitly. Prefer a safe bypass or controlled failure over partially processing a stream without informing the rest of the system.
6. Validate frame counts and byte sizes before reading or writing sample data.
7. Ensure all pointer arithmetic respects the actual sample format and buffer capacity.
8. Confirm the implementation does not allocate or block in the render callback.

## Tests to add

At minimum, add deterministic tests for every layout supported by the processor:

- Mono, non-interleaved.
- Stereo, interleaved.
- Stereo, non-interleaved.
- Multichannel, if supported.
- Zero frames / empty buffers.
- Missing or mismatched buffers.
- Different input/output buffer counts.
- In-place processing, if supported.
- Non-zero frame offsets, if the API path supports them.
- Unsupported sample format or layout.

Tests should verify both sample values and that every output region is initialized. Include left-only and right-only signals to detect channel swaps or duplication.

## Acceptance criteria

- Supported layouts are explicitly enumerated and tested.
- Unsupported layouts cannot cause out-of-bounds access, undefined output, or silent partial channel processing.
- Output-channel mapping is deliberate and documented.
- No blocking synchronization, allocation, or UI work has been introduced into the render callback.
- Existing pass-through, gain, balance, and limiter tests still pass.

---

# 3. P1 — Add actual EQ and high-pass DSP response tests

**Review area:** `EQProcessor.swift` and the existing `EQProcessorTests` test target.

## Concern

The reviewed test suite covered basic pass-through, gain clamping, stereo balance, limiter behavior, and gain while bypassed. It did not adequately establish that the actual EQ bands and high-pass filter produce the intended frequency response.

A DSP unit test that checks only that audio remains nonzero is not sufficient to validate an equalizer.

## Required work

Add signal-based tests using generated sine waves or another deterministic test signal. Measure the input and output amplitudes after allowing filter transients to settle.

Suggested cases:

| Test | Signal / setting | Expected result |
|---|---|---|
| Low-band boost | Sine near the low-band center frequency; positive low-band gain | Output amplitude increases |
| Mid-band cut | Sine near the mid-band center frequency; negative mid-band gain | Output amplitude decreases |
| High-band boost | Sine near the high-band center frequency; positive high-band gain | Output amplitude increases |
| Band isolation | Sine well outside a band's effective range | Response is consistent with the filter's Q and design |
| High-pass attenuation | Low-frequency sine below cutoff | Strong attenuation |
| High-pass passband | Sine sufficiently above cutoff | Mostly preserved, within the expected response |
| Flat EQ | EQ enabled with all gains at zero | Approximately flat response |
| Bypass | EQ bypassed | Output follows the documented bypass behavior |
| Silence | Zero input | No NaN, infinity, or unexpected signal |
| Stability | Extreme allowed settings and supported sample rates | Finite, bounded output; no unstable coefficients |

## Measurement guidance

- Use a deterministic sample rate and sample count.
- Exclude initial filter transients from amplitude measurement.
- Use RMS or a suitable single-frequency amplitude estimator, not a single arbitrary sample.
- Use tolerances appropriate to the filter design and numerical precision.
- Avoid brittle tests that depend on exact floating-point equality.
- Test all supported sample rates, or at least representative minimum, nominal, and maximum rates.
- Test coefficient updates while processing only through a safe test harness; do not make unsupported assumptions about concurrent CoreAudio callback behavior.

## Acceptance criteria

- Tests prove the direction and approximate magnitude of EQ and high-pass behavior.
- Flat response and bypass behavior are explicitly covered.
- No NaN or infinity is produced for valid settings and silence.
- Tests are deterministic and do not rely on audio hardware.
- Test names clearly describe the expected DSP behavior.

---

# 4. P2 — Collision-resistant custom preset identifiers

**Review area:** `AudioTapEngine+Settings.swift` and preset model definitions.

## Concern

The reviewed custom preset ID generation appeared to use a normalized name slug plus a Unix timestamp with second-level resolution. Two different names can normalize to the same slug, and two saves can occur within the same second. That can result in duplicate IDs.

Duplicate identity can cause incorrect behavior in SwiftUI `ForEach` / `Identifiable` collections, selection, editing, and deletion.

## Required work

1. Inspect the current preset model and all code that depends on preset IDs.
2. Use a collision-resistant immutable identifier, preferably a UUID, for new custom presets.
3. Keep the display name and any normalized slug separate from identity.
4. Preserve built-in preset identifiers and existing saved custom preset IDs where practical.
5. If IDs need migration, ensure selection and references to existing presets do not break.
6. Check whether import/export or preset equality semantics depend on the ID format.

## Tests to add

- Two different preset names that normalize to the same slug receive distinct IDs.
- Two presets saved in the same second receive distinct IDs.
- Case-insensitive duplicate-name policy still works as intended.
- Rename, edit, delete, and select operations target the correct preset.
- Existing saved preset data still loads.

## Acceptance criteria

- New custom preset IDs are collision-resistant and independent of display names.
- Existing presets are not unexpectedly discarded or duplicated during migration.
- SwiftUI identity is stable across app launches.
- Tests demonstrate the collision scenarios no longer occur.

---

# 5. P2 — Versioned and recoverable persistence

**Review area:** `AudioTapEngine+Persistence.swift` and persisted model types.

## Concern

The reviewed persistence path used `try?` in several decoding operations. This can hide why decoding failed and may result in an entire settings object or collection being discarded when one item is malformed or the schema changes.

A settings app should degrade gracefully when a saved file contains an old schema, an unknown enum case, a missing field, or one corrupted custom preset.

## Required work

1. Inventory all persisted values and identify the authoritative storage location for each.
2. Add an explicit schema version if one does not already exist.
3. Define migration behavior for older versions.
4. Use safe defaults only where they are semantically correct. Do not silently convert arbitrary invalid values into misleading settings.
5. For collections of independent records, consider recovering valid records individually when one record fails to decode.
6. Preserve the original stored payload until a migration or recovery has succeeded.
7. Record actionable diagnostics outside the real-time audio path.
8. Avoid logging private or unnecessary user data. Log the category of failure and relevant schema/version information, not entire settings payloads.
9. Ensure persistence writes are atomic or use the platform's appropriate safe-write mechanism.
10. Check what happens when the app is terminated during a write.

## Tests to add

- Current schema loads.
- Older supported schema migrates correctly.
- Missing optional field uses the intended default.
- Unknown enum value is handled safely.
- One malformed custom preset does not unnecessarily destroy all valid presets, if independent recovery is implemented.
- Entirely invalid payload produces a controlled fallback and diagnostic.
- Failed migration does not overwrite the original data.
- Save followed by load preserves all supported settings.
- Existing custom presets and software-volume overrides survive the upgrade.

## Acceptance criteria

- Schema/version behavior is explicit.
- Decoding failures are observable during development and diagnosable in production without exposing sensitive data.
- Valid settings are preserved when an unrelated preset is malformed, wherever practical.
- Older data remains supported through migration or a clearly documented compatibility boundary.
- Persistence failure cannot silently overwrite recoverable user data.

---

# 6. P2 — Filter setup failure handling

**Review area:** DSP filter configuration and the code that updates/replaces filter state.

## Concern

The reviewed code could encounter filter setup creation failure, but the failure path did not appear to be made sufficiently visible or reliably retried. Verify the current implementation before changing it.

The engine must not treat a failed filter setup as successfully applied. Otherwise the UI may show one configuration while the audio continues using an older or incomplete configuration.

## Required work

1. Trace filter creation, replacement, locking, and destruction.
2. Determine how a failed filter setup is represented in processor state.
3. Ensure the previously valid filter remains usable if a replacement cannot be created.
4. Ensure the desired and applied configurations cannot become falsely identical after failure.
5. Provide a diagnostic outside the real-time callback.
6. Define a retry policy that does not cause an unbounded retry loop.
7. Keep old filter state alive until it is safe to destroy it.

## Tests to add

Use dependency injection or a narrow test seam to simulate filter allocation/setup failure if feasible. Verify:

- Existing working filter is retained after failed replacement.
- Failed configuration is not marked as successfully applied.
- A later valid update can recover.
- Failure reporting does not block the render callback.
- Old filter resources are released exactly once and only when safe.

## Acceptance criteria

- A failed filter setup cannot silently masquerade as success.
- The last valid audio configuration remains safe and deterministic.
- Recovery is possible after a transient failure.
- No real-time safety regressions are introduced.

---

# 7. P3 — CoreAudio tap lifecycle and device-transition validation

**Review area:** `AudioTapEngine` tap startup/shutdown, process taps, aggregate-device creation, IOProc lifecycle, device refresh, and volume-control coordination.

## Concern

The reviewed lifecycle code had staged cleanup for several failure paths, which is good. However, static inspection cannot establish behavior across actual device removal, sleep/wake, process termination, and concurrent lifecycle events.

## Required investigation

Trace every state transition, including:

- Tap creation succeeds, aggregate-device creation fails.
- Aggregate-device creation succeeds, IOProc creation fails.
- IOProc starts but the source process exits.
- Source process exits while tap creation is still in progress.
- Output device disappears during playback.
- Default device changes during playback.
- Device sample rate or channel configuration changes.
- App sleeps and wakes.
- Repeated start/stop requests arrive quickly.
- App terminates during teardown.
- Multiple per-process taps and the global tap are active together.

Confirm the ownership and destruction rules for every CoreAudio object. Confirm that asynchronous callbacks cannot access state after it has been destroyed.

## Testing approach

Add test seams around CoreAudio calls where practical so failure ordering and cleanup can be tested without hardware. For actual integration tests, create a manual macOS test checklist and run it on real devices.

## Manual macOS test matrix

| Scenario | Expected behavior |
|---|---|
| Disconnect current output device | No permanent silence, stale active state, or leaked tap |
| Reconnect output device | Audio recovers or the app reports a clear actionable state |
| Change default output device | Routing and volume state update consistently |
| Kill target application | Its tap and associated state are cleaned up |
| Restart target application | New process instance is discovered and can be tapped |
| Sleep and wake Mac | Taps/listeners recover or fail visibly and safely |
| Change sample rate | Coefficients and format-dependent state are refreshed correctly |
| Rapidly toggle taps | No duplicate resources or permanently stuck lifecycle state |
| Start/stop several taps | Global audio remains stable; no unexplained mute or crash |

## Acceptance criteria

- Each allocated CoreAudio resource has a clear owner and exactly-once teardown path.
- Repeated and overlapping lifecycle requests cannot leak resources or leave contradictory state.
- Device/process disappearance is handled explicitly.
- Any unverified hardware-dependent behavior is documented as such; do not mark it as passed based only on unit tests.

---

# 8. P3 — Media-key event-tap lifetime

**Review area:** `MediaKeyMonitor` and its start/stop/deinit lifecycle.

## Concern

The reviewed callback used `Unmanaged.passUnretained(self)`. This can be safe when the monitor is guaranteed to remain alive until the event tap is invalidated and no further callback can occur. Verify that guarantee rather than assuming it.

## Required work

1. Trace creation, enabling, disabling, invalidation, and release of the event tap and run-loop source.
2. Establish the exact ownership relationship between the monitor and callback context.
3. Ensure teardown prevents further callback execution before the owning object can be deallocated.
4. Ensure unrelated keyboard events are passed through unchanged.
5. Confirm the callback does minimal work and does not perform blocking UI operations.
6. Consider whether volume key handling can recurse or double-apply volume changes when software and hardware volume paths switch.

## Tests / validation

- Start and stop monitor repeatedly.
- Stop monitor while volume events are being delivered.
- Deallocate owner immediately after stop.
- Confirm unrelated media and keyboard events are unaffected.
- Rapidly switch between hardware and software volume control modes.

## Acceptance criteria

- Callback context lifetime is provably safe.
- Teardown is deterministic and idempotent.
- Unrelated events continue to pass through.

---

# 9. P4 — Performance profiling (measure before optimizing)

**Review areas:** main-actor process discovery, refresh coalescing, process metadata caching, EQ slider updates, filter configuration, meter updates, global tap recreation.

The earlier review found several sensible optimizations already in place. Do not replace them with speculative concurrency or abstraction changes.

## Measurements to collect on macOS

1. Main-thread responsiveness while many audio processes are running.
2. Duration of process discovery and each refresh phase.
3. Number of refresh requests versus actual refresh executions during event bursts.
4. CPU usage with no audio, one active tap, and several active taps.
5. Audio callback execution time and deadline/missed-cycle behavior, using suitable Instruments/CoreAudio diagnostics.
6. CPU usage while the EQ UI is open versus closed.
7. CPU usage and audible behavior while rapidly dragging EQ sliders.
8. Cost and audible impact of global tap recreation when exclusion settings change.
9. Memory growth during repeated app/process/device start-stop cycles.

## Potential improvements, only if measurements justify them

- Move expensive process discovery snapshots off the main actor while publishing UI state changes on the main actor.
- Coalesce high-frequency EQ configuration updates without making controls feel laggy.
- Cache process metadata with explicit invalidation rules.
- Reduce unnecessary UI model churn during refreshes.
- Improve tap replacement to reduce audible discontinuities, if CoreAudio lifecycle constraints permit.

## Acceptance criteria

- Include before/after measurements for any performance optimization.
- No regression in audio callback safety.
- UI responsiveness improves or remains unchanged.
- No optimization is accepted solely because it looks cleaner in code.

---

# 10. P4 — Packaging and release hardening

**Review area:** build and packaging scripts, entitlements, Info.plist, signing configuration, README release instructions.

The reviewed packaging flow used ad-hoc signing. That is reasonable for local development, but broader distribution should use a stable Developer ID identity and notarization.

## Required investigation

- Verify current signing and entitlements.
- Confirm only necessary entitlements are requested.
- Verify audio capture permission messaging is accurate and understandable.
- Ensure release artifacts are reproducible.
- Ensure the app bundle is signed consistently, including nested code where applicable.
- Document the notarization and stapling workflow if the project is distributed outside local development.

Do not introduce a fake signing identity, hard-code secrets, or put developer credentials in scripts or repository files.

## Acceptance criteria

- Development builds remain easy to produce.
- Release signing is documented and reproducible by the maintainer.
- No credentials or private certificates are committed.
- Entitlements are minimal and justified.

---

# 11. Cross-cutting code-quality expectations

As you touch the code, apply these principles without turning the task into a general rewrite:

- Prefer explicit state transitions over loosely coupled booleans when lifecycle correctness depends on state.
- Keep real-time DSP code small, predictable, and easy to audit.
- Use clear names for desired state versus successfully applied state.
- Make ownership and lifetime of CoreAudio resources explicit.
- Avoid `try?` where an error needs to be diagnosed or where fallback behavior changes user-visible state.
- Keep logging out of the render callback.
- Validate external and persisted values at their boundary.
- Prefer immutable snapshots when transferring state between concurrency domains.
- Avoid unnecessary `@unchecked Sendable`; where it is required, document and enforce the synchronization invariant.
- Avoid force unwraps and unchecked pointer assumptions in code reachable from audio callbacks.
- Keep tests close to the behavior they verify, but do not expose production internals solely to satisfy tests unless a small test seam is justified.
- Do not add comments that merely restate the code. Document assumptions, ownership, real-time constraints, and non-obvious invariants.

---

# 12. Required final report from the coding agent

When the implementation pass is complete, produce a report with these sections:

## A. Verified findings

For each item in this document, state:

- Confirmed bug, robustness risk, enhancement, or not applicable/already fixed.
- Relevant files and symbols.
- Why the conclusion was reached.

## B. Changes made

List each substantive change, the reason for it, and any compatibility implications.

## C. Tests

For each test command, report:

- Exact command.
- Whether it ran successfully.
- Number of tests passed/failed, if available.
- Any tests that could not run and why.

Do not state that tests passed if the command was not executed.

## D. macOS manual validation still required

List the hardware/device scenarios that remain untested. Distinguish tests that can be performed on a Mac from tests that require particular audio hardware.

## E. Risks and deferred work

List unresolved issues, assumptions, and changes intentionally not made.

## F. Diff summary

Include changed files, a concise summary of the patch, and any migrations introduced.

## G. Recommended next step

Recommend the single highest-value next engineering task based on the actual results, not automatically based on this document's original ordering.

---

# 13. Suggested execution strategy

Use this sequence unless repository inspection reveals dependencies that require a different order:

1. **Reconnaissance:** inspect branch, build, targets, files, and existing tests. Report which review findings still apply.
2. **DSP tests first:** add frequency-response tests and buffer-layout tests before changing implementation, where feasible. This establishes current behavior and exposes actual defects.
3. **Fix buffer handling:** implement explicit format validation and channel mapping; run all DSP tests.
4. **Preset identity:** implement UUID identity and compatibility tests.
5. **Persistence:** implement versioning/recovery and migration tests. Preserve existing user data.
6. **Filter failure behavior:** add controlled failure tests and verify safe replacement semantics.
7. **Lifecycle hardening:** add test seams for CoreAudio resource ownership and event callback lifetime; document manual tests that cannot run locally.
8. **Profile:** measure before making concurrency or performance changes.
9. **Release review:** inspect signing and packaging without introducing secrets.
10. **Final report:** provide exact evidence and a clear separation between automated and manual validation.

**Do not try to complete every item by making broad speculative changes. Correctness, audio safety, and preservation of existing user data take precedence over the number of tasks completed.**

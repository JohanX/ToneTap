# Media-Key Event-Tap Lifetime Audit (U4)

Scope: `Sources/ToneTap/App/MediaKeyMonitor.swift` and its owner in
`ToneTapAppDelegate`.

## Ownership and callback context

- `MediaKeyMonitor` creates a `CGEvent` tap with
  `CGEvent.tapCreate(... callback: Self.eventTapCallback, userInfo:
  Unmanaged.passUnretained(self).toOpaque())`.
- The unretained context is safe only while the monitor outlives the tap.
  `ToneTapAppDelegate` owns `mediaKeyMonitor` for the app lifetime and calls
  `mediaKeyMonitor?.invalidate()` before nil-ing it in
  `applicationWillTerminate`.
- Defensive `deinit` now calls `teardownTapResources()` so a monitor dropped
  without explicit `invalidate()` still disables and removes its tap before
  memory is released. `invalidate()` is idempotent and cancels permission retry.
- Tap creation stores `tap`/`runLoopSource` in locked state after adding the
  source and enabling the tap on the main run loop; callbacks are delivered on
  the same main run loop and all lifecycle mutations are `@MainActor`.

## Teardown order

`teardownTapResources()`:

1. Under `lock`, clears `tap`, `runLoopSource`, pending action batch, and
   `drainScheduled` so repeated invalidate/deinit calls cannot double-release.
2. Disables the tap (`CGEvent.tapEnable(false)`) to stop delivery.
3. Removes the source from `CFRunLoopGetMain()` (`.commonModes`).
4. Invalidates the `CFMachPort`.

This order ensures no further callback can run after teardown returns and the
unretained `self` context cannot be dereferenced post-deallocation.

## Event behavior

- Non-system-defined events return `Unmanaged.passUnretained(event)` unchanged.
- System-defined events whose subtype is not the volume aux-control subtype
  (brightness, playback, etc.) pass through unchanged.
- Volume events are consumed on both key-down and key-up only while
  `intercepting` is true, preventing macOS's own OSD/hardware mutation from
  double-applying alongside ToneTap software volume.
- Callback work is minimal: parse event fields, append action under a short
  lock, schedule one main-actor drain per batch. No UI or audio work runs in the
  callback.
- Switching hardware/software volume paths toggles `intercepting` and enables/
  disables the tap via `setIntercepting`; when disabled, events pass through to
  macOS and ToneTap's engine handler is not called. When enabled, each physical
  event is queued once and applied once per drained batch (`F2` coalescing).

## Validation performed here

- Automated: `VolumeKeyControlTests` covers parsing of volume up/down/mute
  down/up/repeat phases, ignoring brightness/playback/unknown phases, and
  engine state transitions (clamped stepping, unmute, mute toggle).
- Build: `swift build` compiles `MediaKeyMonitor` with the new deinit teardown.
- Headless environment cannot synthesize hardware media keys or grant
  Accessibility permission, so the following remain **Pending manual macOS
  validation**:
  - Repeated `setIntercepting(true/false)` cycles and tap re-enable after
    `tapDisabledByTimeout`/`tapDisabledByUserInput`.
  - Stop (`invalidate`) while key events are being delivered; deallocate monitor
    immediately after invalidate; confirm no callbacks/dangling userInfo.
  - Switching between hardware-volume and software-volume modes: media keys
    pass through in hardware mode and apply once (no double HUD/volume change)
    in software mode.
  - Unrelated keyboard/media events (brightness, play/pause, fast-forward) pass
    through unchanged while intercepting.
  - Permission revocation while running and re-grant via Retry/Accessibility
    prompt.

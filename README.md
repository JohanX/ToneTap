# ToneTap

A native Swift 6 menu bar audio controller for **macOS 26+**, built as a SoundSource-style replacement with no kernel extensions. ToneTap uses CoreAudio Process Taps to provide per-application volume, output routing, a 10-band equalizer with custom presets, global L/R balance, and software-volume control for external USB interfaces that do not expose native macOS volume controls (such as the **M-Audio AIR 192|4** and **Focusrite Scarlett 2i2**).

## Features

- **Menu bar app with floating panels**: Native `NSStatusItem` with two independent borderless `NSPanel` windows — a compact main card and a side panel for per-app settings, audio interfaces, and system controls.
- **Live app & device discovery**: Discovers running applications via `NSWorkspace` and CoreAudio's process object list, resolves helper/sub-process audio streams back to their owning app, and detects connected CoreAudio input/output devices automatically.
- **Per-app routing & 10-band EQ**: Click any app to set output routing, volume, mute, overdrive (up to 400%), Magic Boost, stereo pan, high-pass filter, and a 10-band EQ (`32 Hz`–`16 kHz`) with a draggable frequency-response curve and built-in or custom presets.
- **System audio controls**: System output volume, mute, input selection, and global L/R balance straight from the main popover.
- **External USB interface support**: Automatically detects interfaces without hardware volume support and uses software attenuation instead, with a per-device override in the **Interfaces** panel. When software volume is active, the MacBook volume up/down/mute keys control ToneTap's master volume (requires Accessibility permission), with a native-style on-screen volume HUD that follows the macOS 26 and macOS 27 designs.
- **Themes**: Dark, Light, and System appearance, with live updates when macOS appearance changes.
- **Persistence**: App settings, custom presets, software-volume overrides, master state, and theme are stored in `UserDefaults`.

## Screenshots

Captured from the running macOS app.

| Dark | Light |
| --- | --- |
| ![Main popover in dark mode](docs/screenshots/main-dark.jpg) | ![Main popover in light mode](docs/screenshots/main-light.jpg) |
| ![Per-app routing and 10-band EQ in dark mode](docs/screenshots/app-eq-dark.jpg) | ![Per-app routing and 10-band EQ in light mode](docs/screenshots/app-eq-light.jpg) |

![Cycling through the built-in EQ presets](docs/screenshots/eq-presets.gif)

| Interfaces | System |
| --- | --- |
| ![Interfaces panel](docs/screenshots/interfaces-dark.jpg) | ![System panel](docs/screenshots/system-dark.jpg) |

## Requirements

- macOS 26.0 or later (Apple Silicon)
- Swift 6 toolchain (Command Line Tools or Xcode)
- **System Audio Recording** permission when prompted

## Build & Run

```bash
./build-app.sh
open build/ToneTap.app
```

`build-app.sh` builds the release binary, assembles `build/ToneTap.app` from `Packaging/Info.plist`, and signs the bundle with the hardened runtime. Grant **System Audio Recording** permission on first use.

To keep macOS Accessibility/System Audio Recording permissions from going stale after each rebuild, create the local development signing certificate once (stored in your login keychain):

```bash
./Scripts/setup-dev-signing.sh
./build-app.sh
```

`build-app.sh` automatically signs with the stable `ToneTap Local Dev` identity when present, and falls back to ad-hoc signing otherwise (ad-hoc rebuilds change cdhash and may require re-granting permissions). If you download a release build from GitHub, Gatekeeper may require right-clicking the app and choosing **Open** the first time. For Developer ID signing, notarization, and the entitlements audit, see [`docs/RELEASE_HARDENING.md`](docs/RELEASE_HARDENING.md).

## Tests

```bash
./Scripts/test.sh
```

The deterministic Swift Testing suite (113 tests across 16 suites) covers built-in and custom preset IDs/HPF round-trips, settings models and delta classification, schema-versioned persistence migration/validation/corruption recovery, debounced dirty-domain persistence, real-time EQ/HPF/gain/balance/vectorized limiter and buffer-layout behavior (interleaved, planar, mono/stereo/multichannel, offsets, unsupported layouts), EQ frequency-response graph parity including Magic Boost, device/process reconciliation and PID-reuse rejection, sample-rate and listener lifecycle policies, hardware/software output normalization, input volume/mute synchronization, engine error isolation, meter row publication isolation, and media-key policy. Hardware/CoreAudio lifecycle scenarios that require real devices or permissions are tracked in [`docs/LIFECYCLE_VALIDATION.md`](docs/LIFECYCLE_VALIDATION.md), and performance measurements are recorded in [`docs/PROFILING.md`](docs/PROFILING.md).

`Scripts/test.sh` adds the CLT `Testing.framework` search paths only when `xcode-select -p` points at a Command Line Tools-only installation; Xcode and custom toolchains use the active toolchain directly.

## Project Structure

```text
ToneTap/
├── Package.swift
├── Sources/
│   ├── ToneTapCore/                    # Testable models, presets, audio engine, DSP
│   │   ├── Models/
│   │   ├── Audio/
│   │   │   ├── AudioTapEngine.swift
│   │   │   ├── AudioTapEngine+Discovery.swift
│   │   │   ├── AudioTapEngine+Volume.swift
│   │   │   ├── AudioTapEngine+Settings.swift
│   │   │   ├── AudioTapEngine+Taps.swift
│   │   │   ├── AudioTapEngine+Listeners.swift
│   │   │   ├── AudioTapEngine+Persistence.swift
│   │   │   └── EQProcessor.swift
│   │   └── BuiltInPresets.swift
│   └── ToneTap/                        # Thin AppKit/SwiftUI executable
│       ├── ToneTapApp.swift
│       ├── App/
│       └── UI/
│           └── Controls/
├── Tests/ToneTapCoreTests/
├── docs/screenshots/                   # README screenshots captured from the app
├── Packaging/Info.plist
├── Scripts/test.sh
└── build-app.sh
```

## Architecture

- **`ToneTapCore`** is a library target containing all audio engine logic, CoreAudio process tap lifecycle, device discovery/attribution, CoreAudio property helpers, EQ/DSP processing, persistence, and data models. It has no SwiftUI/AppKit UI code, so it can be tested directly with `swift test` via `Scripts/test.sh`.
- **`ToneTap`** is the executable target: app entry point, status item/panel delegate, SwiftUI views, and reusable native controls.
- **`EQProcessor`** is real-time safe: it uses an `os_unfair_lock` try-lock around coefficient/gain state, inline vDSP biquad filtering, soft limiting, and lock-free peak metering.

## License

MIT — see [LICENSE](LICENSE).

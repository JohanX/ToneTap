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

`build-app.sh` builds the release binary, assembles `build/ToneTap.app` from `Packaging/Info.plist`, and ad-hoc signs the bundle. Grant **System Audio Recording** permission on first use.

Because the app is ad-hoc signed, macOS may ask for permission again after rebuilding. If you download a release build from GitHub, Gatekeeper may require right-clicking the app and choosing **Open** the first time. For Developer ID signing, notarization, and the entitlements audit, see [`docs/RELEASE_HARDENING.md`](docs/RELEASE_HARDENING.md).

## Tests

```bash
./Scripts/test.sh
```

The suite uses Swift Testing and covers built-in presets, settings persistence/codability, and real-time EQ/gain/balance/limiter processing. On Command Line Tools-only installations, `Scripts/test.sh` adds the CLT framework search paths that Swift Testing needs.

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

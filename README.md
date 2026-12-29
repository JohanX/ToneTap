# ToneTap

A compact menu bar audio controller designed as a SoundSource-style replacement for **macOS 26+ & 27+**. ToneTap provides per-application volume, output routing, a 10-band equalizer with custom presets, global L/R balance, and software-volume control for external USB audio interfaces that do not expose native macOS volume controls (such as the **M-Audio AIR 192|4** and **Focusrite Scarlett 2i2**).

This repository contains two parts:

1. **Interactive Web Menu Bar App** — A compact React + TypeScript + Web Audio interface for previewing layouts, auditioning EQ curves and stereo balance live in the browser, managing virtual buses, and persisting settings in `localStorage`.
2. **Exportable macOS 26+ & 27+ Swift 6 App** — Generated from the **macOS 26+** drawer, targeting CoreAudio Process Taps (`AudioHardwareCreateProcessTap`) with **automatic live discovery of running apps and connected audio devices**, so you can compile and run native system-wide audio control on a Mac.

> **Important:** A web browser cannot intercept system-wide macOS audio or create native `.dmg` installers. In the browser, ToneTap simulates routing, EQ, overdrive, and software attenuation using the Web Audio API with sample apps. To control your real running macOS apps and external USB interfaces system-wide, export the Swift 6 package from the **macOS 26+** panel and run `bash build-app.sh` on a Mac running macOS 26+ or 27+.

---

## Features

### Compact Menu Bar Interface
- **Streamlined popover** anchored under the top-right macOS-style menu bar, with progressive expansion only when you open app details, interfaces, or the Swift exporter.
- **Light & Dark appearance** toggle with matched contrast across controls, faders, meters, and EQ curves.
- **Keyboard & focus friendly** controls with tabular numeric readouts (`dB`, `%`, `kHz`, balance).

### System Audio & External USB Interface Support
- **System Output volume, mute, and device switcher** right at the top of the popover.
- **Global L/R stereo balance slider** with center detent tick, numeric readout (`Center`, `L X%`, `R X%`), click-to-center reset, and double-click centering.
- **Software volume fallback for external soundcards**: class-compliant USB audio interfaces like the **M-Audio AIR 192|4** (`192 kHz · 24-bit`) and **Focusrite Scarlett 2i2** do not expose `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` in macOS. ToneTap automatically detects/marks them for software attenuation (`Software volume active`) and lets you toggle software volume override for any interface in the **Interfaces** panel.
- **Expandable Input & FX controls** for microphone input selection/gain and macOS Sound Effects volume/mute.

### Per-Application Routing & 10-Band Equalizer
Clicking any application in the list opens its unified side panel containing both **Routing** and **10-Band Equalizer**:
- **Output routing dropdown** — Route each app to *System Default* or any connected hardware interface or virtual bus, showing transport type and whether the target uses `Hardware` or `Software Vol`.
- **Per-app signal options** — Overdrive boost (up to 400%), Magic Boost, Solo, Mute, Pin to top, live Web Audio **Listen** audition, and Remove.
- **Interactive 10-band EQ curve** — Drag nodes directly on the frequency response curve or use the 10 vertical sliders (`32 Hz` – `16 kHz`) plus **Preamp** (`-12 dB` to `+12 dB`), **Flat** reset, and **EQ On / Bypass** toggle.
- **Streamlined preset dropdown** — Grouped into **Custom Presets** and **Built-in Presets** (*Flat*, *Studio Reference*, *Bass Boost*, *Vocal Clarity*, *Podcast Voice*, *Late Night*, *Acoustic*, *Electronic*, *Classical*, *Treble Sparkle*), with automatic **Custom (Modified)** status when you tweak a curve.
- **Save & delete custom presets** — Save your current curve under a custom name and delete selected custom presets directly next to the dropdown.
- **High-Pass Filter & App Pan** — Per-app rolloff (`Off` / `20–240 Hz`) and independent stereo panning.

### Audio Interfaces & Virtual Buses
- View and configure connected output devices with sample rate selectors up to **`192 kHz`**.
- Toggle **Software volume override** per device and set the default system output.
- Create custom **Virtual Output Buses** (e.g., `Stream Mix 2ch` / multi-channel).

### macOS 26+ & 27+ Swift 6 Package Exporter
Inside the **macOS 26+** drawer, you can inspect, copy, download individual files, or download a bootstrap shell script (`create-tonetap-macos.sh`) that generates a complete Swift Package Manager project pre-populated with your EQ presets:
- `Package.swift` — Targets `.macOS("26.0")` (compatible with macOS 26 and 27+).
- `Sources/ToneTap/AudioTapEngine.swift` — Live discovery of **real running apps** (`NSWorkspace` + `kAudioHardwarePropertyProcessObjectList`) and **real connected CoreAudio output devices** (`kAudioHardwarePropertyDevices`), with per-app Process Taps, `deviceSupportsHardwareVolume(_:)`, `setMasterVolume(...)`, `setMasterBalance(_:)`, and `startGlobalSoftwareVolumeTap(...)` (excluding ToneTap's own PID to prevent feedback).
- `Sources/ToneTap/EQProcessor.swift` — Real-time safe 10-band biquad EQ, High-Pass Filter, preamp, and stereo balance gain processing supporting both interleaved and non-interleaved stereo buffers.
- `Sources/ToneTap/ToneTapApp.swift` — Native SwiftUI menu bar app showing real app icons, system output volume, global L/R balance, and expandable per-app Routing & 10-band EQ dropdowns.
- `Info.plist` & `build-app.sh` — Packages and ad-hoc signs `ToneTap.app` with `NSAudioCaptureUsageDescription` so macOS grants System Audio Recording permission.
- `README.md` — Native macOS build instructions.

---

## Project Structure

```text
src/
├── audio/
│   └── webAudioEngine.ts      # Live Web Audio audition graph (EQ, HPF, pan, master volume & balance)
├── components/
│   ├── SoundSourcePopover.tsx # Main compact menu bar popover + unified per-app/interfaces/macOS panels
│   ├── MenuBar.tsx            # Top macOS-style menu bar with theme & popover toggles
│   ├── EqCurve.tsx            # Interactive SVG 10-band frequency response curve & spectrum overlay
│   ├── FaderSlider.tsx        # Precision horizontal volume, HPF, and pan slider
│   ├── LevelMeter.tsx         # Live per-app segmented level meter
│   ├── AddAppModal.tsx        # Modal to add apps to the web mixer preview
│   └── AppGlyph.tsx           # App icon glyph component
├── data/
│   └── defaults.ts            # Demo devices/apps for the browser preview + built-in EQ presets
├── types/
│   └── audio.ts               # Shared TypeScript interfaces for apps, devices, presets, and system state
├── utils/
│   ├── audioMath.ts           # Pure DSP/dB/balance/EQ math & validation helpers
│   ├── audioMath.test.ts      # Unit tests (node:test via tsx)
│   └── swiftExport.ts         # Generates the macOS 26+/27+ Swift 6 / CoreAudio Process Tap package
├── App.tsx                    # Root state, localStorage persistence, migration, and audio engine sync
└── index.css                  # Tailwind CSS v4 styling, theme variables, and custom fader rules
```

---

## Getting Started

### Prerequisites
- Node.js 20+ (22+ recommended)
- npm (or bun)

### Install & Run Locally

```bash
npm install
npm run dev
```

Open `http://localhost:3000` in your browser.

### Available Scripts

| Command | Description |
| --- | --- |
| `npm run dev` | Start the Vite dev server on port 3000 |
| `npm run build` | Build the production bundle into `dist/` |
| `npm run preview` | Preview the built app locally |
| `npm run lint` | Type-check the codebase with `tsc --noEmit` |
| `npx tsx --test src/utils/audioMath.test.ts` | Run the unit test suite for DSP math and Swift export |

---

## Building the Native macOS 26+ / 27+ App

1. Open ToneTap in your browser and click **macOS 26+** at the bottom of the popover.
2. Download the bootstrap script (`create-tonetap-macos.sh`) or copy the individual files.
3. On a Mac running macOS 26+ or 27+ with Xcode / Swift 6 installed:
   ```bash
   bash create-tonetap-macos.sh
   cd ToneTap
   bash build-app.sh
   open ToneTap.app
   ```
4. Grant **System Audio Recording** permission when prompted so CoreAudio Process Taps can intercept running apps and apply software volume/balance to external USB interfaces.

---

## Contributing

Contributions, issues, and feature requests are welcome. Please run `npm run lint`, `npm run build`, and `npx tsx --test src/utils/audioMath.test.ts` before opening a pull request.

## License

This project is licensed under the [MIT License](LICENSE).

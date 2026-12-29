import type { AudioAppChannel, AudioDevice, EqPreset } from '../types/audio';

export interface SwiftSourceFile {
  filename: string;
  path: string;
  language: 'swift' | 'markdown' | 'bash';
  summary: string;
  content: string;
}

export function generateSwiftPackageFiles(
  apps: AudioAppChannel[],
  devices: AudioDevice[],
  presets: EqPreset[],
): SwiftSourceFile[] {
  const customPresets = presets.filter((p) => p.category === 'custom');
  const exportedApps = apps
    .map(
      (app) =>
        `        AppAudioProfile(bundleID: "${app.bundleId}", displayName: "${app.name}", volume: ${(app.volume / 100).toFixed(2)}, muted: ${app.muted}, preferredOutputID: "${app.outputDeviceId}", eqPresetID: "${app.presetId}", eqEnabled: ${app.effects.eqEnabled}, bandsDB: [${app.bands.map((b) => b.toFixed(1)).join(', ')}])`,
    )
    .join(',\n');

  const exportedPresets = [...presets]
    .map(
      (p) =>
        `        EQPreset(id: "${p.id}", name: "${p.name}", preampDB: ${p.preampDb.toFixed(1)}, bandsDB: [${p.bands.map((b) => b.toFixed(1)).join(', ')}])`,
    )
    .join(',\n');

  const outputDevicesComment = devices
    .filter((d) => d.kind !== 'input')
    .map((d) => `// - ${d.name} (${d.transport}, ${d.sampleRate} Hz, ${d.bitDepth}-bit)`)
    .join('\n');

  const packageSwift = `// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ToneTap",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .executable(name: "ToneTap", targets: ["ToneTap"])
    ],
    targets: [
        .executableTarget(
            name: "ToneTap",
            path: "Sources/ToneTap",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
`;

  const audioTapEngine = `import Foundation
import CoreAudio
import AudioToolbox
import AVFAudio
import OSLog

/// macOS 27+ zero-driver per-application audio tap manager built on
/// CoreAudio's AudioHardwareCreateProcessTap API (no kernel extension required).
@MainActor
public final class AudioTapEngine: ObservableObject {
    private let logger = Logger(subsystem: "com.tonetap.macos", category: "AudioTapEngine")
    private var activeTaps: [String: AudioObjectID] = [:]
    private var aggregateDevices: [String: AudioObjectID] = [:]
    private var ioProcIDs: [String: AudioDeviceIOProcID] = [:]
    private var processors: [String: EQProcessor] = [:]

    @Published public private(set) var profiles: [AppAudioProfile] = SeedConfiguration.profiles
    @Published public private(set) var masterVolume: Float = 0.74
    @Published public private(set) var masterMuted: Bool = false
    @Published public private(set) var masterBalance: Float = 0.0 // -1.0 (L) ... +1.0 (R)
    @Published public private(set) var softwareVolumeActive: Bool = false
    @Published public private(set) var lastError: String?

    private var globalTapID: AudioObjectID = kAudioObjectUnknown
    private var globalAggregateID: AudioObjectID = kAudioObjectUnknown
    private var globalIOProcID: AudioDeviceIOProcID?
    private var globalMasterProcessor = EQProcessor(sampleRate: 48_000)

    public init() {}

    /// Detects whether an external USB audio interface (such as M-Audio AIR 192|4)
    /// exposes CoreAudio hardware volume control. If not, ToneTap engages a global
    /// CoreAudio Process Tap so volume keys and sliders still work smoothly.
    public func deviceSupportsHardwareVolume(_ deviceID: AudioObjectID) -> Bool {
        var virtualMain = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualMain) {
            return true
        }
        var scalarVol = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: 1
        )
        return AudioObjectHasProperty(deviceID, &scalarVol)
    }

    public func setMasterVolume(_ volume: Float, targetDeviceID: AudioObjectID, targetDeviceUID: String, forceSoftware: Bool = false) {
        let clamped = max(0.0, min(1.0, volume))
        masterVolume = clamped
        if !forceSoftware && deviceSupportsHardwareVolume(targetDeviceID) {
            softwareVolumeActive = false
            var mutableVol = masterMuted ? Float(0.0) : clamped
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            let size = UInt32(MemoryLayout<Float>.size)
            AudioObjectSetPropertyData(targetDeviceID, &address, 0, nil, size, &mutableVol)
        } else {
            // Software attenuation path for class-compliant USB interfaces like M-Audio AIR 192|4
            softwareVolumeActive = true
            globalMasterProcessor.setGain(masterMuted ? 0.0 : clamped)
            globalMasterProcessor.setBalance(masterBalance)
            if globalTapID == kAudioObjectUnknown {
                try? startGlobalSoftwareVolumeTap(targetDeviceUID: targetDeviceUID)
            }
        }
    }

    public func setMasterBalance(_ balance: Float) {
        let clamped = max(-1.0, min(1.0, balance))
        masterBalance = clamped
        globalMasterProcessor.setBalance(clamped)
    }

    public func startGlobalSoftwareVolumeTap(targetDeviceUID: String) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "ToneTap Software Volume (External Interface)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID: AudioObjectID = kAudioObjectUnknown
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            lastError = "Global software tap failed with OSStatus \\(status)"
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        globalTapID = tapID

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ToneTap Software Volume Aggregate",
            kAudioAggregateDeviceUIDKey: "com.tonetap.agg.software-volume",
            kAudioAggregateDeviceMainSubDeviceKey: targetDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: targetDeviceUID]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString
                ]
            ]
        ]

        var aggID: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateAggregateDevice(aggDescription as CFDictionary, &aggID) == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            globalTapID = kAudioObjectUnknown
            return
        }
        globalAggregateID = aggID

        var procID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { [weak self] _, inData, _, outData, _ in
            self?.globalMasterProcessor.process(input: inData, output: outData)
        }
        if procStatus == noErr, let procID {
            globalIOProcID = procID
            AudioDeviceStart(aggID, procID)
        }
    }

    public func updateVolume(for bundleID: String, gain: Float) {
        guard let index = profiles.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        profiles[index].volume = max(0.0, min(4.0, gain))
        processors[bundleID]?.setGain(profiles[index].muted ? 0 : profiles[index].volume)
    }

    public func toggleMute(for bundleID: String) {
        guard let index = profiles.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        profiles[index].muted.toggle()
        processors[bundleID]?.setGain(profiles[index].muted ? 0 : profiles[index].volume)
    }

    public func routeApp(bundleID: String, toDeviceUID deviceUID: String) throws {
        guard let index = profiles.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        profiles[index].preferredOutputID = deviceUID
        if activeTaps[bundleID] != nil {
            stopTap(for: bundleID)
            try startTap(for: profiles[index], targetDeviceUID: deviceUID)
        }
    }

    public func applyEQ(for bundleID: String, bandsDB: [Float], preampDB: Float, enabled: Bool) {
        guard let index = profiles.firstIndex(where: { $0.bundleID == bundleID }) else { return }
        profiles[index].bandsDB = bandsDB
        profiles[index].eqEnabled = enabled
        processors[bundleID]?.configure(bandsDB: bandsDB, preampDB: preampDB, enabled: enabled)
    }

    /// Creates a private CoreAudio process tap bound to an aggregate output device.
    /// Requires NSAudioCaptureUsageDescription in Info.plist on macOS 27+.
    public func startTap(for profile: AppAudioProfile, targetDeviceUID: String) throws {
        guard let processObjectID = lookupProcessObjectID(bundleID: profile.bundleID) else {
            logger.notice("App \\(profile.bundleID) is not currently running.")
            return
        }

        let description = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        description.name = "ToneTap \\(profile.displayName)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID: AudioObjectID = kAudioObjectUnknown
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            lastError = "AudioHardwareCreateProcessTap failed with OSStatus \\(status)"
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        let processor = EQProcessor(sampleRate: 48_000)
        processor.configure(bandsDB: profile.bandsDB, preampDB: 0, enabled: profile.eqEnabled)
        processor.setGain(profile.muted ? 0 : profile.volume)
        processors[profile.bundleID] = processor
        activeTaps[profile.bundleID] = tapID

        let aggDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ToneTap Aggregate - \\(profile.displayName)",
            kAudioAggregateDeviceUIDKey: "com.tonetap.agg.\\(profile.bundleID)",
            kAudioAggregateDeviceMainSubDeviceKey: targetDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: targetDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString
                ]
            ]
        ]

        var aggregateID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDescription as CFDictionary, &aggregateID)
        guard aggStatus == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            activeTaps.removeValue(forKey: profile.bundleID)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }

        aggregateDevices[profile.bundleID] = aggregateID

        var ioProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { inNow, inInputData, inInputTime, outOutputData, inOutputTime in
            _ = inNow; _ = inInputTime; _ = inOutputTime
            processor.process(input: inInputData, output: outOutputData)
        }
        guard procStatus == noErr, let ioProcID else {
            stopTap(for: profile.bundleID)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(procStatus))
        }

        ioProcIDs[profile.bundleID] = ioProcID
        AudioDeviceStart(aggregateID, ioProcID)
    }

    public func stopTap(for bundleID: String) {
        if let aggID = aggregateDevices.removeValue(forKey: bundleID) {
            if let ioProcID = ioProcIDs.removeValue(forKey: bundleID) {
                AudioDeviceStop(aggID, ioProcID)
                AudioDeviceDestroyIOProcID(aggID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggID)
        }
        if let tapID = activeTaps.removeValue(forKey: bundleID) {
            AudioHardwareDestroyProcessTap(tapID)
        }
        processors.removeValue(forKey: bundleID)
    }

    private func lookupProcessObjectID(bundleID: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr else {
            return nil
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var list = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &list) == noErr else {
            return nil
        }
        return list.first { objectID in
            var bundleAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfString: CFString = "" as CFString
            var size = UInt32(MemoryLayout<CFString>.size)
            let ok = AudioObjectGetPropertyData(objectID, &bundleAddr, 0, nil, &size, &cfString)
            return ok == noErr && (cfString as String) == bundleID
        }
    }
}
`;

  const eqProcessor = `import Foundation
import Accelerate
import CoreAudio

/// Lock-free real-time 10-band biquad peaking equalizer using Accelerate/vDSP.
/// Processes stereo float32 frames with optional overdrive gain (up to +12 dB),
/// global L/R balance attenuation, and soft-knee limiting to protect monitors.
public final class EQProcessor: @unchecked Sendable {
    public static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private let sampleRate: Double
    private let qFactor: Double = 1.414
    private var linearGain: Float = 1.0
    private var balance: Float = 0.0 // -1.0 (L) ... +1.0 (R)
    private var enabled: Bool = true
    private var setups: [vDSP_biquad_Setup?] = Array(repeating: nil, count: 10)
    private var delayBuffers: [[Float]] = Array(repeating: [Float](repeating: 0, count: 4), count: 10)

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        configure(bandsDB: Array(repeating: 0, count: 10), preampDB: 0, enabled: true)
    }

    public func setGain(_ gain: Float) {
        linearGain = max(0.0, min(4.0, gain))
    }

    public func setBalance(_ newBalance: Float) {
        balance = max(-1.0, min(1.0, newBalance))
    }

    public func configure(bandsDB: [Float], preampDB: Float, enabled: Bool) {
        self.enabled = enabled
        for idx in 0..<Self.frequencies.count {
            let db = idx < bandsDB.count ? Double(bandsDB[idx]) : 0.0
            let coeffs = Self.peakingCoefficients(
                sampleRate: sampleRate,
                freq: Self.frequencies[idx],
                gainDB: db + (idx == 0 ? Double(preampDB) : 0.0),
                q: qFactor
            )
            if let old = setups[idx] {
                vDSP_biquad_DestroySetup(old)
            }
            setups[idx] = vDSP_biquad_CreateSetup(coeffs, 1)
        }
    }

    public func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outBuffers = UnsafeMutableAudioBufferListPointer(output)
        let bufferCount = min(inBuffers.count, outBuffers.count)

        for idx in 0..<bufferCount {
            guard let inData = inBuffers[idx].mData?.assumingMemoryBound(to: Float.self),
                  let outData = outBuffers[idx].mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frameCount = Int(inBuffers[idx].mDataByteSize) / MemoryLayout<Float>.size
            memcpy(outData, inData, frameCount * MemoryLayout<Float>.size)

            if enabled {
                for band in 0..<setups.count {
                    guard let setup = setups[band] else { continue }
                    vDSP_biquad(setup, &delayBuffers[band], outData, 1, outData, 1, vDSP_Length(frameCount))
                }
            }

            let channelBalanceGain: Float = {
                if bufferCount >= 2 {
                    if idx == 0 { return balance > 0 ? max(0, 1 - balance) : 1.0 }
                    if idx == 1 { return balance < 0 ? max(0, 1 + balance) : 1.0 }
                }
                return 1.0
            }()
            var gain = linearGain * channelBalanceGain
            vDSP_vsmul(outData, 1, &gain, outData, 1, vDSP_Length(frameCount))

            // Soft tanh limiter prevents digital clipping during overdrive
            for i in 0..<frameCount {
                let sample = outData[i]
                if sample > 0.92 || sample < -0.92 {
                    outData[i] = tanhf(sample)
                }
            }
        }
    }

    private static func peakingCoefficients(sampleRate: Double, freq: Double, gainDB: Double, q: Double) -> [Double] {
        let a = pow(10.0, gainDB / 40.0)
        let omega = 2.0 * Double.pi * freq / sampleRate
        let sn = sin(omega)
        let cs = cos(omega)
        let alpha = sn / (2.0 * q)

        let b0 = 1.0 + alpha * a
        let b1 = -2.0 * cs
        let b2 = 1.0 - alpha * a
        let a0 = 1.0 + alpha / a
        let a1 = -2.0 * cs
        let a2 = 1.0 - alpha / a

        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }
}
`;

  const toneTapApp = `import SwiftUI

@main
struct ToneTapApp: App {
    @StateObject private var engine = AudioTapEngine()

    var body: some Scene {
        MenuBarExtra("ToneTap", systemImage: "slider.horizontal.3") {
            MenuBarPopoverView(engine: engine)
                .frame(width: 356)
                .padding(14)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var engine: AudioTapEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("ToneTap")
                    .font(.system(.headline, design: .rounded))
                Spacer()
                Text("macOS 27")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            ForEach(engine.profiles) { app in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(app.displayName)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(app.muted ? "Muted" : "\\(Int(app.volume * 100))%")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(app.volume) },
                                set: { engine.updateVolume(for: app.bundleID, gain: Float($0)) }
                            ),
                            in: 0...4.0
                        )
                        Button(action: { engine.toggleMute(for: app.bundleID) }) {
                            Image(systemName: app.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                    HStack {
                        Menu(app.preferredOutputID) {
                            ForEach(SeedConfiguration.outputDeviceNames, id: \\.self) { dev in
                                Button(dev) {
                                    try? engine.routeApp(bundleID: app.bundleID, toDeviceUID: dev)
                                }
                            }
                        }
                        .controlSize(.small)
                        Spacer()
                        Menu(app.eqPresetID) {
                            ForEach(SeedConfiguration.presets) { preset in
                                Button(preset.name) {
                                    engine.applyEQ(
                                        for: app.bundleID,
                                        bandsDB: preset.bandsDB,
                                        preampDB: preset.preampDB,
                                        enabled: true
                                    )
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

public struct AppAudioProfile: Identifiable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let displayName: String
    public var volume: Float
    public var muted: Bool
    public var preferredOutputID: String
    public var eqPresetID: String
    public var eqEnabled: Bool
    public var bandsDB: [Float]
}

public struct EQPreset: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let preampDB: Float
    public let bandsDB: [Float]
}

/// Exported directly from your live ToneTap configuration (${apps.length} apps, ${customPresets.length} custom presets).
/// Detected output targets:
${outputDevicesComment}
public enum SeedConfiguration {
    public static let outputDeviceNames: [String] = [
${devices
  .filter((d) => d.kind !== 'input')
  .map((d) => `        "${d.id}"`)
  .join(',\n')}
    ]

    public static let presets: [EQPreset] = [
${exportedPresets}
    ]

    public static let profiles: [AppAudioProfile] = [
${exportedApps}
    ]
}
`;

  const readme = `# ToneTap for macOS 27+

Native Swift 6 menu bar application replacing SoundSource with zero kernel extensions.

## Architecture
- **Per-App Audio Capture**: Uses CoreAudio \`AudioHardwareCreateProcessTap\` paired with private aggregate devices for low-latency, driverless per-process audio interception.
- **10-Band Equalizer & Overdrive**: Real-time lock-free \`vDSP_biquad\` filter bank with gain up to 400% (+12 dB) and soft-knee \`tanh\` limiting.
- **Menu Bar UI**: Native SwiftUI \`MenuBarExtra\` using \`.menuBarExtraStyle(.window)\` tailored for macOS 27+ translucent materials.

## Permissions Required
Add this key to your Xcode target's \`Info.plist\`:

\`\`\`xml
<key>NSAudioCaptureUsageDescription</key>
<string>ToneTap captures per-application audio to adjust volume, apply EQ presets, and route output devices.</string>
<key>LSUIElement</key>
<true/>
\`\`\`

## Build & Run
\`\`\`bash
swift build -c release
swift run
\`\`\`

Or open \`Package.swift\` directly in Xcode 27+, enable **Audio Input / System Audio Capture** under Signing & Capabilities, and run.
`;

  return [
    {
      filename: 'Package.swift',
      path: 'Package.swift',
      language: 'swift',
      summary: 'Swift 6.2 package targeting macOS 27.0 with CoreAudio, AVFAudio, and Accelerate',
      content: packageSwift,
    },
    {
      filename: 'AudioTapEngine.swift',
      path: 'Sources/ToneTap/AudioTapEngine.swift',
      language: 'swift',
      summary: 'Per-process AudioHardwareCreateProcessTap engine with live device rerouting',
      content: audioTapEngine,
    },
    {
      filename: 'EQProcessor.swift',
      path: 'Sources/ToneTap/EQProcessor.swift',
      language: 'swift',
      summary: 'Lock-free 10-band vDSP_biquad EQ with overdrive gain and soft tanh limiter',
      content: eqProcessor,
    },
    {
      filename: 'ToneTapApp.swift',
      path: 'Sources/ToneTap/ToneTapApp.swift',
      language: 'swift',
      summary: 'SwiftUI MenuBarExtra popover seeded with your active apps, routes, and EQ presets',
      content: toneTapApp,
    },
    {
      filename: 'README.md',
      path: 'README.md',
      language: 'markdown',
      summary: 'Build steps, Info.plist entitlements, and architecture overview for macOS 27+',
      content: readme,
    },
  ];
}

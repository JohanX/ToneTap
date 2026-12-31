import AppKit
import SwiftUI
import ToneTapCore

// MARK: - Independent Side Panel Window View

private struct SideContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct ToneTapSideWindowView: View {
    @ObservedObject var engine: AudioTapEngine
    @ObservedObject var state: PopoverState
    let onContentHeightChange: () -> Void

    @State private var newPresetName: String = ""
    @State private var presetError: String?

    init(
        engine: AudioTapEngine,
        state: PopoverState,
        onContentHeightChange: @escaping () -> Void = {}
    ) {
        self.engine = engine
        self.state = state
        self.onContentHeightChange = onContentHeightChange
    }

    private var isDark: Bool { state.resolvedIsDark }

    private var p: ToneTapPalette { ToneTapPalette(isDark: isDark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch state.drawer {
            case .app(let bundleID):
                if let app = engine.runningApps.first(where: { $0.bundleID == bundleID }) {
                    perAppPanel(app)
                } else {
                    HStack(spacing: 8) {
                        Text("This app is no longer running.")
                            .font(.system(size: 12))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Button(action: { state.drawer = .none }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)
                }
            case .interfaces:
                interfacesPanel
            case .system:
                systemPanel
            case .none:
                EmptyView()
            }
        }
        .frame(width: max(340, state.sidePanelWidth))
        .background(
            ZStack {
                VisualEffectGlass(material: .popover, blendingMode: .behindWindow, cornerRadius: 16)
                p.glassFill
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(p.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.50 : 0.18), radius: 14, x: 0, y: 6)
        .padding(18)
        .fixedSize(horizontal: true, vertical: true)
        .preferredColorScheme(isDark ? .dark : .light)
        .onChange(of: state.drawer) { _, _ in
            presetError = nil
        }
        .onChange(of: presetError) { _, _ in
            onContentHeightChange()
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: SideContentHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(SideContentHeightKey.self) { _ in
            onContentHeightChange()
        }
    }

    // MARK: Unified Per-App Routing & 10-Band EQ Panel

    @ViewBuilder
    private func perAppPanel(_ app: RunningAudioApp) -> some View {
        let s = engine.settings(for: app.bundleID)

        // Header
        HStack(spacing: 10) {
            if let icon = app.icon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(app.displayName)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                Text("Routing & 10-band equalizer")
                    .font(.system(size: 10.5))
                    .foregroundStyle(p.textSecondary)
            }
            Spacer()
            Button(action: { state.drawer = .none }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        Rectangle().fill(p.divider).frame(height: 1)

        // Routing Section
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Routing")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
                Spacer()
                Button(action: {
                    engine.updateSettings(for: app.bundleID) { $0.pinned.toggle() }
                    engine.refreshRunningApps()
                }) {
                    Image(systemName: s.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 10.5))
                        .foregroundStyle(s.pinned ? p.accent : p.textSecondary)
                        .frame(width: 24, height: 22)
                        .background(s.pinned ? p.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("Pin app to top of list")
            }

            // Streamlined Output Routing Dropdown
            let selectedLabel: String = {
                if s.preferredOutputUID == "default" {
                    return "System Default (\(engine.defaultOutputDevice?.name ?? "Default"))"
                }
                if let dev = engine.outputDevices.first(where: { $0.uid == s.preferredOutputUID }) {
                    return "\(dev.name) · \(dev.transport) (\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))"
                }
                return "Disconnected Device"
            }()

            Menu {
                Button {
                    engine.routeApp(app, toDeviceUID: "default")
                } label: {
                    HStack {
                        Text("System Default (\(engine.defaultOutputDevice?.name ?? "Default"))")
                        if s.preferredOutputUID == "default" { Image(systemName: "checkmark") }
                    }
                }
                Divider()
                ForEach(engine.outputDevices) { dev in
                    Button {
                        engine.routeApp(app, toDeviceUID: dev.uid)
                    } label: {
                        HStack {
                            Text("\(dev.name) · \(dev.transport) (\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))")
                            if s.preferredOutputUID == dev.uid { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack {
                    Text(selectedLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                }
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.border, lineWidth: 1))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)

            // Quick Per-App Toggles
            HStack(spacing: 6) {
                Button(action: {
                    engine.updateSettings(for: app.bundleID) {
                        $0.overdriveEnabled.toggle()
                        if !$0.overdriveEnabled && $0.volume > 2.0 { $0.volume = 2.0 }
                    }
                }) {
                    Text(s.overdriveEnabled ? "Overdrive 400%" : "Overdrive Off")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.overdriveEnabled ? p.amber : p.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(s.overdriveEnabled ? p.amberSoft : p.controlBg, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Button(action: {
                    engine.updateSettings(for: app.bundleID) { $0.magicBoost.toggle() }
                }) {
                    Text("Magic Boost")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.magicBoost ? p.accent : p.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(s.magicBoost ? p.accentSoft : p.controlBg, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)

                Spacer()

                Text(s.muted ? "Muted (\(Int((s.volume * 100).rounded()))%)" : "\(Int((s.volume * 100).rounded()))% · \(formatDbLabel(Double(s.volume)))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(p.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)

        Rectangle().fill(p.divider).frame(height: 1)

        // 10-Band Equalizer Section
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("10-Band Equalizer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.textSecondary)
                Spacer()
                Button(action: { engine.resetAppEQ(app) }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Flat")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(p.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button(action: {
                    engine.updateSettings(for: app.bundleID) { $0.eqEnabled.toggle() }
                }) {
                    Text(s.eqEnabled ? "EQ On" : "Bypass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(s.eqEnabled ? Color.white : p.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(s.eqEnabled ? p.accent : p.controlHover, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            // Interactive Frequency Response Curve Canvas
            EqCurveCanvas(
                bands: s.bandsDB,
                preampDB: s.preampDB,
                enabled: s.eqEnabled,
                highPassHz: s.highPassHz,
                magicBoost: s.magicBoost,
                palette: p,
                onBandChange: { idx, db in
                    engine.updateSettings(for: app.bundleID) {
                        if $0.bandsDB.count < 10 { $0.bandsDB = Array(repeating: 0, count: 10) }
                        $0.bandsDB[idx] = db
                        $0.eqPresetID = "custom-modified"
                    }
                }
            )
            .frame(height: 112)
            .padding(8)
            .background(p.recessedBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.subtleBorder, lineWidth: 1))

            // 11 Vertical EQ Sliders (Preamp + 10 bands)
            HStack(alignment: .center, spacing: 2) {
                VerticalEqFader(
                    label: "Pre",
                    value: Binding(
                        get: { Double(s.preampDB) },
                        set: { val in
                            engine.updateSettings(for: app.bundleID) {
                                $0.preampDB = Float(val)
                                $0.eqPresetID = "custom-modified"
                            }
                        }
                    ),
                    accentValue: false,
                    palette: p
                )

                Rectangle()
                    .fill(p.divider)
                    .frame(width: 1, height: 112)
                    .padding(.horizontal, 3)

                ForEach(0..<10, id: \.self) { idx in
                    let val = idx < s.bandsDB.count ? s.bandsDB[idx] : 0
                    VerticalEqFader(
                        label: freqLabel(EQProcessor.frequencies[idx]),
                        value: Binding(
                            get: { Double(val) },
                            set: { nextVal in
                                engine.updateSettings(for: app.bundleID) {
                                    if $0.bandsDB.count < 10 { $0.bandsDB = Array(repeating: 0, count: 10) }
                                    $0.bandsDB[idx] = Float(nextVal)
                                    $0.eqPresetID = "custom-modified"
                                }
                            }
                        ),
                        accentValue: abs(val) > 0.1,
                        palette: p
                    )
                }
            }

            Rectangle().fill(p.divider).frame(height: 1)

            // Streamlined Preset Dropdown + Save Custom
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("Preset")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(p.textSecondary)

                    let activePresetName: String = {
                        if let found = engine.allPresets.first(where: { $0.id == s.eqPresetID }) {
                            return found.name
                        }
                        return "Custom (Modified)"
                    }()

                    Menu {
                        if !engine.customPresets.isEmpty {
                            Section("Custom Presets") {
                                ForEach(engine.customPresets) { preset in
                                    Button {
                                        engine.applyPreset(preset, to: app)
                                    } label: {
                                        HStack {
                                            Text(preset.name)
                                            if s.eqPresetID == preset.id { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            }
                        }
                        Section("Built-in Presets") {
                            ForEach(engine.builtInPresets) { preset in
                                Button {
                                    engine.applyPreset(preset, to: app)
                                } label: {
                                    HStack {
                                        Text(preset.name)
                                        if s.eqPresetID == preset.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text(activePresetName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(p.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(p.textSecondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.border, lineWidth: 1))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)

                    if engine.customPresets.contains(where: { $0.id == s.eqPresetID }) {
                        Button(action: { engine.deleteCustomPreset(id: s.eqPresetID) }) {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 30, height: 30)
                                .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Delete selected custom preset")
                    }
                }

                HStack(spacing: 8) {
                    TextField("Save curve as preset...", text: $newPresetName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.border, lineWidth: 1))
                        .onSubmit { savePreset(for: app) }

                    Button(action: { savePreset(for: app) }) {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 10.5))
                            Text("Save")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(p.accent, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }

                if let presetError {
                    Text(presetError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Rectangle().fill(p.divider).frame(height: 1)

            // High-Pass & App Pan
            HStack(spacing: 14) {
                VStack(spacing: 3) {
                    HStack {
                        Text("High-Pass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Text(s.highPassHz <= 20.5 ? "Off" : "\(Int(s.highPassHz)) Hz")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(p.textPrimary)
                    }
                    SlimFaderSlider(
                        value: Binding(
                            get: { Double(s.highPassHz) },
                            set: { val in
                                engine.updateSettings(for: app.bundleID) { $0.highPassHz = Float(val) }
                            }
                        ),
                        range: 20...240,
                        muted: false,
                        palette: p
                    )
                }

                VStack(spacing: 3) {
                    HStack {
                        Text("App Pan")
                            .font(.system(size: 10.5))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Button(balanceLabel(s.stereoPan)) {
                            engine.updateSettings(for: app.bundleID) { $0.stereoPan = 0 }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(abs(s.stereoPan) >= 0.02 ? p.accent : p.textPrimary)
                    }
                    SlimBalanceSlider(
                        value: Binding(
                            get: { Double(s.stereoPan) },
                            set: { val in
                                engine.updateSettings(for: app.bundleID) { $0.stereoPan = Float(val) }
                            }
                        ),
                        palette: p
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: Audio Interfaces Panel

    private var interfacesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Audio Interfaces")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)
                Spacer()
                Button(action: { state.drawer = .none }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(p.divider).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                Text("External USB interfaces without native macOS volume control (such as the M-Audio AIR 192|4) automatically engage ToneTap's CoreAudio software volume, mute, and L/R balance.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(p.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 0) {
                    ForEach(Array(engine.outputDevices.enumerated()), id: \.element.id) { idx, dev in
                        if idx > 0 { Rectangle().fill(p.divider).frame(height: 1) }
                        let swActive = !dev.hasHardwareVolume || engine.isSoftwareVolumeForced(for: dev)
                        let routed = engine.countAppsRouted(to: dev)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Image(systemName: dev.transport == "USB" ? "cable.connector" : "speaker.wave.2")
                                    .font(.system(size: 12))
                                    .foregroundStyle(p.textSecondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dev.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(p.textPrimary)
                                    Text("\(dev.transport) · \(dev.outputChannels)ch · \(routed) \(routed == 1 ? "app" : "apps")\(dev.isDefault ? " · Default" : "")")
                                        .font(.system(size: 10))
                                        .foregroundStyle(p.textSecondary)
                                }
                                Spacer()
                                Text(formatSampleRate(dev.sampleRate))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(p.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(p.controlBg, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(p.subtleBorder, lineWidth: 1))
                            }

                            HStack {
                                Toggle(isOn: Binding(
                                    get: { swActive },
                                    set: { engine.setForceSoftwareVolume($0, for: dev) }
                                )) {
                                    Text(dev.hasHardwareVolume ? "Force software volume override" : "Software volume active (no hardware control)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(p.textSecondary)
                                }
                                .toggleStyle(.checkbox)
                                .controlSize(.mini)
                                .disabled(!dev.hasHardwareVolume)

                                Spacer()

                                if !dev.isDefault {
                                    Button("Set default") {
                                        engine.setDefaultOutputDevice(dev)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(p.accent)
                                }
                            }
                        }
                        .padding(12)
                    }
                }
                .background(p.controlBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.subtleBorder, lineWidth: 1))
            }
            .padding(14)
        }
    }

    // MARK: System & Session Panel

    private var systemPanel: some View {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("System")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)
                Spacer()
                Button(action: { state.drawer = .none }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(p.divider).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("macOS Version")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Text("macOS \(v.majorVersion).\(v.minorVersion)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p.textPrimary)
                }

                HStack {
                    Text("Active Process Taps")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Text("\(engine.activeTapCount)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p.textPrimary)
                }

                HStack(spacing: 8) {
                    Text("Volume Keys")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                    Spacer(minLength: 8)
                    if engine.softwareVolumeActive {
                        if engine.volumeKeyControlActive {
                            Text("ToneTap software volume")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(p.textPrimary)
                        } else if engine.volumeKeyPermissionRequired {
                            Button("Grant Accessibility") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(p.accent)
                        } else {
                            Text("Starting…")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(p.textSecondary)
                        }
                    } else {
                        Text("System hardware")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(p.textSecondary)
                    }
                }

                HStack(spacing: 12) {
                    Text("Appearance")
                        .font(.system(size: 12))
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    ThemeSegmentedControl(selection: $state.themeOverride, palette: p)
                }

                Rectangle().fill(p.divider).frame(height: 1)

                Button(action: {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }) {
                    HStack {
                        Image(systemName: "lock.shield")
                        Text("Open System Audio Recording Privacy")
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(p.textPrimary)
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(p.controlBg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.subtleBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button(action: {
                    engine.shutdownAllTaps()
                    NSApp.terminate(nil)
                }) {
                    Text("Quit ToneTap")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(p.danger)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(p.dangerSoft, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.danger.opacity(0.28), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        }
    }

    // MARK: Helpers

    private func savePreset(for app: RunningAudioApp) {
        if let err = engine.saveCustomPreset(name: newPresetName, from: app) {
            presetError = err
        } else {
            newPresetName = ""
            presetError = nil
        }
    }

    private func balanceLabel(_ value: Float) -> String {
        if abs(value) < 0.02 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \(pct)%" : "R \(pct)%"
    }

    private func formatSampleRate(_ rate: Double) -> String {
        if rate >= 1000 {
            let khz = rate / 1000.0
            return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
        }
        return "\(Int(rate)) Hz"
    }

    private func formatDbLabel(_ linear: Double) -> String {
        if linear <= 0.0001 { return "-∞ dB" }
        let db = 20.0 * log10(linear)
        if abs(db) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", db)
    }

    private func freqLabel(_ freq: Double) -> String {
        freq >= 1000 ? "\(Int(freq / 1000))k" : "\(Int(freq))"
    }
}

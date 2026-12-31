import AppKit
import SwiftUI
import ToneTapCore

// MARK: - Main Compact Card View (336px)

struct ToneTapMainWindowView: View {
    @ObservedObject var engine: AudioTapEngine
    @ObservedObject var state: PopoverState

    private var isDark: Bool { state.resolvedIsDark }

    private var p: ToneTapPalette { ToneTapPalette(isDark: isDark) }

    var body: some View {
        mainCompactPopover
            .frame(width: 336)
            .padding(18)
            .fixedSize(horizontal: true, vertical: true)
            .preferredColorScheme(isDark ? .dark : .light)
    }

    // MARK: Main Compact Popover (336px)

    private var mainCompactPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.04, green: 0.40, blue: 0.90), Color(red: 0.23, green: 0.56, blue: 1.0)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 24, height: 24)
                    .overlay(
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                    )

                Text("ToneTap")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(p.textPrimary)

                Spacer()

                Button(action: {
                    engine.refreshDevices()
                    engine.refreshRunningApps()
                    engine.retryGlobalSoftwareTapIfNeeded()
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Refresh running apps and audio devices")

                Button(action: {
                    state.themeOverride = isDark ? "light" : "dark"
                }) {
                    Image(systemName: isDark ? "sun.max" : "moon")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isDark ? "Switch to light mode" : "Switch to dark mode")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Rectangle().fill(p.divider).frame(height: 1)

            // Actionable Error Banner (if CoreAudio permission missing)
            if let error = engine.lastError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Audio Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(p.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(p.amberSoft)
                Rectangle().fill(p.divider).frame(height: 1)
            }

            // System Output & Global Balance
            if let defaultDev = engine.defaultOutputDevice {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("System Output")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(p.textSecondary)
                        Spacer()
                        Button(action: {
                            state.showSystemDetails.toggle()
                        }) {
                            HStack(spacing: 2) {
                                Text(state.showSystemDetails ? "Less" : "Input & FX")
                                    .font(.system(size: 10.5, weight: .medium))
                                Image(systemName: state.showSystemDetails ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(p.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }

                    // Output Device Row
                    HStack(spacing: 6) {
                        Image(systemName: "headphones")
                            .font(.system(size: 11.5))
                            .foregroundStyle(p.textSecondary)
                        Menu {
                            ForEach(engine.outputDevices) { dev in
                                Button {
                                    engine.setDefaultOutputDevice(dev)
                                } label: {
                                    HStack {
                                        Text("\(dev.name) (\(dev.hasHardwareVolume ? "Hardware" : "Software Vol"))")
                                        if dev.uid == defaultDev.uid {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(defaultDev.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(p.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(p.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)

                        Text(engine.masterMuted ? "Muted" : "\(Int((engine.masterVolume * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(p.textSecondary)
                            .monospacedDigit()
                            .frame(minWidth: 36, alignment: .trailing)

                        Button(action: { engine.toggleMasterMute() }) {
                            Image(systemName: engine.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(engine.masterMuted ? p.danger : p.textSecondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    engine.masterMuted ? p.dangerSoft : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(engine.masterMuted ? "Unmute output" : "Mute output")
                        .accessibilityLabel(engine.masterMuted ? "Unmute output" : "Mute output")
                    }

                    // Metadata subtitle
                    Text("\(engine.softwareVolumeActive ? "Software volume active" : "Hardware volume") · \(formatSampleRate(defaultDev.sampleRate))")
                        .font(.system(size: 10))
                        .foregroundStyle(p.textSecondary)
                        .padding(.leading, 18)

                    if engine.softwareVolumeActive && engine.volumeKeyPermissionRequired {
                        HStack(spacing: 6) {
                            Text("Keyboard volume keys need Accessibility permission.")
                                .font(.system(size: 10))
                                .foregroundStyle(p.amber)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Grant") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(p.accent)
                        }
                        .padding(.leading, 18)
                    }

                    // Master Volume Slider
                    HStack(spacing: 8) {
                        Button(action: { engine.toggleMasterMute() }) {
                            Image(systemName: engine.masterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(engine.masterMuted ? p.danger : p.textSecondary)
                                .frame(width: 20, height: 20)
                                .background(engine.masterMuted ? p.dangerSoft : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)

                        SlimFaderSlider(
                            value: Binding(
                                get: { Double(engine.masterVolume) },
                                set: { engine.setMasterVolume(Float($0)) }
                            ),
                            range: 0...1.0,
                            muted: engine.masterMuted,
                            palette: p
                        )
                    }

                    // Global L/R Balance Slider
                    VStack(spacing: 2) {
                        HStack {
                            Text("Global Balance")
                                .font(.system(size: 10.5))
                                .foregroundStyle(p.textSecondary)
                            Spacer()
                            Button(balanceLabel(engine.masterBalance)) {
                                engine.setMasterBalance(0)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: abs(engine.masterBalance) >= 0.02 ? .medium : .regular, design: .monospaced))
                            .foregroundStyle(abs(engine.masterBalance) >= 0.02 ? p.accent : p.textSecondary)
                            .help("Click to center balance")
                        }
                        HStack(spacing: 8) {
                            Text("L")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 10)
                            SlimBalanceSlider(
                                value: Binding(
                                    get: { Double(engine.masterBalance) },
                                    set: { engine.setMasterBalance(Float($0)) }
                                ),
                                palette: p
                            )
                            Text("R")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 10)
                        }
                    }
                    .padding(.top, 2)

                    // Progressive Disclosure: Input & FX
                    if state.showSystemDetails, let inDev = engine.defaultInputDevice {
                        Rectangle().fill(p.divider).frame(height: 1).padding(.vertical, 2)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: "mic")
                                    .font(.system(size: 11))
                                    .foregroundStyle(p.textSecondary)
                                Menu {
                                    ForEach(engine.inputDevices) { dev in
                                        Button {
                                            engine.setDefaultInputDevice(dev)
                                        } label: {
                                            HStack {
                                                Text(dev.name)
                                                if dev.uid == inDev.uid { Image(systemName: "checkmark") }
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(inDev.name)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(p.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(p.textSecondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
                                .menuIndicator(.hidden)
                                Text(engine.inputMuted ? "Muted" : "\(Int((engine.inputVolume * 100).rounded()))%")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(p.textSecondary)
                            }
                            HStack(spacing: 8) {
                                Button(action: { engine.toggleInputMute() }) {
                                    Image(systemName: engine.inputMuted ? "mic.slash.fill" : "mic.fill")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(engine.inputMuted ? p.danger : p.textSecondary)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                SlimFaderSlider(
                                    value: Binding(
                                        get: { Double(engine.inputVolume) },
                                        set: { engine.setInputVolume(Float($0)) }
                                    ),
                                    range: 0...1.0,
                                    muted: engine.inputMuted,
                                    palette: p
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                Rectangle().fill(p.divider).frame(height: 1)
            }

            // Applications List
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Applications")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Button(action: { engine.showOnlyPlayingApps.toggle() }) {
                        Text(engine.showOnlyPlayingApps ? "Playing only" : "All running")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(engine.showOnlyPlayingApps ? p.accent : p.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                let allApps = engine.displayedApps
                let visibleApps = state.showAllApps ? allApps : Array(allApps.prefix(4))
                let hiddenCount = max(0, allApps.count - 4)

                if allApps.isEmpty {
                    Text(engine.showOnlyPlayingApps ? "No apps currently outputting audio." : "No running applications detected.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(p.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 22)
                } else if state.showAllApps && visibleApps.count > 4 {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(visibleApps) { app in
                                compactAppRow(app)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .frame(height: 410)
                } else {
                    VStack(spacing: 4) {
                        ForEach(visibleApps) { app in
                            compactAppRow(app)
                        }
                    }
                    .padding(.horizontal, 8)
                }

                if hiddenCount > 0 {
                    Button(action: {
                        state.showAllApps.toggle()
                    }) {
                        Text(state.showAllApps ? "Show fewer apps" : "Show \(hiddenCount) more \(hiddenCount == 1 ? "app" : "apps")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(p.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 8)

            Rectangle().fill(p.divider).frame(height: 1)

            // Minimal 2-Button Footer
            HStack(spacing: 6) {
                footerButton(
                    icon: "cable.connector",
                    title: "Interfaces",
                    active: state.drawer == .interfaces
                ) {
                    state.drawer = state.drawer == .interfaces ? .none : .interfaces
                }

                footerButton(
                    icon: "slider.horizontal.below.rectangle",
                    title: "System",
                    active: state.drawer == .system
                ) {
                    state.drawer = state.drawer == .system ? .none : .system
                }
            }
            .padding(8)
        }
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
    }

    private func footerButton(icon: String, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(active ? Color.white : p.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(active ? p.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func compactAppRow(_ app: RunningAudioApp) -> some View {
        let s = engine.settings(for: app.bundleID)
        let isSelected: Bool = {
            if case .app(let id) = state.drawer { return id == app.bundleID }
            return false
        }()
        let maxGain: Double = s.overdriveEnabled ? 4.0 : 2.0
        let isOverdrive = s.volume > 1.01 && !s.muted

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button(action: {
                    state.drawer = isSelected ? .none : .app(app.bundleID)
                }) {
                    HStack(spacing: 8) {
                        if let icon = app.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(p.controlBg)
                                .frame(width: 28, height: 28)
                                .overlay(Image(systemName: "app.fill").font(.system(size: 13)).foregroundStyle(p.textSecondary))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Text(app.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(isSelected ? p.accent : p.textPrimary)
                                    .lineLimit(1)
                                    .layoutPriority(1)
                                if isSelected {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(p.accent)
                                }
                            }
                            AppLevelMeterView(
                                meterLevels: engine.meterLevels,
                                bundleID: app.bundleID,
                                muted: s.muted,
                                palette: p
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text(s.muted ? "Muted" : "\(Int((s.volume * 100).rounded()))%")
                    .font(.system(size: 11, weight: isOverdrive ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isOverdrive ? p.amber : p.textSecondary)
                    .monospacedDigit()
                    .fixedSize()

                Button(action: { engine.toggleMute(for: app) }) {
                    Image(systemName: s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(s.muted ? p.danger : p.textSecondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }

            SlimFaderSlider(
                value: Binding(
                    get: { Double(s.volume) },
                    set: { engine.updateVolume(for: app, gain: Float($0)) }
                ),
                range: 0...maxGain,
                muted: s.muted,
                unityMark: 1.0,
                palette: p
            )

            Text("\(engine.deviceDisplayName(for: s.preferredOutputUID)) · \(s.eqEnabled ? engine.presetDisplayName(for: s.eqPresetID) : "EQ off")")
                .font(.system(size: 10))
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isSelected ? p.accentSoft : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isSelected ? p.accent : Color.clear, lineWidth: 1)
        )
    }

    private func formatSampleRate(_ rate: Double) -> String {
        if rate >= 1000 {
            let khz = rate / 1000.0
            return khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz)
        }
        return "\(Int(rate)) Hz"
    }

    private func balanceLabel(_ value: Float) -> String {
        if abs(value) < 0.02 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \(pct)%" : "R \(pct)%"
    }
}

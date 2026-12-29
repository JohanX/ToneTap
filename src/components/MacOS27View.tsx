import { useMemo, useState } from 'react';
import { Check, Copy, Download, RotateCcw } from 'lucide-react';
import type { AudioAppChannel, AudioDevice, EqPreset, SystemState } from '../types/audio';
import { generateSwiftPackageFiles } from '../utils/swiftExport';

interface MacOS27ViewProps {
  apps: AudioAppChannel[];
  devices: AudioDevice[];
  presets: EqPreset[];
  system: SystemState;
  onUpdateSystem: (patch: Partial<SystemState>) => void;
  onResetDefaults: () => void;
}

export function MacOS27View({
  apps,
  devices,
  presets,
  system,
  onUpdateSystem,
  onResetDefaults,
}: MacOS27ViewProps) {
  const files = useMemo(
    () => generateSwiftPackageFiles(apps, devices, presets),
    [apps, devices, presets],
  );
  const [selectedFileName, setSelectedFileName] = useState(files[1].filename);
  const [copied, setCopied] = useState(false);

  const activeFile = files.find((f) => f.filename === selectedFileName) ?? files[0];

  const handleCopy = async () => {
    try {
      await navigator.clipboard.writeText(activeFile.content);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1800);
    } catch {
      // Fallback ignored if clipboard denied
    }
  };

  const handleDownloadFile = () => {
    const blob = new Blob([activeFile.content], { type: 'text/plain;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = activeFile.filename;
    a.click();
    URL.revokeObjectURL(url);
  };

  const handleDownloadBootstrapScript = () => {
    const scriptParts = ['#!/usr/bin/env bash', 'set -euo pipefail', 'mkdir -p ToneTap/Sources/ToneTap'];
    for (const file of files) {
      const marker = `EOF_${file.filename.replace(/[^A-Z0-9]/gi, '_').toUpperCase()}`;
      scriptParts.push(`cat << '${marker}' > "ToneTap/${file.path}"\n${file.content}\n${marker}`);
    }
    scriptParts.push('echo "ToneTap macOS 27+ project created in ./ToneTap. Run: cd ToneTap && swift run"');
    const blob = new Blob([scriptParts.join('\n\n') + '\n'], { type: 'text/x-shellscript' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'create-tonetap-macos27.sh';
    a.click();
    URL.revokeObjectURL(url);
  };

  return (
    <div className="space-y-6">
      {/* Architecture Overview & Preferences */}
      <div className="grid grid-cols-1 xl:grid-cols-[minmax(0,1fr)_340px] gap-5 items-start">
        <section className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 p-5 space-y-4">
          <div className="flex flex-wrap items-start justify-between gap-3">
            <div>
              <h2 className="text-[17px] font-semibold tracking-tight text-slate-900 dark:text-slate-100">
                Native macOS 27+ Companion Package
              </h2>
              <p className="text-[13px] text-slate-500 dark:text-slate-400 mt-1 max-w-2xl">
                Exports your live applications, device routes, and custom EQ presets directly into a
                zero-kext Swift 6 menu bar app powered by CoreAudio Process Taps.
              </p>
            </div>
            <button
              type="button"
              onClick={handleDownloadBootstrapScript}
              className="h-9 px-3.5 inline-flex items-center gap-1.5 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] dark:hover:bg-[#5CA1FF] text-white text-[12.5px] font-medium transition-colors whitespace-nowrap shrink-0"
            >
              <Download className="h-3.5 w-3.5" />
              <span>Export Xcode Package</span>
            </button>
          </div>

          <div className="grid grid-cols-1 md:grid-cols-3 gap-4 pt-3 border-t border-black/[0.07] dark:border-white/[0.08]">
            <div>
              <div className="text-[12.5px] font-semibold text-slate-900 dark:text-slate-100">
                Driverless Capture
              </div>
              <p className="text-[12px] text-slate-500 dark:text-slate-400 mt-1 leading-relaxed">
                Uses <span className="font-mono text-[11px]">AudioHardwareCreateProcessTap</span> with
                private aggregate devices—no legacy kernel extension or reboot.
              </p>
            </div>
            <div>
              <div className="text-[12.5px] font-semibold text-slate-900 dark:text-slate-100">
                Lock-Free vDSP EQ
              </div>
              <p className="text-[12px] text-slate-500 dark:text-slate-400 mt-1 leading-relaxed">
                10-band <span className="font-mono text-[11px]">vDSP_biquad</span> processing with
                overdrive gain and soft-knee <span className="font-mono text-[11px]">tanh</span> limiting.
              </p>
            </div>
            <div>
              <div className="text-[12.5px] font-semibold text-slate-900 dark:text-slate-100">
                SwiftUI Menu Bar
              </div>
              <p className="text-[12px] text-slate-500 dark:text-slate-400 mt-1 leading-relaxed">
                Targets <span className="font-mono text-[11px]">.macOS("27.0")</span> using{' '}
                <span className="font-mono text-[11px]">MenuBarExtra</span> with live popover sliders.
              </p>
            </div>
          </div>
        </section>

        {/* System Preferences Card */}
        <aside className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 p-5 space-y-4">
          <h3 className="text-[15px] font-semibold">Preferences</h3>

          <div className="space-y-3 text-[12.5px]">
            <div className="flex items-center justify-between gap-3">
              <span className="text-slate-700 dark:text-slate-200">Overdrive ceiling</span>
              <div className="inline-flex p-0.5 rounded-lg bg-black/[0.05] dark:bg-white/[0.06]">
                {([200, 400] as const).map((cap) => (
                  <button
                    key={cap}
                    type="button"
                    onClick={() => onUpdateSystem({ overdriveCap: cap })}
                    aria-pressed={system.overdriveCap === cap}
                    className={`px-2.5 py-1 rounded-md text-[11.5px] font-mono font-medium transition-colors ${
                      system.overdriveCap === cap
                        ? 'bg-white dark:bg-[#252A36] text-slate-900 dark:text-white shadow-sm'
                        : 'text-slate-500 dark:text-slate-400'
                    }`}
                  >
                    {cap}%
                  </button>
                ))}
              </div>
            </div>

            <div className="flex items-center justify-between gap-3">
              <label htmlFor="pref-shortcut" className="text-slate-700 dark:text-slate-200">
                Global popover hotkey
              </label>
              <select
                id="pref-shortcut"
                value={system.globalShortcut}
                onChange={(e) => onUpdateSystem({ globalShortcut: e.target.value })}
                className="h-7 px-2 rounded-md border border-black/[0.1] dark:border-white/[0.1] bg-white dark:bg-[#1E222B] text-[12px] font-mono"
              >
                <option value="⌥⌘S">⌥⌘S</option>
                <option value="⌃⌥A">⌃⌥A</option>
                <option value="⇧⌘M">⇧⌘M</option>
              </select>
            </div>

            <label className="flex items-center justify-between gap-3 cursor-pointer">
              <span className="text-slate-700 dark:text-slate-200">Launch at login</span>
              <input
                type="checkbox"
                checked={system.launchAtLogin}
                onChange={(e) => onUpdateSystem({ launchAtLogin: e.target.checked })}
                className="h-4 w-4 accent-[#0A66E6]"
              />
            </label>

            <label className="flex items-center justify-between gap-3 cursor-pointer">
              <span className="text-slate-700 dark:text-slate-200">Meters in menu bar</span>
              <input
                type="checkbox"
                checked={system.showMenuBarMeters}
                onChange={(e) => onUpdateSystem({ showMenuBarMeters: e.target.checked })}
                className="h-4 w-4 accent-[#0A66E6]"
              />
            </label>
          </div>

          <div className="pt-3 border-t border-black/[0.07] dark:border-white/[0.08]">
            <button
              type="button"
              onClick={onResetDefaults}
              className="w-full h-8.5 inline-flex items-center justify-center gap-1.5 rounded-lg border border-black/[0.12] dark:border-white/[0.12] text-[12px] font-medium text-slate-600 dark:text-slate-300 hover:text-red-600 hover:border-red-500/40 transition-colors"
            >
              <RotateCcw className="h-3.5 w-3.5" />
              <span>Reset Mixer to Defaults</span>
            </button>
          </div>
        </aside>
      </div>

      {/* Live Swift 6 Source Code Inspector */}
      <section className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 overflow-hidden">
        <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3 border-b border-black/[0.07] dark:border-white/[0.08]">
          <div className="flex items-center gap-1 overflow-x-auto thin-scroll" role="tablist" aria-label="Swift source files">
            {files.map((file) => {
              const active = file.filename === activeFile.filename;
              return (
                <button
                  key={file.filename}
                  type="button"
                  role="tab"
                  aria-selected={active}
                  onClick={() => setSelectedFileName(file.filename)}
                  className={`px-3 py-1.5 rounded-md text-[12px] font-mono transition-colors whitespace-nowrap shrink-0 ${
                    active
                      ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF] font-semibold'
                      : 'text-slate-600 dark:text-slate-400 hover:bg-black/[0.04] dark:hover:bg-white/[0.05]'
                  }`}
                >
                  {file.filename}
                </button>
              );
            })}
          </div>

          <div className="flex items-center gap-2 shrink-0">
            <button
              type="button"
              onClick={handleCopy}
              className="h-7.5 px-2.5 inline-flex items-center gap-1.5 rounded-md border border-black/[0.1] dark:border-white/[0.1] text-[12px] font-medium hover:bg-black/[0.04] dark:hover:bg-white/[0.06] transition-colors"
            >
              {copied ? <Check className="h-3.5 w-3.5 text-emerald-500" /> : <Copy className="h-3.5 w-3.5" />}
              <span>{copied ? 'Copied' : 'Copy'}</span>
            </button>
            <button
              type="button"
              onClick={handleDownloadFile}
              className="h-7.5 px-2.5 inline-flex items-center gap-1.5 rounded-md border border-black/[0.1] dark:border-white/[0.1] text-[12px] font-medium hover:bg-black/[0.04] dark:hover:bg-white/[0.06] transition-colors"
            >
              <Download className="h-3.5 w-3.5" />
              <span>Download</span>
            </button>
          </div>
        </div>

        <div className="px-4 py-2 border-b border-black/[0.05] dark:border-white/[0.06] text-[12px] text-slate-500 dark:text-slate-400 bg-black/[0.015] dark:bg-black/20">
          {activeFile.path} · {activeFile.summary}
        </div>

        <pre className="p-4 text-[12px] leading-relaxed font-mono overflow-x-auto max-h-[420px] thin-scroll bg-[#0D1016] text-slate-200">
          <code>{activeFile.content}</code>
        </pre>
      </section>
    </div>
  );
}

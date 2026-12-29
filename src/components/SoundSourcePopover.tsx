import React, { useEffect, useState } from 'react';
import {
  Bell,
  Check,
  ChevronDown,
  ChevronRight,
  Code2,
  Copy,
  Download,
  Headphones,
  Mic,
  Pin,
  Play,
  Plus,
  RotateCcw,
  Save,
  Search,
  SlidersHorizontal,
  Square,
  Trash2,
  Usb,
  Volume2,
  VolumeX,
  X,
} from 'lucide-react';
import {
  EQ_BAND_FREQUENCIES,
  type AudioAppChannel,
  type AudioDevice,
  type EqBandIndex,
  type EqPreset,
  type SampleRate,
  type SystemState,
} from '../types/audio';
import {
  countAppsRoutedToDevice,
  deviceUsesSoftwareVolume,
  formatBalance,
  formatDb,
  formatFrequencyShort,
  formatSampleRate,
  formatVolumeDb,
  isEffectivelyAudible,
  isValidDeviceName,
  isValidPresetName,
} from '../utils/audioMath';
import { generateSwiftPackageFiles } from '../utils/swiftExport';
import { AppGlyph } from './AppGlyph';
import { EqCurve } from './EqCurve';
import { FaderSlider } from './FaderSlider';
import { LevelMeter } from './LevelMeter';

export type DrawerMode = 'none' | 'app' | 'devices' | 'macos';

interface SoundSourcePopoverProps {
  open: boolean;
  drawer: DrawerMode;
  onChangeDrawer: (drawer: DrawerMode) => void;
  onClose: () => void;
  devices: AudioDevice[];
  apps: AudioAppChannel[];
  presets: EqPreset[];
  system: SystemState;
  selectedAppId: string;
  auditioningAppId: string | null;
  levels: Record<string, number>;
  spectrumBars: number[];
  onSelectApp: (appId: string) => void;
  onUpdateDevice: (deviceId: string, patch: Partial<AudioDevice>) => void;
  onUpdateSystem: (patch: Partial<SystemState>) => void;
  onUpdateApp: (appId: string, patch: Partial<AudioAppChannel>) => void;
  onUpdateAppBand: (appId: string, bandIndex: EqBandIndex, db: number) => void;
  onApplyPreset: (appId: string, presetId: string) => void;
  onSaveCustomPreset: (appId: string, name: string) => void;
  onDeleteCustomPreset: (presetId: string) => void;
  onResetAppEq: (appId: string) => void;
  onToggleAudition: (appId: string) => void;
  onRemoveApp: (appId: string) => void;
  onOpenAddApp: () => void;
  onAddVirtualDevice: (device: AudioDevice) => void;
  onRemoveDevice: (deviceId: string) => void;
  onResetDefaults: () => void;
}

const SAMPLE_RATES: SampleRate[] = [44100, 48000, 88200, 96000, 192000];

export function SoundSourcePopover({
  open,
  drawer,
  onChangeDrawer,
  onClose,
  devices,
  apps,
  presets,
  system,
  selectedAppId,
  auditioningAppId,
  levels,
  spectrumBars,
  onSelectApp,
  onUpdateDevice,
  onUpdateSystem,
  onUpdateApp,
  onUpdateAppBand,
  onApplyPreset,
  onSaveCustomPreset,
  onDeleteCustomPreset,
  onResetAppEq,
  onToggleAudition,
  onRemoveApp,
  onOpenAddApp,
  onAddVirtualDevice,
  onRemoveDevice,
  onResetDefaults,
}: SoundSourcePopoverProps) {
  const [showAllApps, setShowAllApps] = useState(false);
  const [showSystemDetails, setShowSystemDetails] = useState(false);
  const [search, setSearch] = useState('');

  // Drawer local form states
  const [presetName, setPresetName] = useState('');
  const [presetError, setPresetError] = useState<string | null>(null);
  const [virtualName, setVirtualName] = useState('');
  const [virtualChannels, setVirtualChannels] = useState(2);
  const [virtualError, setVirtualError] = useState<string | null>(null);
  const [swiftFileIndex, setSwiftFileIndex] = useState(1);
  const [copied, setCopied] = useState(false);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        if (drawer !== 'none') onChangeDrawer('none');
        else onClose();
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, drawer, onChangeDrawer, onClose]);

  if (!open) return null;

  const outputDevices = devices.filter((d) => d.kind !== 'input');
  const inputDevices = devices.filter((d) => d.kind === 'input');
  const activeOutput =
    outputDevices.find((d) => d.id === system.defaultOutputId) ?? outputDevices[0];
  const activeInput =
    inputDevices.find((d) => d.id === system.defaultInputId) ?? inputDevices[0];
  const selectedApp = apps.find((a) => a.id === selectedAppId) ?? apps[0];

  const usesSoftwareVol = deviceUsesSoftwareVolume(activeOutput);

  const sortedApps = [...apps].sort(
    (a, b) => Number(b.pinned) - Number(a.pinned) || Number(b.active) - Number(a.active),
  );
  const query = search.trim().toLowerCase();
  const filteredApps = query
    ? sortedApps.filter(
        (a) =>
          a.name.toLowerCase().includes(query) ||
          a.category.toLowerCase().includes(query),
      )
    : showAllApps
      ? sortedApps
      : sortedApps.slice(0, 4);
  const hiddenCount = Math.max(0, sortedApps.length - 4);

  const builtInPresets = presets.filter((p) => p.category === 'built-in');
  const customPresets = presets.filter((p) => p.category === 'custom');
  const swiftFiles = generateSwiftPackageFiles(apps, devices, presets);
  const activeSwiftFile = swiftFiles[swiftFileIndex] ?? swiftFiles[0];

  const handleOpenAppPanel = (appId: string) => {
    if (drawer === 'app' && selectedAppId === appId) {
      onChangeDrawer('none');
      return;
    }
    onSelectApp(appId);
    onChangeDrawer('app');
  };

  const handleSavePreset = (e: React.FormEvent) => {
    e.preventDefault();
    if (!selectedApp) return;
    const check = isValidPresetName(presetName, presets);
    if (!check.valid) {
      setPresetError(check.error ?? 'Invalid preset name.');
      return;
    }
    onSaveCustomPreset(selectedApp.id, presetName.trim());
    setPresetName('');
    setPresetError(null);
  };

  const handleCreateVirtual = (e: React.FormEvent) => {
    e.preventDefault();
    const check = isValidDeviceName(virtualName, devices);
    if (!check.valid) {
      setVirtualError(check.error ?? 'Enter a valid bus name.');
      return;
    }
    const slug = virtualName.trim().toLowerCase().replace(/[^a-z0-9]+/g, '-');
    onAddVirtualDevice({
      id: `virtual-${slug || 'bus'}-${Date.now()}`,
      name: virtualName.trim(),
      kind: 'virtual',
      transport: 'Virtual Driver',
      sampleRate: 48000,
      bitDepth: 32,
      channels: virtualChannels,
      volume: 100,
      muted: false,
      balance: 0,
      magicBoost: false,
      connected: true,
      isVirtual: true,
      hasHardwareVolume: false,
      softwareVolumeOverride: true,
    });
    setVirtualName('');
    setVirtualError(null);
  };

  const handleCopySwift = async () => {
    try {
      await navigator.clipboard.writeText(activeSwiftFile.content);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1600);
    } catch {
      // Ignore clipboard failures
    }
  };

  const handleDownloadSwift = () => {
    const blob = new Blob([activeSwiftFile.content], { type: 'text/plain;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = activeSwiftFile.filename;
    a.click();
    URL.revokeObjectURL(url);
  };

  const handleDownloadBootstrapScript = () => {
    const scriptParts = [
      '#!/usr/bin/env bash',
      'set -euo pipefail',
      'mkdir -p ToneTap/Sources/ToneTap',
    ];
    for (const file of swiftFiles) {
      const marker = `EOF_${file.filename.replace(/[^A-Z0-9]/gi, '_').toUpperCase()}`;
      scriptParts.push(`cat << '${marker}' > "ToneTap/${file.path}"\n${file.content}\n${marker}`);
    }
    scriptParts.push(
      'chmod +x ToneTap/build-app.sh',
      'echo "ToneTap macOS 26+/27+ project created in ./ToneTap. Run: cd ToneTap && bash build-app.sh && open ToneTap.app"',
    );
    const blob = new Blob([scriptParts.join('\n\n') + '\n'], { type: 'text/x-shellscript' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'create-tonetap-macos.sh';
    a.click();
    URL.revokeObjectURL(url);
  };

  const anySolo = apps.some((a) => a.solo);

  return (
    <div
      id="tonetap-menubar-popover"
      role="dialog"
      aria-label="ToneTap Sound Control"
      className="relative z-40 mt-2 mr-3 sm:mr-4 ml-auto flex flex-col-reverse lg:flex-row items-end lg:items-start justify-end gap-2.5 max-w-[calc(100vw-24px)]"
    >
      {/* Attached Left Panel: Per-App (Routing + EQ), Devices/Interfaces, or macOS 27 Export */}
      {drawer !== 'none' && (
        <aside
          aria-label={
            drawer === 'app' && selectedApp
              ? `${selectedApp.name} routing and equalizer`
              : drawer === 'devices'
                ? 'Audio interfaces and virtual buses'
                : 'macOS 26+ companion package'
          }
          className={`w-[calc(100vw-24px)] ${
            drawer === 'app' ? 'lg:w-[480px]' : 'lg:w-[520px]'
          } max-h-[calc(100vh-56px)] flex flex-col rounded-[16px] border border-black/[0.14] dark:border-white/[0.14] bg-white/92 dark:bg-[#171920]/92 backdrop-blur-3xl shadow-[0_24px_64px_rgba(0,0,0,0.28)] dark:shadow-[0_28px_72px_rgba(0,0,0,0.68)] overflow-hidden text-slate-900 dark:text-slate-100`}
        >
          {/* Panel Header */}
          <div className="flex items-center justify-between gap-2 px-4 py-2.5 border-b border-black/[0.07] dark:border-white/[0.08] shrink-0">
            {drawer === 'app' && selectedApp ? (
              <div className="flex items-center gap-2.5 min-w-0">
                <AppGlyph
                  glyph={selectedApp.glyph}
                  accentHex={selectedApp.accentHex}
                  name={selectedApp.name}
                  size="sm"
                />
                <div className="min-w-0">
                  <h2 className="text-[13.5px] font-semibold truncate leading-tight">
                    {selectedApp.name}
                  </h2>
                  <p className="text-[10.5px] text-slate-500 dark:text-slate-400 truncate leading-tight">
                    Routing & 10-band equalizer
                  </p>
                </div>
              </div>
            ) : (
              <h2 className="text-[13.5px] font-semibold">
                {drawer === 'devices' ? 'Audio Interfaces & Buses' : 'macOS 26+ / 27+ Companion'}
              </h2>
            )}

            <button
              type="button"
              onClick={() => onChangeDrawer('none')}
              aria-label="Close side panel"
              className="h-6.5 w-6.5 inline-flex items-center justify-center rounded-md text-slate-500 hover:text-slate-900 dark:text-slate-400 dark:hover:text-white hover:bg-black/[0.06] dark:hover:bg-white/[0.08] transition-colors shrink-0"
            >
              <X className="h-3.5 w-3.5" />
            </button>
          </div>

          {/* Panel Body */}
          <div className="overflow-y-auto thin-scroll divide-y divide-black/[0.07] dark:divide-white/[0.08]">
            {/* UNIFIED PER-APP PANEL: ROUTING + EQ */}
            {drawer === 'app' && selectedApp && (
              <>
                {/* 1. ROUTING SECTION */}
                <section className="px-3.5 py-2.5 space-y-2" aria-label={`Routing for ${selectedApp.name}`}>
                  <div className="flex items-center justify-between gap-2">
                    <h3 className="text-[11px] font-semibold tracking-wide text-slate-500 dark:text-slate-400">
                      Routing
                    </h3>
                    <div className="flex items-center gap-1">
                      <button
                        type="button"
                        onClick={() => onToggleAudition(selectedApp.id)}
                        aria-pressed={auditioningAppId === selectedApp.id}
                        className={`h-6.5 px-2.5 inline-flex items-center gap-1 rounded-md text-[11px] font-medium transition-colors ${
                          auditioningAppId === selectedApp.id
                            ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                            : 'border border-black/[0.1] dark:border-white/[0.1] hover:bg-black/[0.04] dark:hover:bg-white/[0.06]'
                        }`}
                      >
                        {auditioningAppId === selectedApp.id ? (
                          <Square className="h-2.5 w-2.5 fill-current" />
                        ) : (
                          <Play className="h-2.5 w-2.5 fill-current" />
                        )}
                        <span>{auditioningAppId === selectedApp.id ? 'Stop' : 'Listen'}</span>
                      </button>

                      <button
                        type="button"
                        onClick={() => onUpdateApp(selectedApp.id, { pinned: !selectedApp.pinned })}
                        aria-label={selectedApp.pinned ? `Unpin ${selectedApp.name}` : `Pin ${selectedApp.name}`}
                        aria-pressed={selectedApp.pinned}
                        className={`h-6.5 w-6.5 inline-flex items-center justify-center rounded-md transition-colors ${
                          selectedApp.pinned
                            ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF]'
                            : 'text-slate-400 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                        }`}
                        title="Pin to top of app list"
                      >
                        <Pin className="h-3 w-3" />
                      </button>

                      <button
                        type="button"
                        onClick={() => {
                          onRemoveApp(selectedApp.id);
                          onChangeDrawer('none');
                        }}
                        aria-label={`Remove ${selectedApp.name}`}
                        className="h-6.5 w-6.5 inline-flex items-center justify-center rounded-md text-slate-400 hover:text-red-500 hover:bg-red-500/10 transition-colors"
                        title="Remove app"
                      >
                        <Trash2 className="h-3 w-3" />
                      </button>
                    </div>
                  </div>

                  {/* Output device dropdown */}
                  <div className="space-y-1">
                    <label htmlFor="ss-app-output" className="sr-only">
                      Output device for {selectedApp.name}
                    </label>
                    <div className="relative">
                      <select
                        id="ss-app-output"
                        aria-label={`Output device for ${selectedApp.name}`}
                        value={selectedApp.outputDeviceId}
                        onChange={(e) =>
                          onUpdateApp(selectedApp.id, { outputDeviceId: e.target.value })
                        }
                        className="w-full h-9 appearance-none pl-3 pr-8 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-black/[0.02] dark:bg-white/[0.04] hover:bg-black/[0.04] dark:hover:bg-white/[0.07] text-[12.5px] font-medium focus:outline-none focus:ring-2 focus:ring-[#0A66E6] cursor-pointer transition-colors"
                      >
                        <option value="default" className="bg-white dark:bg-[#171920]">
                          System Default ({activeOutput?.name ?? 'Default'})
                        </option>
                        {outputDevices.map((device) => {
                          const swVol = deviceUsesSoftwareVolume(device);
                          return (
                            <option
                              key={device.id}
                              value={device.id}
                              className="bg-white dark:bg-[#171920]"
                            >
                              {device.name} · {device.transport} ({swVol ? 'Software Vol' : 'Hardware'})
                            </option>
                          );
                        })}
                      </select>
                      <ChevronDown className="h-3.5 w-3.5 text-slate-400 pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2" />
                    </div>
                  </div>

                  {/* Quick Per-App Signal Options */}
                  <div className="flex flex-wrap items-center justify-between gap-2 pt-1">
                    <div className="flex items-center gap-1.5 text-[11px]">
                      <button
                        type="button"
                        onClick={() =>
                          onUpdateApp(selectedApp.id, {
                            overdriveEnabled: !selectedApp.overdriveEnabled,
                            volume:
                              selectedApp.overdriveEnabled && selectedApp.volume > 100
                                ? 100
                                : selectedApp.volume,
                          })
                        }
                        aria-pressed={selectedApp.overdriveEnabled}
                        className={`px-2.5 py-1 rounded-md font-medium transition-colors ${
                          selectedApp.overdriveEnabled
                            ? 'bg-amber-500/15 text-amber-700 dark:text-amber-300'
                            : 'bg-black/[0.05] dark:bg-white/[0.06] text-slate-500'
                        }`}
                      >
                        Overdrive {selectedApp.overdriveEnabled ? `${system.overdriveCap}%` : 'Off'}
                      </button>

                      <button
                        type="button"
                        onClick={() =>
                          onUpdateApp(selectedApp.id, {
                            effects: {
                              ...selectedApp.effects,
                              magicBoost: !selectedApp.effects.magicBoost,
                            },
                          })
                        }
                        aria-pressed={selectedApp.effects.magicBoost}
                        className={`px-2.5 py-1 rounded-md font-medium transition-colors ${
                          selectedApp.effects.magicBoost
                            ? 'bg-[#0A66E6]/14 text-[#0A66E6] dark:bg-[#3B8EFF]/22 dark:text-[#7BB4FF]'
                            : 'bg-black/[0.05] dark:bg-white/[0.06] text-slate-500'
                        }`}
                      >
                        Magic Boost
                      </button>

                      <button
                        type="button"
                        onClick={() => onUpdateApp(selectedApp.id, { solo: !selectedApp.solo })}
                        aria-pressed={selectedApp.solo}
                        className={`px-2.5 py-1 rounded-md font-medium transition-colors ${
                          selectedApp.solo
                            ? 'bg-amber-500 text-white'
                            : 'bg-black/[0.05] dark:bg-white/[0.06] text-slate-500'
                        }`}
                      >
                        Solo
                      </button>
                    </div>

                    <span className="text-[11px] font-mono tabular-nums text-slate-500 dark:text-slate-400">
                      {selectedApp.muted
                        ? `Muted (${selectedApp.volume}%)`
                        : `${selectedApp.volume}% · ${formatVolumeDb(selectedApp.volume, false)}`}
                    </span>
                  </div>
                </section>

                {/* 2. EQUALIZER SECTION */}
                <section className="px-3.5 py-2.5 space-y-2" aria-label={`Equalizer for ${selectedApp.name}`}>
                  <div className="flex items-center justify-between gap-2">
                    <h3 className="text-[11px] font-semibold tracking-wide text-slate-500 dark:text-slate-400">
                      10-Band Equalizer
                    </h3>
                    <div className="flex items-center gap-1.5">
                      <button
                        type="button"
                        onClick={() => onResetAppEq(selectedApp.id)}
                        aria-label="Flatten equalizer"
                        className="h-6 px-2 inline-flex items-center gap-1 rounded-md border border-black/[0.1] dark:border-white/[0.1] text-[11px] text-slate-600 dark:text-slate-300 hover:bg-black/[0.04] dark:hover:bg-white/[0.06]"
                      >
                        <RotateCcw className="h-3 w-3" />
                        <span>Flat</span>
                      </button>
                      <button
                        type="button"
                        onClick={() =>
                          onUpdateApp(selectedApp.id, {
                            effects: {
                              ...selectedApp.effects,
                              eqEnabled: !selectedApp.effects.eqEnabled,
                            },
                          })
                        }
                        aria-pressed={selectedApp.effects.eqEnabled}
                        className={`h-6 px-2.5 rounded-md text-[11px] font-medium transition-colors ${
                          selectedApp.effects.eqEnabled
                            ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                            : 'bg-black/[0.06] dark:bg-white/[0.08] text-slate-600 dark:text-slate-300'
                        }`}
                      >
                        {selectedApp.effects.eqEnabled ? 'EQ On' : 'Bypass'}
                      </button>
                    </div>
                  </div>

                  {/* Interactive Response Curve */}
                  <div className="rounded-xl bg-black/[0.03] dark:bg-black/30 border border-black/[0.06] dark:border-white/[0.07] p-1.5">
                    <EqCurve
                      bands={selectedApp.bands}
                      preampDb={selectedApp.preampDb}
                      enabled={selectedApp.effects.eqEnabled}
                      highPassHz={selectedApp.effects.highPassHz}
                      spectrumBars={auditioningAppId === selectedApp.id ? spectrumBars : undefined}
                      slim
                      onBandChange={(idx, db) => onUpdateAppBand(selectedApp.id, idx, db)}
                    />
                  </div>

                  {/* 10 Vertical Band Faders + Preamp */}
                  <div className="overflow-x-auto thin-scroll pb-0.5">
                    <div className="grid grid-cols-11 gap-1 min-w-[440px]">
                      <div className="flex flex-col items-center gap-0.5 pr-1 border-r border-black/[0.08] dark:border-white/[0.08]">
                        <span
                          className={`text-[9.5px] font-mono tabular-nums whitespace-nowrap ${
                            Math.abs(selectedApp.preampDb) > 0.1
                              ? 'text-slate-600 dark:text-slate-300 font-medium'
                              : 'text-slate-500'
                          }`}
                        >
                          {selectedApp.preampDb > 0
                            ? `+${selectedApp.preampDb}`
                            : selectedApp.preampDb}
                        </span>
                        <input
                          type="range"
                          min={-12}
                          max={12}
                          step={0.5}
                          value={selectedApp.preampDb}
                          aria-label="Preamp gain in decibels"
                          onChange={(e) =>
                            onUpdateApp(selectedApp.id, { preampDb: Number(e.target.value) })
                          }
                          onDoubleClick={() => onUpdateApp(selectedApp.id, { preampDb: 0 })}
                          className="eq-slider-vertical !h-24"
                        />
                        <span className="text-[9.5px] font-medium text-slate-500">Pre</span>
                      </div>

                      {EQ_BAND_FREQUENCIES.map((freq, idx) => (
                        <div key={freq} className="flex flex-col items-center gap-0.5">
                          <span
                            className={`text-[9.5px] font-mono tabular-nums whitespace-nowrap ${
                              Math.abs(selectedApp.bands[idx]) > 0.1
                                ? 'text-[#0A66E6] dark:text-[#5CA1FF] font-semibold'
                                : 'text-slate-500'
                            }`}
                          >
                            {selectedApp.bands[idx] > 0
                              ? `+${selectedApp.bands[idx]}`
                              : selectedApp.bands[idx]}
                          </span>
                          <input
                            type="range"
                            min={-12}
                            max={12}
                            step={0.5}
                            value={selectedApp.bands[idx]}
                            aria-label={`${formatFrequencyShort(freq)} Hz equalizer band`}
                            onChange={(e) =>
                              onUpdateAppBand(
                                selectedApp.id,
                                idx as EqBandIndex,
                                Number(e.target.value),
                              )
                            }
                            onDoubleClick={() =>
                              onUpdateAppBand(selectedApp.id, idx as EqBandIndex, 0)
                            }
                            className="eq-slider-vertical !h-24"
                          />
                          <span className="text-[9.5px] font-mono text-slate-500">
                            {formatFrequencyShort(freq)}
                          </span>
                        </div>
                      ))}
                    </div>
                  </div>

                  {/* Presets Dropdown & Save Custom */}
                  <div className="space-y-2 pt-2 border-t border-black/[0.06] dark:border-white/[0.07]">
                    <div className="flex items-center gap-2">
                      <label
                        htmlFor="ss-eq-preset"
                        className="text-[11px] font-medium text-slate-500 dark:text-slate-400 shrink-0"
                      >
                        Preset
                      </label>
                      <div className="relative flex-1 min-w-0">
                        <select
                          id="ss-eq-preset"
                          aria-label={`Equalizer preset for ${selectedApp.name}`}
                          value={
                            presets.some((p) => p.id === selectedApp.presetId)
                              ? selectedApp.presetId
                              : '__custom__'
                          }
                          onChange={(e) => {
                            if (e.target.value !== '__custom__') {
                              onApplyPreset(selectedApp.id, e.target.value);
                            }
                          }}
                          className="w-full h-8 appearance-none pl-2.5 pr-7 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-black/[0.02] dark:bg-white/[0.04] hover:bg-black/[0.04] dark:hover:bg-white/[0.07] text-[12px] font-medium focus:outline-none focus:ring-2 focus:ring-[#0A66E6] cursor-pointer transition-colors"
                        >
                          {!presets.some((p) => p.id === selectedApp.presetId) && (
                            <option value="__custom__" disabled className="bg-white dark:bg-[#171920]">
                              Custom (Modified)
                            </option>
                          )}
                          {customPresets.length > 0 && (
                            <optgroup label="Custom Presets" className="bg-white dark:bg-[#171920]">
                              {customPresets.map((p) => (
                                <option
                                  key={p.id}
                                  value={p.id}
                                  className="bg-white dark:bg-[#171920]"
                                >
                                  {p.name}
                                </option>
                              ))}
                            </optgroup>
                          )}
                          <optgroup label="Built-in Presets" className="bg-white dark:bg-[#171920]">
                            {builtInPresets.map((p) => (
                              <option
                                key={p.id}
                                value={p.id}
                                className="bg-white dark:bg-[#171920]"
                              >
                                {p.name}
                              </option>
                            ))}
                          </optgroup>
                        </select>
                        <ChevronDown className="h-3.5 w-3.5 text-slate-400 pointer-events-none absolute right-2 top-1/2 -translate-y-1/2" />
                      </div>

                      {customPresets.some((p) => p.id === selectedApp.presetId) && (
                        <button
                          type="button"
                          onClick={() => onDeleteCustomPreset(selectedApp.presetId)}
                          aria-label="Delete selected custom preset"
                          title="Delete selected custom preset"
                          className="h-8 w-8 inline-flex items-center justify-center rounded-lg border border-black/[0.1] dark:border-white/[0.12] text-slate-400 hover:text-red-500 hover:border-red-500/40 hover:bg-red-500/10 transition-colors shrink-0"
                        >
                          <Trash2 className="h-3.5 w-3.5" />
                        </button>
                      )}
                    </div>

                    <form onSubmit={handleSavePreset} className="flex items-center gap-2">
                      <label htmlFor="ss-preset-name" className="sr-only">
                        Save Current Curve as Preset
                      </label>
                      <input
                        id="ss-preset-name"
                        type="text"
                        value={presetName}
                        onChange={(e) => {
                          setPresetName(e.target.value);
                          if (presetError) setPresetError(null);
                        }}
                        placeholder="Save curve as preset..."
                        className="flex-1 min-w-0 h-7 px-2.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-transparent text-[11.5px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6]"
                      />
                      <button
                        type="submit"
                        className="h-7 px-2.5 inline-flex items-center gap-1 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] text-white text-[11.5px] font-medium whitespace-nowrap shrink-0"
                      >
                        <Save className="h-3 w-3" />
                        <span>Save</span>
                      </button>
                    </form>
                    {presetError && <p className="text-[11px] text-red-500">{presetError}</p>}
                  </div>

                  {/* HPF & Per-App Pan */}
                  <div className="grid grid-cols-2 gap-3 pt-1.5 border-t border-black/[0.06] dark:border-white/[0.07]">
                    <div className="space-y-1">
                      <div className="flex justify-between text-[11px]">
                        <span className="text-slate-500 dark:text-slate-400">High-Pass</span>
                        <span className="font-mono tabular-nums">
                          {selectedApp.effects.highPassHz <= 20
                            ? 'Off'
                            : `${selectedApp.effects.highPassHz} Hz`}
                        </span>
                      </div>
                      <FaderSlider
                        min={20}
                        max={240}
                        step={5}
                        value={selectedApp.effects.highPassHz}
                        label={`${selectedApp.name} high-pass filter`}
                        compact
                        onChange={(highPassHz) =>
                          onUpdateApp(selectedApp.id, {
                            effects: { ...selectedApp.effects, highPassHz },
                          })
                        }
                      />
                    </div>

                    <div className="space-y-1">
                      <div className="flex justify-between text-[11px]">
                        <span className="text-slate-500 dark:text-slate-400">App Pan</span>
                        <span className="font-mono tabular-nums">
                          {formatBalance(selectedApp.effects.stereoPan)}
                        </span>
                      </div>
                      <FaderSlider
                        min={-100}
                        max={100}
                        step={5}
                        value={Math.round(selectedApp.effects.stereoPan * 100)}
                        label={`${selectedApp.name} stereo pan`}
                        compact
                        onChange={(pan) =>
                          onUpdateApp(selectedApp.id, {
                            effects: { ...selectedApp.effects, stereoPan: pan / 100 },
                          })
                        }
                      />
                    </div>
                  </div>
                </section>
              </>
            )}

            {/* AUDIO INTERFACES & VIRTUAL BUSES PANEL */}
            {drawer === 'devices' && (
              <div className="p-4 space-y-4">
                <p className="text-[12px] text-slate-500 dark:text-slate-400 leading-relaxed">
                  External USB interfaces like the <strong className="text-slate-800 dark:text-slate-200 font-medium">M-Audio AIR 192|4</strong> do not expose macOS hardware volume controls. Enable <strong className="text-slate-800 dark:text-slate-200 font-medium">Software Volume</strong> to route system volume, mute, and L/R balance through ToneTap&apos;s CoreAudio Process Tap.
                </p>

                <div className="divide-y divide-black/[0.06] dark:divide-white/[0.07] rounded-xl border border-black/[0.08] dark:border-white/[0.08]">
                  {outputDevices.map((device) => {
                    const swVol = deviceUsesSoftwareVolume(device);
                    const routedCount = countAppsRoutedToDevice(
                      device.id,
                      apps,
                      system.defaultOutputId,
                    );
                    const isDefault = device.id === system.defaultOutputId;
                    return (
                      <div key={device.id} className="p-3 space-y-2">
                        <div className="flex items-start justify-between gap-2">
                          <div className="flex items-center gap-2 min-w-0">
                            <Usb className="h-3.5 w-3.5 text-slate-500 shrink-0" />
                            <div className="min-w-0">
                              <div className="text-[12.5px] font-semibold truncate">
                                {device.name}
                              </div>
                              <div className="text-[10.5px] text-slate-500 dark:text-slate-400 tabular-nums">
                                {device.transport} · {device.channels}ch · {routedCount} {routedCount === 1 ? 'app' : 'apps'}
                                {isDefault ? ' · Default' : ''}
                              </div>
                            </div>
                          </div>

                          <div className="flex items-center gap-1.5 shrink-0">
                            <select
                              aria-label={`Sample rate for ${device.name}`}
                              value={device.sampleRate}
                              onChange={(e) =>
                                onUpdateDevice(device.id, {
                                  sampleRate: Number(e.target.value) as SampleRate,
                                })
                              }
                              className="h-6.5 px-1.5 rounded border border-black/[0.1] dark:border-white/[0.1] bg-white dark:bg-[#1E222B] text-[11px] font-mono"
                            >
                              {SAMPLE_RATES.map((sr) => (
                                <option key={sr} value={sr}>
                                  {formatSampleRate(sr)}
                                </option>
                              ))}
                            </select>

                            {device.isVirtual && device.id !== 'blackhole-2ch' && (
                              <button
                                type="button"
                                onClick={() => onRemoveDevice(device.id)}
                                aria-label={`Remove virtual device ${device.name}`}
                                className="h-6.5 w-6.5 inline-flex items-center justify-center rounded text-slate-400 hover:text-red-500"
                              >
                                <Trash2 className="h-3.5 w-3.5" />
                              </button>
                            )}
                          </div>
                        </div>

                        <div className="flex items-center justify-between gap-2 text-[11px]">
                          <label className="inline-flex items-center gap-2 cursor-pointer text-slate-600 dark:text-slate-300">
                            <input
                              type="checkbox"
                              checked={Boolean(swVol)}
                              onChange={(e) =>
                                onUpdateDevice(device.id, {
                                  softwareVolumeOverride: e.target.checked,
                                })
                              }
                              className="h-3.5 w-3.5 accent-[#0A66E6]"
                            />
                            <span>
                              {device.hasHardwareVolume === false
                                ? 'Software volume active (no hardware control)'
                                : 'Force software volume override'}
                            </span>
                          </label>

                          {!isDefault && (
                            <button
                              type="button"
                              onClick={() => onUpdateSystem({ defaultOutputId: device.id })}
                              className="font-medium text-[#0A66E6] dark:text-[#5CA1FF] hover:underline whitespace-nowrap shrink-0"
                            >
                              Set default
                            </button>
                          )}
                        </div>
                      </div>
                    );
                  })}
                </div>

                <form
                  onSubmit={handleCreateVirtual}
                  className="pt-2 border-t border-black/[0.07] dark:border-white/[0.08] space-y-2"
                >
                  <div className="text-[11.5px] font-semibold text-slate-500 dark:text-slate-400">
                    Add Virtual Output Bus
                  </div>
                  <div className="flex items-center gap-2">
                    <input
                      type="text"
                      value={virtualName}
                      onChange={(e) => {
                        setVirtualName(e.target.value);
                        if (virtualError) setVirtualError(null);
                      }}
                      placeholder="e.g. Stream Mix 2ch"
                      aria-label="Virtual bus name"
                      className="flex-1 min-w-0 h-8 px-2.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-transparent text-[12px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6]"
                    />
                    <select
                      aria-label="Channel count"
                      value={virtualChannels}
                      onChange={(e) => setVirtualChannels(Number(e.target.value))}
                      className="h-8 px-2 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-white dark:bg-[#171920] text-[12px]"
                    >
                      <option value={2}>2ch</option>
                      <option value={4}>4ch</option>
                      <option value={8}>8ch</option>
                    </select>
                    <button
                      type="submit"
                      className="h-8 px-3 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] text-white text-[12px] font-medium whitespace-nowrap shrink-0"
                    >
                      Add
                    </button>
                  </div>
                  {virtualError && <p className="text-[11px] text-red-500">{virtualError}</p>}
                </form>
              </div>
            )}

            {/* macOS 27 EXPORT & PREFERENCES PANEL */}
            {drawer === 'macos' && (
              <div className="p-4 space-y-4">
                <div className="flex items-start justify-between gap-2">
                  <p className="text-[12px] text-slate-500 dark:text-slate-400">
                    Swift 6 package for <strong>macOS 26+ & 27+</strong> with live running-app detection, CoreAudio devices, <span className="font-mono text-[11px]">AudioHardwareCreateProcessTap</span>, external USB software volume (M-Audio AIR 192|4), and global L/R balance.
                  </p>
                  <button
                    type="button"
                    onClick={handleDownloadBootstrapScript}
                    className="h-7.5 px-2.5 inline-flex items-center gap-1 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] text-white text-[11.5px] font-medium whitespace-nowrap shrink-0"
                  >
                    <Download className="h-3 w-3" />
                    <span>Export</span>
                  </button>
                </div>

                <div className="grid grid-cols-2 gap-3 p-3 rounded-xl bg-black/[0.025] dark:bg-white/[0.03] border border-black/[0.06] dark:border-white/[0.07] text-[12px]">
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-slate-600 dark:text-slate-300">Overdrive cap</span>
                    <div className="inline-flex p-0.5 rounded bg-black/[0.06] dark:bg-white/[0.08]">
                      {([200, 400] as const).map((cap) => (
                        <button
                          key={cap}
                          type="button"
                          onClick={() => onUpdateSystem({ overdriveCap: cap })}
                          className={`px-1.5 py-0.5 rounded text-[10.5px] font-mono ${
                            system.overdriveCap === cap
                              ? 'bg-white dark:bg-[#252A36] font-semibold shadow-sm'
                              : 'text-slate-500'
                          }`}
                        >
                          {cap}%
                        </button>
                      ))}
                    </div>
                  </div>

                  <label className="flex items-center justify-between gap-2 cursor-pointer">
                    <span className="text-slate-600 dark:text-slate-300">Show meters</span>
                    <input
                      type="checkbox"
                      checked={system.showMenuBarMeters}
                      onChange={(e) => onUpdateSystem({ showMenuBarMeters: e.target.checked })}
                      className="h-3.5 w-3.5 accent-[#0A66E6]"
                    />
                  </label>
                </div>

                <div className="space-y-2">
                  <div className="flex items-center gap-1 overflow-x-auto thin-scroll">
                    {swiftFiles.map((file, idx) => (
                      <button
                        key={file.filename}
                        type="button"
                        onClick={() => setSwiftFileIndex(idx)}
                        className={`px-2 py-1 rounded text-[11px] font-mono whitespace-nowrap shrink-0 transition-colors ${
                          idx === swiftFileIndex
                            ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF] font-semibold'
                            : 'text-slate-500 hover:bg-black/[0.04] dark:hover:bg-white/[0.06]'
                        }`}
                      >
                        {file.filename}
                      </button>
                    ))}
                  </div>

                  <div className="flex items-center justify-between text-[11px] text-slate-500">
                    <span className="truncate">{activeSwiftFile.path}</span>
                    <div className="flex items-center gap-1.5 shrink-0">
                      <button
                        type="button"
                        onClick={handleCopySwift}
                        className="inline-flex items-center gap-1 px-2 py-0.5 rounded border border-black/[0.1] dark:border-white/[0.1] hover:bg-black/[0.04] dark:hover:bg-white/[0.06]"
                      >
                        {copied ? <Check className="h-3 w-3 text-emerald-500" /> : <Copy className="h-3 w-3" />}
                        <span>{copied ? 'Copied' : 'Copy'}</span>
                      </button>
                      <button
                        type="button"
                        onClick={handleDownloadSwift}
                        className="inline-flex items-center gap-1 px-2 py-0.5 rounded border border-black/[0.1] dark:border-white/[0.1] hover:bg-black/[0.04] dark:hover:bg-white/[0.06]"
                      >
                        <Download className="h-3 w-3" />
                        <span>File</span>
                      </button>
                    </div>
                  </div>

                  <pre className="p-3 rounded-xl text-[11px] leading-relaxed font-mono overflow-x-auto max-h-[280px] thin-scroll bg-[#0D1016] text-slate-200">
                    <code>{activeSwiftFile.content}</code>
                  </pre>
                </div>

                <div className="pt-2 border-t border-black/[0.07] dark:border-white/[0.08] flex justify-end">
                  <button
                    type="button"
                    onClick={onResetDefaults}
                    className="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-md text-[11.5px] text-slate-500 hover:text-red-500 transition-colors"
                  >
                    <RotateCcw className="h-3 w-3" />
                    <span>Reset defaults</span>
                  </button>
                </div>
              </div>
            )}
          </div>
        </aside>
      )}

      {/* Primary Ultra-Compact SoundSource Popover (~336px wide, ~1/6 screen footprint) */}
      <div className="w-[calc(100vw-24px)] sm:w-[336px] shrink-0 max-h-[calc(100vh-56px)] flex flex-col rounded-[16px] border border-black/[0.14] dark:border-white/[0.15] bg-white/92 dark:bg-[#171920]/92 backdrop-blur-3xl shadow-[0_24px_64px_rgba(0,0,0,0.28)] dark:shadow-[0_28px_76px_rgba(0,0,0,0.72)] overflow-hidden text-slate-900 dark:text-slate-100">
        {/* Compact Header */}
        <div className="flex items-center justify-between px-3.5 py-2.5 border-b border-black/[0.07] dark:border-white/[0.08] shrink-0">
          <div className="flex items-center gap-2 min-w-0">
            <span className="h-4.5 w-4.5 rounded-[5px] bg-[#0A66E6] dark:bg-[#3B8EFF] flex items-center justify-center text-white shrink-0">
              <SlidersHorizontal className="h-2.5 w-2.5" strokeWidth={2.5} />
            </span>
            <h1 className="text-[13px] font-semibold tracking-tight truncate">ToneTap</h1>
          </div>

          <button
            type="button"
            onClick={onOpenAddApp}
            aria-label="Add application"
            title="Add application"
            className="h-6.5 px-2 inline-flex items-center gap-1 rounded-md text-[11px] font-medium text-slate-500 hover:text-slate-900 dark:text-slate-400 dark:hover:text-white hover:bg-black/[0.06] dark:hover:bg-white/[0.09] transition-colors"
          >
            <Plus className="h-3.5 w-3.5" />
            <span>Add</span>
          </button>
        </div>

        {/* Scrollable Compact Body */}
        <div className="overflow-y-auto thin-scroll divide-y divide-black/[0.06] dark:divide-white/[0.07]">
          {/* SYSTEM Section (Output + Global L/R Balance + collapsible Input & FX) */}
          <section className="px-3.5 py-2.5 space-y-2" aria-label="System audio">
            <button
              type="button"
              onClick={() => setShowSystemDetails((prev) => !prev)}
              aria-expanded={showSystemDetails}
              className="w-full flex items-center justify-between text-[10.5px] font-semibold tracking-wide text-slate-500 dark:text-slate-400 hover:text-slate-800 dark:hover:text-slate-200 transition-colors"
            >
              <span>System Output</span>
              <span className="inline-flex items-center gap-0.5 font-medium normal-case">
                <span>{showSystemDetails ? 'Less' : 'Input & FX'}</span>
                {showSystemDetails ? (
                  <ChevronDown className="h-3 w-3" />
                ) : (
                  <ChevronRight className="h-3 w-3" />
                )}
              </span>
            </button>

            {activeOutput && (
              <div className="space-y-2">
                <div className="space-y-1">
                  <div className="flex items-center justify-between gap-2">
                    <div className="flex items-center gap-1.5 min-w-0 flex-1">
                      <Headphones className="h-3.5 w-3.5 text-slate-500 dark:text-slate-400 shrink-0" />
                      <label htmlFor="ss-sys-output" className="sr-only">
                        System output device
                      </label>
                      <div className="relative flex-1 min-w-0">
                        <select
                          id="ss-sys-output"
                          value={activeOutput.id}
                          onChange={(e) => onUpdateSystem({ defaultOutputId: e.target.value })}
                          className="w-full appearance-none pr-5 text-[12px] font-medium bg-transparent focus:outline-none truncate cursor-pointer"
                        >
                          {outputDevices.map((d) => (
                            <option key={d.id} value={d.id} className="bg-white dark:bg-[#171920]">
                              {d.name}
                            </option>
                          ))}
                        </select>
                        <ChevronDown className="h-3 w-3 text-slate-400 pointer-events-none absolute right-0 top-1/2 -translate-y-1/2" />
                      </div>
                    </div>
                    <span className="text-[11px] font-mono tabular-nums text-slate-600 dark:text-slate-300 shrink-0">
                      {activeOutput.muted ? 'Muted' : `${activeOutput.volume}%`}
                    </span>
                  </div>

                  {/* Subtle unboxed mode metadata for external soundcards */}
                  <div className="pl-5 text-[10px] text-slate-500 dark:text-slate-400">
                    {usesSoftwareVol ? 'Software volume active' : 'Hardware volume'} ·{' '}
                    {formatSampleRate(activeOutput.sampleRate)} · {activeOutput.bitDepth}-bit
                  </div>

                  <div className="flex items-center gap-2">
                    <button
                      type="button"
                      onClick={() =>
                        onUpdateDevice(activeOutput.id, { muted: !activeOutput.muted })
                      }
                      aria-label={activeOutput.muted ? 'Unmute system output' : 'Mute system output'}
                      className={`h-5.5 w-5.5 inline-flex items-center justify-center rounded transition-colors shrink-0 ${
                        activeOutput.muted
                          ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                          : 'text-slate-500 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                      }`}
                    >
                      {activeOutput.muted ? (
                        <VolumeX className="h-3.5 w-3.5" />
                      ) : (
                        <Volume2 className="h-3.5 w-3.5" />
                      )}
                    </button>
                    <FaderSlider
                      value={activeOutput.volume}
                      max={100}
                      muted={activeOutput.muted}
                      label="System output volume"
                      compact
                      onChange={(volume) =>
                        onUpdateDevice(activeOutput.id, { volume, muted: volume === 0 })
                      }
                    />
                  </div>
                </div>

                {/* Global L/R Balance Control */}
                <div className="space-y-0.5 pt-0.5">
                  <div className="flex items-center justify-between text-[10.5px]">
                    <span className="text-slate-500 dark:text-slate-400">Global Balance</span>
                    <button
                      type="button"
                      onClick={() => onUpdateDevice(activeOutput.id, { balance: 0 })}
                      title="Click to center balance"
                      aria-label={`Reset global balance (${formatBalance(activeOutput.balance)})`}
                      className={`font-mono tabular-nums transition-colors ${
                        Math.abs(activeOutput.balance) >= 0.02
                          ? 'text-[#0A66E6] dark:text-[#5CA1FF] font-medium hover:underline'
                          : 'text-slate-500 dark:text-slate-400'
                      }`}
                    >
                      {formatBalance(activeOutput.balance)}
                    </button>
                  </div>
                  <div className="flex items-center gap-2">
                    <span className="text-[10px] font-mono text-slate-400 w-3 text-center select-none">
                      L
                    </span>
                    <div className="relative flex-1 flex items-center">
                      <span
                        className="absolute left-1/2 -translate-x-1/2 h-2.5 w-[1.5px] rounded-full bg-slate-400/70 dark:bg-white/35 pointer-events-none"
                        aria-hidden="true"
                      />
                      <input
                        type="range"
                        min={-100}
                        max={100}
                        step={5}
                        value={Math.round(activeOutput.balance * 100)}
                        aria-label="Global stereo balance"
                        onChange={(e) =>
                          onUpdateDevice(activeOutput.id, { balance: Number(e.target.value) / 100 })
                        }
                        onDoubleClick={() => onUpdateDevice(activeOutput.id, { balance: 0 })}
                        className="audio-fader relative z-10 w-full m-0 h-5"
                        style={{
                          background:
                            'linear-gradient(to right, rgba(148,163,184,0.22), rgba(148,163,184,0.22)) center / 100% 4px no-repeat',
                        }}
                      />
                    </div>
                    <span className="text-[10px] font-mono text-slate-400 w-3 text-center select-none">
                      R
                    </span>
                  </div>
                </div>
              </div>
            )}

            {/* Progressively Revealed Input & Sound Effects */}
            {showSystemDetails && (
              <div className="pt-2 space-y-2 border-t border-black/[0.05] dark:border-white/[0.06]">
                {activeInput && (
                  <div className="space-y-1">
                    <div className="flex items-center justify-between gap-2">
                      <div className="flex items-center gap-1.5 min-w-0">
                        <Mic className="h-3 w-3 text-slate-500 shrink-0" />
                        <select
                          aria-label="System input device"
                          value={activeInput.id}
                          onChange={(e) => onUpdateSystem({ defaultInputId: e.target.value })}
                          className="text-[11.5px] font-medium bg-transparent focus:outline-none truncate max-w-[190px] cursor-pointer"
                        >
                          {inputDevices.map((d) => (
                            <option key={d.id} value={d.id} className="bg-white dark:bg-[#171920]">
                              {d.name}
                            </option>
                          ))}
                        </select>
                      </div>
                      <span className="text-[10.5px] font-mono tabular-nums text-slate-500 shrink-0">
                        {activeInput.muted ? 'Muted' : `${activeInput.volume}%`}
                      </span>
                    </div>
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        onClick={() => onUpdateDevice(activeInput.id, { muted: !activeInput.muted })}
                        aria-label={activeInput.muted ? 'Unmute microphone' : 'Mute microphone'}
                        className="h-5 w-5 inline-flex items-center justify-center rounded text-slate-500 hover:bg-black/[0.06] dark:hover:bg-white/[0.08] shrink-0"
                      >
                        {activeInput.muted ? (
                          <VolumeX className="h-3 w-3 text-red-500" />
                        ) : (
                          <Mic className="h-3 w-3" />
                        )}
                      </button>
                      <FaderSlider
                        value={activeInput.volume}
                        max={100}
                        muted={activeInput.muted}
                        label="System input gain"
                        compact
                        onChange={(volume) =>
                          onUpdateDevice(activeInput.id, { volume, muted: volume === 0 })
                        }
                      />
                    </div>
                  </div>
                )}

                <div className="space-y-1">
                  <div className="flex items-center justify-between gap-2">
                    <div className="flex items-center gap-1.5">
                      <Bell className="h-3 w-3 text-slate-500 shrink-0" />
                      <span className="text-[11.5px] font-medium text-slate-700 dark:text-slate-300">
                        Sound Effects
                      </span>
                    </div>
                    <span className="text-[10.5px] font-mono tabular-nums text-slate-500">
                      {system.effectsMuted ? 'Muted' : `${system.effectsVolume}%`}
                    </span>
                  </div>
                  <div className="flex items-center gap-2">
                    <button
                      type="button"
                      onClick={() => onUpdateSystem({ effectsMuted: !system.effectsMuted })}
                      aria-label={system.effectsMuted ? 'Unmute sound effects' : 'Mute sound effects'}
                      className="h-5 w-5 inline-flex items-center justify-center rounded text-slate-500 hover:bg-black/[0.06] dark:hover:bg-white/[0.08] shrink-0"
                    >
                      {system.effectsMuted ? (
                        <VolumeX className="h-3 w-3 text-red-500" />
                      ) : (
                        <Volume2 className="h-3 w-3" />
                      )}
                    </button>
                    <FaderSlider
                      value={system.effectsVolume}
                      max={100}
                      muted={system.effectsMuted}
                      label="Sound effects volume"
                      compact
                      onChange={(effectsVolume) =>
                        onUpdateSystem({ effectsVolume, effectsMuted: effectsVolume === 0 })
                      }
                    />
                  </div>
                </div>
              </div>
            )}
          </section>

          {/* APPLICATIONS Section — clicking an app opens its unified Routing + EQ panel */}
          <section className="px-3.5 py-2.5 space-y-2" aria-label="Applications">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[10.5px] font-semibold tracking-wide text-slate-500 dark:text-slate-400">
                Applications
              </span>
              <div className="flex items-center gap-2">
                {anySolo && (
                  <button
                    type="button"
                    onClick={() =>
                      apps.forEach((a) => {
                        if (a.solo) onUpdateApp(a.id, { solo: false });
                      })
                    }
                    className="text-[10.5px] font-medium text-amber-600 dark:text-amber-400 hover:underline"
                  >
                    Clear solo
                  </button>
                )}
                {showAllApps && (
                  <div className="relative">
                    <Search className="h-2.5 w-2.5 text-slate-400 absolute left-2 top-1/2 -translate-y-1/2 pointer-events-none" />
                    <input
                      type="search"
                      value={search}
                      onChange={(e) => setSearch(e.target.value)}
                      placeholder="Find..."
                      aria-label="Filter applications"
                      className="h-5.5 w-24 pl-5 pr-1.5 rounded bg-black/[0.05] dark:bg-white/[0.07] text-[10.5px] focus:outline-none"
                    />
                  </div>
                )}
              </div>
            </div>

            <div className="space-y-1">
              {filteredApps.map((app) => {
                const isSelectedPanel = drawer === 'app' && selectedAppId === app.id;
                const audible = isEffectivelyAudible(app, apps);
                const maxVol = app.overdriveEnabled ? system.overdriveCap : 100;
                const routeName =
                  app.outputDeviceId === 'default'
                    ? 'Default'
                    : outputDevices.find((d) => d.id === app.outputDeviceId)?.name ?? 'Default';
                const presetName = presets.find((p) => p.id === app.presetId)?.name ?? 'Custom';

                return (
                  <div
                    key={app.id}
                    className={`rounded-xl border transition-colors px-1.5 py-1.5 ${
                      isSelectedPanel
                        ? 'border-[#0A66E6]/45 dark:border-[#3B8EFF]/50 bg-[#0A66E6]/[0.07] dark:bg-[#3B8EFF]/[0.12]'
                        : 'border-transparent hover:bg-black/[0.025] dark:hover:bg-white/[0.03]'
                    }`}
                  >
                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        onClick={() => handleOpenAppPanel(app.id)}
                        aria-expanded={isSelectedPanel}
                        aria-label={`Open ${app.name} routing and equalizer`}
                        className="flex items-center gap-2 min-w-0 flex-1 text-left group"
                      >
                        <AppGlyph
                          glyph={app.glyph}
                          accentHex={app.accentHex}
                          name={app.name}
                          size="sm"
                        />
                        <div className="min-w-0 flex-1">
                          <div className="flex items-center gap-1">
                            <span
                              className={`text-[12.5px] font-medium truncate transition-colors ${
                                isSelectedPanel
                                  ? 'text-[#0A66E6] dark:text-[#7BB4FF]'
                                  : 'group-hover:text-[#0A66E6] dark:group-hover:text-[#5CA1FF]'
                              }`}
                            >
                              {app.name}
                            </span>
                            <ChevronRight
                              className={`h-3 w-3 shrink-0 transition-opacity ${
                                isSelectedPanel
                                  ? 'text-[#0A66E6] dark:text-[#7BB4FF] opacity-100'
                                  : 'text-slate-400/70 opacity-0 group-hover:opacity-100'
                              }`}
                            />
                          </div>
                          {system.showMenuBarMeters && (
                            <div className="w-16 mt-0.5">
                              <LevelMeter
                                level={audible ? levels[app.id] ?? 0 : 0}
                                muted={!audible}
                                segments={8}
                                label={`${app.name} level`}
                              />
                            </div>
                          )}
                        </div>
                      </button>

                      <span
                        className={`text-[11px] font-mono tabular-nums shrink-0 ${
                          app.muted
                            ? 'text-red-500 font-medium'
                            : app.volume > 100
                              ? 'text-amber-600 dark:text-amber-400 font-medium'
                              : 'text-slate-600 dark:text-slate-300'
                        }`}
                      >
                        {app.muted ? 'Muted' : `${app.volume}%`}
                      </span>

                      <button
                        type="button"
                        onClick={() => onUpdateApp(app.id, { muted: !app.muted })}
                        aria-label={app.muted ? `Unmute ${app.name}` : `Mute ${app.name}`}
                        aria-pressed={app.muted}
                        className={`h-6 w-6 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                          app.muted
                            ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                            : 'text-slate-500 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                        }`}
                      >
                        {app.muted ? (
                          <VolumeX className="h-3.5 w-3.5" />
                        ) : (
                          <Volume2 className="h-3.5 w-3.5" />
                        )}
                      </button>
                    </div>

                    <div className="mt-1 pl-9 pr-1">
                      <FaderSlider
                        value={app.volume}
                        max={maxVol}
                        muted={!audible}
                        showUnityMark={app.overdriveEnabled}
                        label={`${app.name} volume`}
                        compact
                        onChange={(volume) =>
                          onUpdateApp(app.id, { volume, muted: volume === 0 })
                        }
                      />
                    </div>

                    <div className="pl-9 mt-0.5 text-[10px] text-slate-400 truncate">
                      {routeName} · {app.effects.eqEnabled ? presetName : 'EQ off'}
                    </div>
                  </div>
                );
              })}
            </div>

            {hiddenCount > 0 && !query && (
              <button
                type="button"
                onClick={() => setShowAllApps((prev) => !prev)}
                className="w-full py-1 text-[11px] font-medium text-slate-500 hover:text-slate-900 dark:text-slate-400 dark:hover:text-white transition-colors"
              >
                {showAllApps ? 'Show fewer apps' : `Show ${hiddenCount} more apps`}
              </button>
            )}
          </section>
        </div>

        {/* Clean Minimal Footer: External Interfaces & macOS 27 Export (no separated EQ/Routing buttons) */}
        <div className="flex items-center justify-between gap-1 px-2.5 py-2 border-t border-black/[0.07] dark:border-white/[0.08] bg-black/[0.02] dark:bg-white/[0.02] shrink-0">
          <button
            type="button"
            onClick={() => onChangeDrawer(drawer === 'devices' ? 'none' : 'devices')}
            aria-pressed={drawer === 'devices'}
            className={`flex-1 h-7 inline-flex items-center justify-center gap-1.5 rounded-lg text-[11.5px] font-medium transition-colors whitespace-nowrap ${
              drawer === 'devices'
                ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
            }`}
          >
            <Usb className="h-3.5 w-3.5" />
            <span>Interfaces</span>
          </button>

          <button
            type="button"
            onClick={() => onChangeDrawer(drawer === 'macos' ? 'none' : 'macos')}
            aria-pressed={drawer === 'macos'}
            className={`flex-1 h-7 inline-flex items-center justify-center gap-1.5 rounded-lg text-[11.5px] font-medium transition-colors whitespace-nowrap ${
              drawer === 'macos'
                ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
            }`}
          >
            <Code2 className="h-3.5 w-3.5" />
            <span>macOS 26+</span>
          </button>
        </div>
      </div>
    </div>
  );
}

import { useMemo, useState } from 'react';
import {
  ArrowRight,
  Bell,
  Headphones,
  Mic,
  Pin,
  Play,
  Plus,
  Search,
  SlidersHorizontal,
  Square,
  Trash2,
  Volume2,
  VolumeX,
} from 'lucide-react';
import type { AudioAppChannel, AudioDevice, EqBandIndex, EqPreset, SystemState } from '../types/audio';
import { formatSampleRate, formatVolumeDb, isEffectivelyAudible } from '../utils/audioMath';
import { AppGlyph } from './AppGlyph';
import { EqCurve } from './EqCurve';
import { FaderSlider } from './FaderSlider';
import { LevelMeter } from './LevelMeter';

interface MixerViewProps {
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
  onToggleAudition: (appId: string) => void;
  onRemoveApp: (appId: string) => void;
  onOpenAddApp: () => void;
  onOpenEqualizer: (appId: string) => void;
}

type MixerFilter = 'all' | 'active' | 'pinned';

export function MixerView({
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
  onToggleAudition,
  onRemoveApp,
  onOpenAddApp,
  onOpenEqualizer,
}: MixerViewProps) {
  const [search, setSearch] = useState('');
  const [filter, setFilter] = useState<MixerFilter>('all');

  const outputDevices = devices.filter((d) => d.kind !== 'input');
  const inputDevices = devices.filter((d) => d.kind === 'input');
  const activeOutput =
    outputDevices.find((d) => d.id === system.defaultOutputId) ?? outputDevices[0];
  const activeInput =
    inputDevices.find((d) => d.id === system.defaultInputId) ?? inputDevices[0];

  const anySolo = apps.some((a) => a.solo);

  const filteredApps = useMemo(() => {
    const query = search.trim().toLowerCase();
    return apps.filter((app) => {
      if (filter === 'active' && !app.active) return false;
      if (filter === 'pinned' && !app.pinned) return false;
      if (query) {
        return (
          app.name.toLowerCase().includes(query) ||
          app.category.toLowerCase().includes(query) ||
          app.bundleId.toLowerCase().includes(query)
        );
      }
      return true;
    });
  }, [apps, filter, search]);

  const selectedApp = apps.find((a) => a.id === selectedAppId) ?? apps[0];
  const selectedPresetName = selectedApp
    ? presets.find((p) => p.id === selectedApp.presetId)?.name ?? 'Custom'
    : 'Flat';

  return (
    <div className="space-y-6">
      {/* System Devices Strip */}
      <section aria-label="System audio devices" className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        {/* Output card */}
        {activeOutput && (
          <div className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/80 dark:bg-[#171A21]/85 p-4 space-y-3">
            <div className="flex items-start justify-between gap-2">
              <div className="flex items-center gap-2.5 min-w-0">
                <span className="h-8 w-8 rounded-lg bg-black/[0.05] dark:bg-white/[0.07] flex items-center justify-center text-slate-700 dark:text-slate-200 shrink-0">
                  <Headphones className="h-4 w-4" />
                </span>
                <div className="min-w-0">
                  <div className="text-[11px] font-medium text-slate-500 dark:text-slate-400">
                    System Output
                  </div>
                  <label htmlFor="sys-output-device" className="sr-only">
                    Default system output device
                  </label>
                  <select
                    id="sys-output-device"
                    value={activeOutput.id}
                    onChange={(e) => onUpdateSystem({ defaultOutputId: e.target.value })}
                    className="text-[13.5px] font-semibold bg-transparent text-slate-900 dark:text-slate-100 focus:outline-none truncate max-w-[190px] cursor-pointer"
                  >
                    {outputDevices.map((d) => (
                      <option key={d.id} value={d.id} className="bg-white dark:bg-[#171A21]">
                        {d.name}
                      </option>
                    ))}
                  </select>
                </div>
              </div>
              <span className="text-[12px] font-mono tabular-nums font-medium text-slate-700 dark:text-slate-200 shrink-0">
                {activeOutput.muted ? 'Muted' : `${activeOutput.volume}%`}
              </span>
            </div>

            <div className="flex items-center gap-2.5">
              <button
                type="button"
                onClick={() => onUpdateDevice(activeOutput.id, { muted: !activeOutput.muted })}
                aria-label={activeOutput.muted ? 'Unmute default output' : 'Mute default output'}
                className={`h-7 w-7 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                  activeOutput.muted
                    ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                    : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                }`}
              >
                {activeOutput.muted ? <VolumeX className="h-4 w-4" /> : <Volume2 className="h-4 w-4" />}
              </button>
              <FaderSlider
                value={activeOutput.volume}
                max={100}
                muted={activeOutput.muted}
                label="Default output volume"
                onChange={(volume) =>
                  onUpdateDevice(activeOutput.id, { volume, muted: volume === 0 ? true : false })
                }
              />
            </div>

            <div className="flex items-center justify-between text-[11px] text-slate-500 dark:text-slate-400">
              <span>
                {formatSampleRate(activeOutput.sampleRate)} · {activeOutput.bitDepth}-bit · {activeOutput.transport}
              </span>
              <button
                type="button"
                onClick={() =>
                  onUpdateDevice(activeOutput.id, { magicBoost: !activeOutput.magicBoost })
                }
                aria-pressed={activeOutput.magicBoost}
                className={`font-medium transition-colors whitespace-nowrap shrink-0 ${
                  activeOutput.magicBoost
                    ? 'text-[#0A66E6] dark:text-[#5CA1FF]'
                    : 'text-slate-500 dark:text-slate-400 hover:text-slate-800 dark:hover:text-slate-200'
                }`}
              >
                {activeOutput.magicBoost ? 'Magic Boost On' : 'Magic Boost Off'}
              </button>
            </div>
          </div>
        )}

        {/* Input card */}
        {activeInput && (
          <div className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/80 dark:bg-[#171A21]/85 p-4 space-y-3">
            <div className="flex items-start justify-between gap-2">
              <div className="flex items-center gap-2.5 min-w-0">
                <span className="h-8 w-8 rounded-lg bg-black/[0.05] dark:bg-white/[0.07] flex items-center justify-center text-slate-700 dark:text-slate-200 shrink-0">
                  <Mic className="h-4 w-4" />
                </span>
                <div className="min-w-0">
                  <div className="text-[11px] font-medium text-slate-500 dark:text-slate-400">
                    System Input
                  </div>
                  <label htmlFor="sys-input-device" className="sr-only">
                    Default system input device
                  </label>
                  <select
                    id="sys-input-device"
                    value={activeInput.id}
                    onChange={(e) => onUpdateSystem({ defaultInputId: e.target.value })}
                    className="text-[13.5px] font-semibold bg-transparent text-slate-900 dark:text-slate-100 focus:outline-none truncate pr-2 cursor-pointer"
                  >
                    {inputDevices.map((d) => (
                      <option key={d.id} value={d.id} className="bg-white dark:bg-[#171A21]">
                        {d.name}
                      </option>
                    ))}
                  </select>
                </div>
              </div>
              <span className="text-[12px] font-mono tabular-nums font-medium text-slate-700 dark:text-slate-200 shrink-0">
                {activeInput.muted ? 'Muted' : `${activeInput.volume}%`}
              </span>
            </div>

            <div className="flex items-center gap-2.5">
              <button
                type="button"
                onClick={() => onUpdateDevice(activeInput.id, { muted: !activeInput.muted })}
                aria-label={activeInput.muted ? 'Unmute microphone' : 'Mute microphone'}
                className={`h-7 w-7 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                  activeInput.muted
                    ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                    : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                }`}
              >
                {activeInput.muted ? <VolumeX className="h-4 w-4" /> : <Mic className="h-4 w-4" />}
              </button>
              <FaderSlider
                value={activeInput.volume}
                max={100}
                muted={activeInput.muted}
                label="Default input gain"
                onChange={(volume) =>
                  onUpdateDevice(activeInput.id, { volume, muted: volume === 0 ? true : false })
                }
              />
            </div>

            <div className="text-[11px] text-slate-500 dark:text-slate-400">
              {formatSampleRate(activeInput.sampleRate)} · {activeInput.channels}ch · {activeInput.transport}
            </div>
          </div>
        )}

        {/* Sound Effects card */}
        <div className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/80 dark:bg-[#171A21]/85 p-4 space-y-3">
          <div className="flex items-start justify-between gap-2">
            <div className="flex items-center gap-2.5 min-w-0">
              <span className="h-8 w-8 rounded-lg bg-black/[0.05] dark:bg-white/[0.07] flex items-center justify-center text-slate-700 dark:text-slate-200 shrink-0">
                <Bell className="h-4 w-4" />
              </span>
              <div className="min-w-0">
                <div className="text-[11px] font-medium text-slate-500 dark:text-slate-400">
                  Sound Effects
                </div>
                <label htmlFor="sys-effects-device" className="sr-only">
                  Sound effects output device
                </label>
                <select
                  id="sys-effects-device"
                  value={system.effectsOutputId}
                  onChange={(e) => onUpdateSystem({ effectsOutputId: e.target.value })}
                  className="text-[13.5px] font-semibold bg-transparent text-slate-900 dark:text-slate-100 focus:outline-none truncate max-w-[190px] cursor-pointer"
                >
                  {outputDevices.map((d) => (
                    <option key={d.id} value={d.id} className="bg-white dark:bg-[#171A21]">
                      {d.name}
                    </option>
                  ))}
                </select>
              </div>
            </div>
            <span className="text-[12px] font-mono tabular-nums font-medium text-slate-700 dark:text-slate-200 shrink-0">
              {system.effectsMuted ? 'Muted' : `${system.effectsVolume}%`}
            </span>
          </div>

          <div className="flex items-center gap-2.5">
            <button
              type="button"
              onClick={() => onUpdateSystem({ effectsMuted: !system.effectsMuted })}
              aria-label={system.effectsMuted ? 'Unmute sound effects' : 'Mute sound effects'}
              className={`h-7 w-7 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                system.effectsMuted
                  ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                  : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
              }`}
            >
              {system.effectsMuted ? <VolumeX className="h-4 w-4" /> : <Volume2 className="h-4 w-4" />}
            </button>
            <FaderSlider
              value={system.effectsVolume}
              max={100}
              muted={system.effectsMuted}
              label="Alert sound effects volume"
              onChange={(effectsVolume) =>
                onUpdateSystem({ effectsVolume, effectsMuted: effectsVolume === 0 })
              }
            />
          </div>

          <div className="text-[11px] text-slate-500 dark:text-slate-400">
            Alerts & notifications routed independently
          </div>
        </div>
      </section>

      {/* Main Mixer Split: Channels List + Docked Quick EQ Inspector */}
      <div className="grid grid-cols-1 xl:grid-cols-[minmax(0,1fr)_348px] gap-5 items-start">
        {/* Per-Application Mixer */}
        <section
          aria-label="Per-application audio mixer"
          className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 overflow-hidden"
        >
          {/* Toolbar */}
          <div className="flex flex-wrap items-center justify-between gap-3 px-4 py-3.5 border-b border-black/[0.07] dark:border-white/[0.08]">
            <div className="flex items-center gap-3 min-w-0">
              <h2 className="text-[15px] font-semibold tracking-tight text-slate-900 dark:text-slate-100 whitespace-nowrap">
                Applications
              </h2>
              <div className="inline-flex items-center gap-0.5 p-0.5 rounded-lg bg-black/[0.05] dark:bg-white/[0.06]" role="group" aria-label="Filter applications">
                {(['all', 'active', 'pinned'] as MixerFilter[]).map((key) => (
                  <button
                    key={key}
                    type="button"
                    onClick={() => setFilter(key)}
                    aria-pressed={filter === key}
                    className={`px-2.5 py-1 rounded-md text-[12px] font-medium capitalize transition-colors whitespace-nowrap shrink-0 ${
                      filter === key
                        ? 'bg-white dark:bg-[#252A36] text-slate-900 dark:text-white shadow-sm'
                        : 'text-slate-600 dark:text-slate-400 hover:text-slate-900 dark:hover:text-slate-200'
                    }`}
                  >
                    {key}
                  </button>
                ))}
              </div>
              {anySolo && (
                <button
                  type="button"
                  onClick={() =>
                    apps.forEach((a) => {
                      if (a.solo) onUpdateApp(a.id, { solo: false });
                    })
                  }
                  className="text-[11.5px] font-medium text-amber-600 dark:text-amber-400 hover:underline whitespace-nowrap shrink-0"
                >
                  Clear Solo
                </button>
              )}
            </div>

            <div className="flex items-center gap-2">
              <div className="relative">
                <Search className="h-3.5 w-3.5 text-slate-400 absolute left-2.5 top-1/2 -translate-y-1/2 pointer-events-none" />
                <input
                  type="search"
                  value={search}
                  onChange={(e) => setSearch(e.target.value)}
                  placeholder="Filter apps..."
                  aria-label="Filter applications"
                  className="h-8 w-36 sm:w-44 pl-8 pr-3 rounded-lg border border-black/[0.1] dark:border-white/[0.1] bg-black/[0.02] dark:bg-white/[0.03] text-[12.5px] placeholder:text-slate-400 focus:outline-none focus:ring-2 focus:ring-[#0A66E6] dark:focus:ring-[#3B8EFF]"
                />
              </div>

              <button
                type="button"
                onClick={onOpenAddApp}
                className="h-8 px-3 inline-flex items-center gap-1.5 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] dark:hover:bg-[#5CA1FF] text-white text-[12.5px] font-medium transition-colors whitespace-nowrap shrink-0"
              >
                <Plus className="h-3.5 w-3.5" />
                <span>Add App</span>
              </button>
            </div>
          </div>

          {/* App channel rows */}
          {filteredApps.length === 0 ? (
            <div className="px-6 py-12 text-center space-y-2">
              <p className="text-[14px] font-medium text-slate-800 dark:text-slate-200">
                No matching applications
              </p>
              <p className="text-[12.5px] text-slate-500 dark:text-slate-400">
                Try clearing your filter or add a new application channel to start routing.
              </p>
              <button
                type="button"
                onClick={() => {
                  setSearch('');
                  setFilter('all');
                }}
                className="mt-2 px-3.5 py-1.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] text-[12.5px] font-medium hover:bg-black/[0.04] dark:hover:bg-white/[0.06] transition-colors"
              >
                Reset filters
              </button>
            </div>
          ) : (
            <div className="divide-y divide-black/[0.06] dark:divide-white/[0.07]">
              {filteredApps.map((app) => {
                const isSelected = selectedApp?.id === app.id;
                const isAuditioning = auditioningAppId === app.id;
                const audible = isEffectivelyAudible(app, apps);
                const maxVol = app.overdriveEnabled ? system.overdriveCap : 100;
                const meterLevel = audible ? levels[app.id] ?? 0 : 0;

                return (
                  <div
                    key={app.id}
                    className={`group px-4 py-3.5 transition-colors ${
                      isSelected
                        ? 'bg-[#0A66E6]/[0.05] dark:bg-[#3B8EFF]/[0.07]'
                        : 'hover:bg-black/[0.02] dark:hover:bg-white/[0.025]'
                    }`}
                  >
                    <div className="flex flex-col md:flex-row md:items-center gap-3.5">
                      {/* App Identity */}
                      <div className="flex items-center gap-3 md:w-[196px] shrink-0 min-w-0">
                        <AppGlyph glyph={app.glyph} accentHex={app.accentHex} name={app.name} />
                        <div className="min-w-0 flex-1">
                          <button
                            type="button"
                            onClick={() => onSelectApp(app.id)}
                            className="text-left text-[13.5px] font-semibold text-slate-900 dark:text-slate-100 hover:text-[#0A66E6] dark:hover:text-[#5CA1FF] truncate block max-w-full transition-colors"
                          >
                            {app.name}
                          </button>
                          <div className="text-[11.5px] text-slate-500 dark:text-slate-400 truncate">
                            {app.category} · {app.active ? 'Playing' : 'Idle'}
                          </div>
                        </div>
                      </div>

                      {/* Volume Fader + Live Stereo Meter */}
                      <div className="flex-1 min-w-0 space-y-1.5">
                        <div className="flex items-center gap-2.5">
                          <button
                            type="button"
                            onClick={() => onUpdateApp(app.id, { muted: !app.muted })}
                            aria-label={app.muted ? `Unmute ${app.name}` : `Mute ${app.name}`}
                            aria-pressed={app.muted}
                            className={`h-7 w-7 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                              app.muted
                                ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                                : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                            }`}
                          >
                            {app.muted ? (
                              <VolumeX className="h-3.5 w-3.5" />
                            ) : (
                              <Volume2 className="h-3.5 w-3.5" />
                            )}
                          </button>

                          <button
                            type="button"
                            onClick={() => onUpdateApp(app.id, { solo: !app.solo })}
                            aria-label={app.solo ? `Unsolo ${app.name}` : `Solo ${app.name}`}
                            aria-pressed={app.solo}
                            className={`h-7 w-7 inline-flex items-center justify-center rounded-md text-[11px] font-bold transition-colors shrink-0 ${
                              app.solo
                                ? 'bg-amber-500 text-white'
                                : 'text-slate-500 dark:text-slate-400 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                            }`}
                            title="Solo channel"
                          >
                            S
                          </button>

                          <div className="flex-1 min-w-[110px]">
                            <FaderSlider
                              value={app.volume}
                              max={maxVol}
                              muted={!audible}
                              showUnityMark={app.overdriveEnabled}
                              label={`${app.name} volume`}
                              onChange={(volume) =>
                                onUpdateApp(app.id, {
                                  volume,
                                  muted: volume === 0 ? true : false,
                                })
                              }
                            />
                          </div>

                          <div className="w-16 text-right shrink-0">
                            <div
                              className={`text-[12.5px] font-mono tabular-nums font-semibold ${
                                app.muted
                                  ? 'text-red-500'
                                  : app.volume > 100
                                    ? 'text-amber-600 dark:text-amber-400'
                                    : 'text-slate-800 dark:text-slate-100'
                              }`}
                            >
                              {app.muted ? 'Muted' : `${app.volume}%`}
                            </div>
                            <div className="text-[10px] font-mono tabular-nums text-slate-400">
                              {app.muted ? `${app.volume}%` : formatVolumeDb(app.volume, false)}
                            </div>
                          </div>
                        </div>

                        <div className="pl-[68px] pr-1">
                          <LevelMeter
                            level={meterLevel}
                            muted={!audible}
                            segments={22}
                            label={`${app.name} output level`}
                          />
                        </div>
                      </div>

                      {/* Routing, EQ Preset & Actions */}
                      <div className="flex flex-wrap md:flex-nowrap items-center gap-2 shrink-0">
                        <div className="flex flex-col gap-1 w-[178px]">
                          <label htmlFor={`route-${app.id}`} className="sr-only">
                            Output route for {app.name}
                          </label>
                          <select
                            id={`route-${app.id}`}
                            value={app.outputDeviceId}
                            onChange={(e) =>
                              onUpdateApp(app.id, { outputDeviceId: e.target.value })
                            }
                            className="h-7 px-2 rounded-md border border-black/[0.1] dark:border-white/[0.1] bg-white dark:bg-[#1E222B] text-[12px] text-slate-800 dark:text-slate-200 focus:outline-none focus:ring-2 focus:ring-[#0A66E6] truncate cursor-pointer"
                          >
                            <option value="default">Default Output</option>
                            {outputDevices.map((d) => (
                              <option key={d.id} value={d.id}>
                                {d.name}
                              </option>
                            ))}
                          </select>

                          <label htmlFor={`preset-${app.id}`} className="sr-only">
                            EQ preset for {app.name}
                          </label>
                          <select
                            id={`preset-${app.id}`}
                            value={app.presetId}
                            onChange={(e) => onApplyPreset(app.id, e.target.value)}
                            className="h-6.5 px-2 rounded-md border border-black/[0.08] dark:border-white/[0.08] bg-black/[0.025] dark:bg-white/[0.04] text-[11.5px] text-slate-600 dark:text-slate-300 focus:outline-none focus:ring-2 focus:ring-[#0A66E6] truncate cursor-pointer"
                          >
                            {presets.map((p) => (
                              <option key={p.id} value={p.id} className="bg-white dark:bg-[#1E222B]">
                                EQ: {p.name}
                              </option>
                            ))}
                            {app.presetId === 'custom' && (
                              <option value="custom" className="bg-white dark:bg-[#1E222B]">
                                EQ: Custom
                              </option>
                            )}
                          </select>
                        </div>

                        <div className="flex items-center gap-1">
                          <button
                            type="button"
                            onClick={() => onToggleAudition(app.id)}
                            aria-label={isAuditioning ? `Stop auditioning ${app.name}` : `Audition ${app.name} audio`}
                            aria-pressed={isAuditioning}
                            title={isAuditioning ? 'Stop live Web Audio test' : 'Play live Web Audio test through EQ'}
                            className={`h-7.5 w-7.5 inline-flex items-center justify-center rounded-md transition-colors ${
                              isAuditioning
                                ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                                : 'text-slate-500 dark:text-slate-400 hover:bg-black/[0.06] dark:hover:bg-white/[0.08] hover:text-slate-900 dark:hover:text-white'
                            }`}
                          >
                            {isAuditioning ? (
                              <Square className="h-3 w-3 fill-current" />
                            ) : (
                              <Play className="h-3.5 w-3.5 fill-current" />
                            )}
                          </button>

                          <button
                            type="button"
                            onClick={() => onUpdateApp(app.id, { pinned: !app.pinned })}
                            aria-label={app.pinned ? `Unpin ${app.name} from menu bar` : `Pin ${app.name} to menu bar`}
                            aria-pressed={app.pinned}
                            title={app.pinned ? 'Pinned in menu bar' : 'Pin to menu bar'}
                            className={`h-7.5 w-7.5 inline-flex items-center justify-center rounded-md transition-colors ${
                              app.pinned
                                ? 'text-[#0A66E6] dark:text-[#5CA1FF] bg-[#0A66E6]/10 dark:bg-[#3B8EFF]/15'
                                : 'text-slate-400 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                            }`}
                          >
                            <Pin className="h-3.5 w-3.5" />
                          </button>

                          <button
                            type="button"
                            onClick={() => onRemoveApp(app.id)}
                            aria-label={`Remove ${app.name} from mixer`}
                            title="Remove application"
                            className="h-7.5 w-7.5 inline-flex items-center justify-center rounded-md text-slate-400 hover:text-red-500 hover:bg-red-500/10 transition-colors"
                          >
                            <Trash2 className="h-3.5 w-3.5" />
                          </button>
                        </div>
                      </div>
                    </div>
                  </div>
                );
              })}
            </div>
          )}
        </section>

        {/* Docked Quick EQ & DSP Inspector */}
        {selectedApp && (
          <aside
            aria-label={`Quick equalizer for ${selectedApp.name}`}
            className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 p-4 space-y-4 xl:sticky xl:top-4"
          >
            <div className="flex items-center justify-between gap-2">
              <div className="flex items-center gap-2.5 min-w-0">
                <AppGlyph glyph={selectedApp.glyph} accentHex={selectedApp.accentHex} name={selectedApp.name} size="sm" />
                <div className="min-w-0">
                  <h3 className="text-[14px] font-semibold truncate">{selectedApp.name}</h3>
                  <div className="text-[11.5px] text-slate-500 dark:text-slate-400 truncate">
                    {selectedPresetName} · {selectedApp.effects.eqEnabled ? 'EQ Active' : 'Bypassed'}
                  </div>
                </div>
              </div>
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
                aria-label={`Toggle equalizer for ${selectedApp.name}`}
                className={`px-2.5 py-1 rounded-md text-[11.5px] font-medium transition-colors whitespace-nowrap shrink-0 ${
                  selectedApp.effects.eqEnabled
                    ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                    : 'bg-black/[0.06] text-slate-600 dark:bg-white/[0.08] dark:text-slate-300'
                }`}
              >
                {selectedApp.effects.eqEnabled ? 'On' : 'Bypass'}
              </button>
            </div>

            <div className="rounded-lg bg-black/[0.025] dark:bg-black/25 p-2 border border-black/[0.06] dark:border-white/[0.06]">
              <EqCurve
                bands={selectedApp.bands}
                preampDb={selectedApp.preampDb}
                enabled={selectedApp.effects.eqEnabled}
                highPassHz={selectedApp.effects.highPassHz}
                spectrumBars={auditioningAppId === selectedApp.id ? spectrumBars : undefined}
                compact
                onBandChange={(idx, db) => onUpdateAppBand(selectedApp.id, idx, db)}
              />
            </div>

            <div className="grid grid-cols-2 gap-2 text-[12px]">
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
                className={`px-3 py-2 rounded-lg border text-left transition-colors ${
                  selectedApp.overdriveEnabled
                    ? 'border-amber-500/50 bg-amber-500/10 text-amber-700 dark:text-amber-300'
                    : 'border-black/[0.08] dark:border-white/[0.08] text-slate-600 dark:text-slate-300 hover:bg-black/[0.03] dark:hover:bg-white/[0.04]'
                }`}
              >
                <div className="font-semibold">Overdrive</div>
                <div className="text-[11px] opacity-80">
                  {selectedApp.overdriveEnabled ? `Up to ${system.overdriveCap}%` : 'Capped 100%'}
                </div>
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
                className={`px-3 py-2 rounded-lg border text-left transition-colors ${
                  selectedApp.effects.magicBoost
                    ? 'border-[#0A66E6]/50 dark:border-[#3B8EFF]/50 bg-[#0A66E6]/10 dark:bg-[#3B8EFF]/15 text-[#0A66E6] dark:text-[#7BB4FF]'
                    : 'border-black/[0.08] dark:border-white/[0.08] text-slate-600 dark:text-slate-300 hover:bg-black/[0.03] dark:hover:bg-white/[0.04]'
                }`}
              >
                <div className="font-semibold">Magic Boost</div>
                <div className="text-[11px] opacity-80">
                  {selectedApp.effects.magicBoost ? 'Active' : 'Off'}
                </div>
              </button>
            </div>

            <div className="space-y-2 pt-2 border-t border-black/[0.06] dark:border-white/[0.07]">
              <div className="flex items-center justify-between text-[12px]">
                <span className="text-slate-500 dark:text-slate-400">Audition Signal</span>
                <button
                  type="button"
                  onClick={() => onToggleAudition(selectedApp.id)}
                  className="font-medium text-[#0A66E6] dark:text-[#5CA1FF] hover:underline"
                >
                  {auditioningAppId === selectedApp.id ? 'Stop live tone' : 'Listen live'}
                </button>
              </div>
              <div className="flex items-center gap-1 p-0.5 rounded-lg bg-black/[0.04] dark:bg-white/[0.05]">
                {(['music', 'voice', 'ambient', 'pink'] as const).map((sig) => (
                  <button
                    key={sig}
                    type="button"
                    onClick={() => onUpdateApp(selectedApp.id, { auditionSignal: sig })}
                    className={`flex-1 py-1 rounded-md text-[11px] font-medium capitalize transition-colors ${
                      selectedApp.auditionSignal === sig
                        ? 'bg-white dark:bg-[#252A36] text-slate-900 dark:text-white shadow-sm'
                        : 'text-slate-500 dark:text-slate-400 hover:text-slate-800 dark:hover:text-slate-200'
                    }`}
                  >
                    {sig}
                  </button>
                ))}
              </div>
            </div>

            <button
              type="button"
              onClick={() => onOpenEqualizer(selectedApp.id)}
              className="w-full h-9 px-3 inline-flex items-center justify-center gap-2 rounded-lg border border-black/[0.12] dark:border-white/[0.12] hover:bg-black/[0.04] dark:hover:bg-white/[0.06] text-[12.5px] font-medium transition-colors"
            >
              <SlidersHorizontal className="h-3.5 w-3.5" />
              <span>Open 10-Band Equalizer</span>
              <ArrowRight className="h-3.5 w-3.5" />
            </button>
          </aside>
        )}
      </div>
    </div>
  );
}

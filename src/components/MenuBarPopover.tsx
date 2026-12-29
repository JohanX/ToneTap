import { useEffect, useRef } from 'react';
import {
  Bell,
  ExternalLink,
  Headphones,
  Mic,
  Pin,
  SlidersHorizontal,
  Volume2,
  VolumeX,
  X,
} from 'lucide-react';
import type { AudioAppChannel, AudioDevice, EqPreset, SystemState } from '../types/audio';
import { formatVolumeDb } from '../utils/audioMath';
import { AppGlyph } from './AppGlyph';
import { FaderSlider } from './FaderSlider';
import { LevelMeter } from './LevelMeter';

interface MenuBarPopoverProps {
  open: boolean;
  onClose: () => void;
  devices: AudioDevice[];
  apps: AudioAppChannel[];
  presets: EqPreset[];
  system: SystemState;
  levels: Record<string, number>;
  onUpdateDevice: (deviceId: string, patch: Partial<AudioDevice>) => void;
  onUpdateSystem: (patch: Partial<SystemState>) => void;
  onUpdateApp: (appId: string, patch: Partial<AudioAppChannel>) => void;
  onApplyPreset: (appId: string, presetId: string) => void;
  onOpenEqualizer: (appId: string) => void;
  onOpenRouting: () => void;
}

export function MenuBarPopover({
  open,
  onClose,
  devices,
  apps,
  presets,
  system,
  levels,
  onUpdateDevice,
  onUpdateSystem,
  onUpdateApp,
  onApplyPreset,
  onOpenEqualizer,
  onOpenRouting,
}: MenuBarPopoverProps) {
  const panelRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const outputDevices = devices.filter((d) => d.kind !== 'input');
  const inputDevices = devices.filter((d) => d.kind === 'input');
  const activeOutput =
    outputDevices.find((d) => d.id === system.defaultOutputId) ?? outputDevices[0];
  const activeInput =
    inputDevices.find((d) => d.id === system.defaultInputId) ?? inputDevices[0];

  const popoverApps = [...apps].sort((a, b) => Number(b.pinned) - Number(a.pinned)).slice(0, 6);

  return (
    <div className="fixed inset-0 z-50 pointer-events-none" aria-hidden={false}>
      {/* Subtle click-outside backdrop */}
      <div
        className="absolute inset-0 pointer-events-auto bg-black/10 dark:bg-black/25"
        onClick={onClose}
        aria-hidden="true"
      />

      <div
        id="tonetap-menubar-popover"
        ref={panelRef}
        role="dialog"
        aria-label="ToneTap Menu Bar Controls"
        className="pointer-events-auto absolute right-3 sm:right-5 top-11 w-[calc(100vw-24px)] max-w-[388px] max-h-[calc(100vh-64px)] flex flex-col rounded-2xl border border-black/[0.12] dark:border-white/[0.14] bg-white/92 dark:bg-[#171920]/94 backdrop-blur-3xl shadow-[0_24px_70px_rgba(0,0,0,0.34)] dark:shadow-[0_28px_80px_rgba(0,0,0,0.68)] overflow-hidden text-slate-900 dark:text-slate-100"
      >
        {/* Header */}
        <div className="flex items-center justify-between px-4 py-3 border-b border-black/[0.07] dark:border-white/[0.08]">
          <div className="flex items-center gap-2">
            <span className="h-5 w-5 rounded-md bg-[#0A66E6] dark:bg-[#3B8EFF] flex items-center justify-center text-white">
              <SlidersHorizontal className="h-3 w-3" strokeWidth={2.4} />
            </span>
            <h2 className="text-[13.5px] font-semibold tracking-tight">ToneTap Quick Mix</h2>
          </div>
          <div className="flex items-center gap-2">
            <span className="text-[11px] font-mono text-slate-500 dark:text-slate-400">
              {system.globalShortcut}
            </span>
            <button
              type="button"
              onClick={onClose}
              aria-label="Close menu bar popover"
              className="h-6 w-6 inline-flex items-center justify-center rounded-md text-slate-500 hover:text-slate-900 dark:text-slate-400 dark:hover:text-white hover:bg-black/[0.06] dark:hover:bg-white/[0.08] transition-colors"
            >
              <X className="h-3.5 w-3.5" />
            </button>
          </div>
        </div>

        {/* Scrollable body */}
        <div className="overflow-y-auto thin-scroll divide-y divide-black/[0.06] dark:divide-white/[0.07]">
          {/* System section */}
          <section className="px-4 py-3 space-y-3" aria-label="System audio">
            <div className="flex items-center justify-between">
              <span className="text-[11px] font-semibold tracking-wide text-slate-500 dark:text-slate-400">
                System Audio
              </span>
              <button
                type="button"
                onClick={() => {
                  onClose();
                  onOpenRouting();
                }}
                className="inline-flex items-center gap-1 text-[11px] font-medium text-[#0A66E6] dark:text-[#5CA1FF] hover:underline whitespace-nowrap shrink-0"
              >
                <span>Patchbay</span>
                <ExternalLink className="h-3 w-3" />
              </button>
            </div>

            {/* Output device */}
            {activeOutput && (
              <div className="space-y-1.5">
                <div className="flex items-center justify-between gap-2">
                  <div className="flex items-center gap-2 min-w-0">
                    <Headphones className="h-3.5 w-3.5 text-slate-500 dark:text-slate-400 shrink-0" />
                    <label htmlFor="mb-output-select" className="sr-only">
                      System output device
                    </label>
                    <select
                      id="mb-output-select"
                      value={activeOutput.id}
                      onChange={(e) => onUpdateSystem({ defaultOutputId: e.target.value })}
                      className="text-[12.5px] font-medium bg-transparent text-slate-900 dark:text-slate-100 focus:outline-none truncate max-w-[210px] cursor-pointer"
                    >
                      {outputDevices.map((d) => (
                        <option key={d.id} value={d.id} className="bg-white dark:bg-[#171920]">
                          {d.name}
                        </option>
                      ))}
                    </select>
                  </div>
                  <span className="text-[11.5px] font-mono tabular-nums text-slate-600 dark:text-slate-300 shrink-0">
                    {activeOutput.muted ? 'Muted' : `${activeOutput.volume}%`}
                  </span>
                </div>
                <div className="flex items-center gap-2.5">
                  <button
                    type="button"
                    onClick={() => onUpdateDevice(activeOutput.id, { muted: !activeOutput.muted })}
                    aria-label={activeOutput.muted ? 'Unmute system output' : 'Mute system output'}
                    className={`h-6.5 w-6.5 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                      activeOutput.muted
                        ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                        : 'text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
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
                      onUpdateDevice(activeOutput.id, { volume, muted: volume === 0 ? true : false })
                    }
                  />
                </div>
              </div>
            )}

            {/* Input device */}
            {activeInput && (
              <div className="flex items-center justify-between gap-2 pt-0.5">
                <div className="flex items-center gap-2 min-w-0 flex-1">
                  <Mic className="h-3.5 w-3.5 text-slate-500 dark:text-slate-400 shrink-0" />
                  <label htmlFor="mb-input-select" className="sr-only">
                    System input device
                  </label>
                  <select
                    id="mb-input-select"
                    value={activeInput.id}
                    onChange={(e) => onUpdateSystem({ defaultInputId: e.target.value })}
                    className="text-[12px] font-medium bg-transparent text-slate-700 dark:text-slate-300 focus:outline-none truncate max-w-[165px] cursor-pointer"
                  >
                    {inputDevices.map((d) => (
                      <option key={d.id} value={d.id} className="bg-white dark:bg-[#171920]">
                        {d.name}
                      </option>
                    ))}
                  </select>
                </div>
                <div className="w-24">
                  <FaderSlider
                    value={activeInput.volume}
                    max={100}
                    muted={activeInput.muted}
                    label="System input gain"
                    compact
                    onChange={(volume) => onUpdateDevice(activeInput.id, { volume })}
                  />
                </div>
                <span className="w-9 text-right text-[11px] font-mono tabular-nums text-slate-500 dark:text-slate-400 shrink-0">
                  {activeInput.volume}%
                </span>
              </div>
            )}

            {/* Sound effects */}
            <div className="flex items-center justify-between gap-2">
              <div className="flex items-center gap-2 min-w-0 flex-1">
                <Bell className="h-3.5 w-3.5 text-slate-500 dark:text-slate-400 shrink-0" />
                <span className="text-[12px] font-medium text-slate-700 dark:text-slate-300">
                  Sound Effects
                </span>
              </div>
              <div className="w-24">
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
              <span className="w-9 text-right text-[11px] font-mono tabular-nums text-slate-500 dark:text-slate-400 shrink-0">
                {system.effectsMuted ? 'Mute' : `${system.effectsVolume}%`}
              </span>
            </div>
          </section>

          {/* Applications section */}
          <section className="px-4 py-2.5 space-y-2" aria-label="Application volumes">
            <div className="flex items-center justify-between">
              <span className="text-[11px] font-semibold tracking-wide text-slate-500 dark:text-slate-400">
                Applications
              </span>
              <span className="text-[11px] text-slate-500 dark:text-slate-400">
                {apps.length} active
              </span>
            </div>

            <div className="space-y-2">
              {popoverApps.map((app) => {
                const maxVol = app.overdriveEnabled ? system.overdriveCap : 100;
                const level = levels[app.id] ?? 0;
                return (
                  <div key={app.id} className="space-y-1">
                    <div className="flex items-center justify-between gap-2">
                      <div className="flex items-center gap-2 min-w-0">
                        <AppGlyph glyph={app.glyph} accentHex={app.accentHex} name={app.name} size="sm" />
                        <div className="min-w-0">
                          <div className="flex items-center gap-1">
                            <span className="text-[12.5px] font-medium truncate">
                              {app.name}
                            </span>
                            {app.pinned && (
                              <Pin className="h-2.5 w-2.5 text-slate-400 shrink-0" aria-label="Pinned" />
                            )}
                          </div>
                          {system.showMenuBarMeters && (
                            <div className="w-20 mt-0.5">
                              <LevelMeter level={level} muted={app.muted} segments={10} label={`${app.name} level`} />
                            </div>
                          )}
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5 shrink-0">
                        <span
                          className={`text-[11px] font-mono tabular-nums ${
                            app.muted
                              ? 'text-red-500'
                              : app.volume > 100
                                ? 'text-amber-600 dark:text-amber-400'
                                : 'text-slate-600 dark:text-slate-300'
                          }`}
                        >
                          {app.muted ? 'Muted' : `${app.volume}%`}
                        </span>
                        <span className="text-[10px] font-mono text-slate-400 hidden sm:inline">
                          {app.muted ? `${app.volume}%` : formatVolumeDb(app.volume, false)}
                        </span>
                      </div>
                    </div>

                    <div className="flex items-center gap-2">
                      <button
                        type="button"
                        onClick={() => onUpdateApp(app.id, { muted: !app.muted })}
                        aria-label={app.muted ? `Unmute ${app.name} in menu bar` : `Mute ${app.name} in menu bar`}
                        className={`h-6 w-6 inline-flex items-center justify-center rounded-md transition-colors shrink-0 ${
                          app.muted
                            ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                            : 'text-slate-500 dark:text-slate-400 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                        }`}
                      >
                        {app.muted ? <VolumeX className="h-3.5 w-3.5" /> : <Volume2 className="h-3.5 w-3.5" />}
                      </button>

                      <FaderSlider
                        value={app.volume}
                        max={maxVol}
                        muted={app.muted}
                        showUnityMark={app.overdriveEnabled}
                        label={`${app.name} menu bar volume`}
                        compact
                        onChange={(volume) =>
                          onUpdateApp(app.id, { volume, muted: volume === 0 ? true : false })
                        }
                      />

                      <button
                        type="button"
                        onClick={() => {
                          onClose();
                          onOpenEqualizer(app.id);
                        }}
                        aria-label={`Open equalizer for ${app.name}`}
                        className={`px-2 py-0.5 rounded text-[10.5px] font-medium whitespace-nowrap shrink-0 transition-colors ${
                          app.effects.eqEnabled
                            ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF]'
                            : 'bg-black/[0.05] text-slate-500 dark:bg-white/[0.07] dark:text-slate-400'
                        }`}
                      >
                        EQ
                      </button>
                    </div>

                    <div className="flex items-center justify-between gap-2 pl-8">
                      <label htmlFor={`mb-route-${app.id}`} className="sr-only">
                        Output device for {app.name}
                      </label>
                      <select
                        id={`mb-route-${app.id}`}
                        value={app.outputDeviceId}
                        onChange={(e) => onUpdateApp(app.id, { outputDeviceId: e.target.value })}
                        className="text-[11px] text-slate-600 dark:text-slate-400 bg-transparent hover:text-slate-900 dark:hover:text-slate-200 focus:outline-none truncate max-w-[165px] cursor-pointer"
                      >
                        <option value="default" className="bg-white dark:bg-[#171920]">
                          Default Output
                        </option>
                        {outputDevices.map((d) => (
                          <option key={d.id} value={d.id} className="bg-white dark:bg-[#171920]">
                            {d.name}
                          </option>
                        ))}
                      </select>

                      <label htmlFor={`mb-preset-${app.id}`} className="sr-only">
                        EQ preset for {app.name}
                      </label>
                      <select
                        id={`mb-preset-${app.id}`}
                        value={app.presetId}
                        onChange={(e) => onApplyPreset(app.id, e.target.value)}
                        className="text-[11px] text-slate-500 dark:text-slate-400 bg-transparent hover:text-slate-900 dark:hover:text-slate-200 focus:outline-none text-right truncate max-w-[125px] cursor-pointer"
                      >
                        {presets.map((p) => (
                          <option key={p.id} value={p.id} className="bg-white dark:bg-[#171920]">
                            {p.name}
                          </option>
                        ))}
                        {app.presetId === 'custom' && (
                          <option value="custom" className="bg-white dark:bg-[#171920]">
                            Custom
                          </option>
                        )}
                      </select>
                    </div>
                  </div>
                );
              })}
            </div>
          </section>
        </div>

        {/* Footer */}
        <div className="flex items-center justify-between px-4 py-2.5 border-t border-black/[0.07] dark:border-white/[0.08] bg-black/[0.02] dark:bg-white/[0.02] text-[11px] text-slate-500 dark:text-slate-400">
          <span>macOS 27 CoreAudio Tap</span>
          <button
            type="button"
            onClick={() => onUpdateSystem({ showMenuBarMeters: !system.showMenuBarMeters })}
            className="font-medium hover:text-slate-900 dark:hover:text-white transition-colors"
          >
            {system.showMenuBarMeters ? 'Hide meters' : 'Show meters'}
          </button>
        </div>
      </div>
    </div>
  );
}

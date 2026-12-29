import React, { useState } from 'react';
import { Play, RotateCcw, Save, Square, Trash2 } from 'lucide-react';
import {
  EQ_BAND_FREQUENCIES,
  type AudioAppChannel,
  type EqBandIndex,
  type EqPreset,
} from '../types/audio';
import {
  formatDb,
  formatFrequencyShort,
  isValidPresetName,
} from '../utils/audioMath';
import { AppGlyph } from './AppGlyph';
import { EqCurve } from './EqCurve';
import { FaderSlider } from './FaderSlider';

interface EqualizerViewProps {
  apps: AudioAppChannel[];
  presets: EqPreset[];
  selectedAppId: string;
  auditioningAppId: string | null;
  spectrumBars: number[];
  onSelectApp: (appId: string) => void;
  onUpdateApp: (appId: string, patch: Partial<AudioAppChannel>) => void;
  onUpdateAppBand: (appId: string, bandIndex: EqBandIndex, db: number) => void;
  onApplyPreset: (appId: string, presetId: string) => void;
  onSaveCustomPreset: (appId: string, name: string) => void;
  onDeleteCustomPreset: (presetId: string) => void;
  onResetAppEq: (appId: string) => void;
  onToggleAudition: (appId: string) => void;
}

export function EqualizerView({
  apps,
  presets,
  selectedAppId,
  auditioningAppId,
  spectrumBars,
  onSelectApp,
  onUpdateApp,
  onUpdateAppBand,
  onApplyPreset,
  onSaveCustomPreset,
  onDeleteCustomPreset,
  onResetAppEq,
  onToggleAudition,
}: EqualizerViewProps) {
  const [presetName, setPresetName] = useState('');
  const [presetError, setPresetError] = useState<string | null>(null);

  const selectedApp = apps.find((a) => a.id === selectedAppId) ?? apps[0];
  if (!selectedApp) return null;

  const isAuditioning = auditioningAppId === selectedApp.id;
  const builtInPresets = presets.filter((p) => p.category === 'built-in');
  const customPresets = presets.filter((p) => p.category === 'custom');

  const handleSavePreset = (e: React.FormEvent) => {
    e.preventDefault();
    const check = isValidPresetName(presetName, presets);
    if (!check.valid) {
      setPresetError(check.error ?? 'Invalid preset name.');
      return;
    }
    onSaveCustomPreset(selectedApp.id, presetName.trim());
    setPresetName('');
    setPresetError(null);
  };

  return (
    <div className="space-y-5">
      {/* App selector strip */}
      <div
        className="flex items-center gap-2 overflow-x-auto pb-1 thin-scroll"
        role="tablist"
        aria-label="Choose application for equalizer"
      >
        {apps.map((app) => {
          const active = app.id === selectedApp.id;
          const activePreset = presets.find((p) => p.id === app.presetId)?.name ?? 'Custom';
          return (
            <button
              key={app.id}
              type="button"
              role="tab"
              aria-selected={active}
              onClick={() => onSelectApp(app.id)}
              className={`flex items-center gap-2.5 px-3 py-2 rounded-xl border text-left transition-colors whitespace-nowrap shrink-0 ${
                active
                  ? 'border-[#0A66E6] dark:border-[#3B8EFF] bg-[#0A66E6]/[0.08] dark:bg-[#3B8EFF]/[0.14] text-slate-900 dark:text-white'
                  : 'border-black/[0.08] dark:border-white/[0.08] bg-white/70 dark:bg-[#171A21]/75 text-slate-600 dark:text-slate-300 hover:bg-white dark:hover:bg-[#1E222B]'
              }`}
            >
              <AppGlyph glyph={app.glyph} accentHex={app.accentHex} name={app.name} size="sm" />
              <div>
                <div className="text-[12.5px] font-semibold leading-tight">{app.name}</div>
                <div className="text-[11px] text-slate-500 dark:text-slate-400 leading-tight">
                  {app.effects.eqEnabled ? activePreset : 'Bypassed'}
                </div>
              </div>
            </button>
          );
        })}
      </div>

      {/* Main EQ Workspace */}
      <div className="grid grid-cols-1 xl:grid-cols-[minmax(0,1fr)_316px] gap-5 items-start">
        <section className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 p-5 space-y-5">
          {/* Header row */}
          <div className="flex flex-wrap items-center justify-between gap-3">
            <div>
              <h2 className="text-[17px] font-semibold tracking-tight text-slate-900 dark:text-slate-100">
                {selectedApp.name} Equalizer
              </h2>
              <p className="text-[12.5px] text-slate-500 dark:text-slate-400">
                10-band octave peaking EQ · Drag points on the curve or adjust faders below
              </p>
            </div>

            <div className="flex items-center gap-2">
              <button
                type="button"
                onClick={() => onToggleAudition(selectedApp.id)}
                aria-pressed={isAuditioning}
                className={`h-8 px-3 inline-flex items-center gap-1.5 rounded-lg text-[12.5px] font-medium transition-colors whitespace-nowrap shrink-0 ${
                  isAuditioning
                    ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                    : 'border border-black/[0.12] dark:border-white/[0.12] text-slate-700 dark:text-slate-200 hover:bg-black/[0.04] dark:hover:bg-white/[0.06]'
                }`}
              >
                {isAuditioning ? (
                  <>
                    <Square className="h-3 w-3 fill-current" />
                    <span>Stop Audition</span>
                  </>
                ) : (
                  <>
                    <Play className="h-3 w-3 fill-current" />
                    <span>Audition EQ</span>
                  </>
                )}
              </button>

              <button
                type="button"
                onClick={() => onResetAppEq(selectedApp.id)}
                className="h-8 px-3 inline-flex items-center gap-1.5 rounded-lg border border-black/[0.12] dark:border-white/[0.12] text-[12.5px] font-medium text-slate-700 dark:text-slate-200 hover:bg-black/[0.04] dark:hover:bg-white/[0.06] transition-colors whitespace-nowrap shrink-0"
              >
                <RotateCcw className="h-3.5 w-3.5" />
                <span>Flatten</span>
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
                className={`h-8 px-3.5 rounded-lg text-[12.5px] font-medium transition-colors whitespace-nowrap shrink-0 ${
                  selectedApp.effects.eqEnabled
                    ? 'bg-[#0A66E6] text-white dark:bg-[#3B8EFF]'
                    : 'bg-black/[0.06] text-slate-600 dark:bg-white/[0.08] dark:text-slate-300'
                }`}
              >
                {selectedApp.effects.eqEnabled ? 'EQ Enabled' : 'Bypassed'}
              </button>
            </div>
          </div>

          {/* Smooth Interactive Curve */}
          <div className="rounded-xl bg-black/[0.025] dark:bg-black/30 border border-black/[0.06] dark:border-white/[0.07] p-3">
            <EqCurve
              bands={selectedApp.bands}
              preampDb={selectedApp.preampDb}
              enabled={selectedApp.effects.eqEnabled}
              highPassHz={selectedApp.effects.highPassHz}
              spectrumBars={isAuditioning ? spectrumBars : undefined}
              onBandChange={(idx, db) => onUpdateAppBand(selectedApp.id, idx, db)}
            />
          </div>

          {/* 10 Vertical Band Faders + Preamp */}
          <div className="overflow-x-auto pb-1 thin-scroll">
            <div className="grid grid-cols-11 gap-2 min-w-[640px] pt-2">
              {/* Preamp */}
              <div className="flex flex-col items-center gap-2 pr-2 border-r border-black/[0.08] dark:border-white/[0.08]">
                <span className="text-[11px] font-mono tabular-nums text-slate-700 dark:text-slate-200 font-medium">
                  {formatDb(selectedApp.preampDb)}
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
                  className="eq-slider-vertical"
                />
                <span className="text-[11px] font-medium text-slate-500 dark:text-slate-400">
                  Preamp
                </span>
              </div>

              {EQ_BAND_FREQUENCIES.map((freq, idx) => {
                const value = selectedApp.bands[idx];
                return (
                  <div key={freq} className="flex flex-col items-center gap-2">
                    <span
                      className={`text-[11px] font-mono tabular-nums font-medium ${
                        Math.abs(value) > 0.1
                          ? 'text-[#0A66E6] dark:text-[#5CA1FF]'
                          : 'text-slate-500 dark:text-slate-400'
                      }`}
                    >
                      {formatDb(value)}
                    </span>
                    <input
                      type="range"
                      min={-12}
                      max={12}
                      step={0.5}
                      value={value}
                      aria-label={`${formatFrequencyShort(freq)} Hz equalizer band`}
                      onChange={(e) =>
                        onUpdateAppBand(selectedApp.id, idx as EqBandIndex, Number(e.target.value))
                      }
                      onDoubleClick={() => onUpdateAppBand(selectedApp.id, idx as EqBandIndex, 0)}
                      className="eq-slider-vertical"
                    />
                    <span className="text-[11px] font-mono text-slate-500 dark:text-slate-400">
                      {formatFrequencyShort(freq)}
                    </span>
                  </div>
                );
              })}
            </div>
          </div>

          {/* DSP Effects Rack */}
          <div className="pt-4 border-t border-black/[0.07] dark:border-white/[0.08] grid grid-cols-1 md:grid-cols-3 gap-4">
            <div className="space-y-2">
              <div className="flex items-center justify-between text-[12px]">
                <span className="font-medium text-slate-700 dark:text-slate-200">High-Pass Filter</span>
                <span className="font-mono tabular-nums text-slate-500 dark:text-slate-400">
                  {selectedApp.effects.highPassHz <= 20 ? 'Off' : `${selectedApp.effects.highPassHz} Hz`}
                </span>
              </div>
              <FaderSlider
                min={20}
                max={240}
                step={5}
                value={selectedApp.effects.highPassHz}
                label="High-pass filter cutoff frequency"
                compact
                onChange={(highPassHz) =>
                  onUpdateApp(selectedApp.id, {
                    effects: { ...selectedApp.effects, highPassHz },
                  })
                }
              />
            </div>

            <div className="space-y-2">
              <div className="flex items-center justify-between text-[12px]">
                <span className="font-medium text-slate-700 dark:text-slate-200">Stereo Pan</span>
                <span className="font-mono tabular-nums text-slate-500 dark:text-slate-400">
                  {selectedApp.effects.stereoPan === 0
                    ? 'Center'
                    : selectedApp.effects.stereoPan < 0
                      ? `L ${Math.round(Math.abs(selectedApp.effects.stereoPan) * 100)}%`
                      : `R ${Math.round(selectedApp.effects.stereoPan * 100)}%`}
                </span>
              </div>
              <FaderSlider
                min={-100}
                max={100}
                step={5}
                value={Math.round(selectedApp.effects.stereoPan * 100)}
                label="Stereo balance pan"
                compact
                onChange={(pan) =>
                  onUpdateApp(selectedApp.id, {
                    effects: { ...selectedApp.effects, stereoPan: pan / 100 },
                  })
                }
              />
            </div>

            <div className="flex items-center gap-2">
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
                className={`flex-1 h-11 px-3 rounded-lg border text-[12px] font-medium transition-colors ${
                  selectedApp.effects.magicBoost
                    ? 'border-[#0A66E6] dark:border-[#3B8EFF] bg-[#0A66E6]/10 dark:bg-[#3B8EFF]/15 text-[#0A66E6] dark:text-[#7BB4FF]'
                    : 'border-black/[0.1] dark:border-white/[0.1] text-slate-600 dark:text-slate-300'
                }`}
              >
                Magic Boost {selectedApp.effects.magicBoost ? 'On' : 'Off'}
              </button>

              <button
                type="button"
                onClick={() =>
                  onUpdateApp(selectedApp.id, {
                    effects: {
                      ...selectedApp.effects,
                      softLimiter: !selectedApp.effects.softLimiter,
                    },
                  })
                }
                aria-pressed={selectedApp.effects.softLimiter}
                className={`flex-1 h-11 px-3 rounded-lg border text-[12px] font-medium transition-colors ${
                  selectedApp.effects.softLimiter
                    ? 'border-[#0A66E6] dark:border-[#3B8EFF] bg-[#0A66E6]/10 dark:bg-[#3B8EFF]/15 text-[#0A66E6] dark:text-[#7BB4FF]'
                    : 'border-black/[0.1] dark:border-white/[0.1] text-slate-600 dark:text-slate-300'
                }`}
              >
                Limiter {selectedApp.effects.softLimiter ? 'On' : 'Off'}
              </button>
            </div>
          </div>
        </section>

        {/* Preset Library Sidebar */}
        <aside className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 p-4 space-y-4">
          <form onSubmit={handleSavePreset} className="space-y-2">
            <label htmlFor="save-preset-name" className="block text-[12.5px] font-semibold">
              Save Current Curve as Preset
            </label>
            <div className="flex items-center gap-2">
              <input
                id="save-preset-name"
                type="text"
                value={presetName}
                onChange={(e) => {
                  setPresetName(e.target.value);
                  if (presetError) setPresetError(null);
                }}
                placeholder="e.g. Late Night Desk"
                className="flex-1 min-w-0 h-8.5 px-2.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-transparent text-[12.5px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6] dark:focus:ring-[#3B8EFF]"
              />
              <button
                type="submit"
                className="h-8.5 px-3 inline-flex items-center gap-1.5 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] dark:hover:bg-[#5CA1FF] text-white text-[12px] font-medium transition-colors whitespace-nowrap shrink-0"
              >
                <Save className="h-3.5 w-3.5" />
                <span>Save</span>
              </button>
            </div>
            {presetError && <p className="text-[11.5px] text-red-500">{presetError}</p>}
          </form>

          {customPresets.length > 0 && (
            <div className="space-y-1.5 pt-3 border-t border-black/[0.07] dark:border-white/[0.08]">
              <h3 className="text-[11.5px] font-semibold text-slate-500 dark:text-slate-400">
                Custom Presets
              </h3>
              <div className="space-y-1">
                {customPresets.map((preset) => {
                  const active = selectedApp.presetId === preset.id;
                  return (
                    <div
                      key={preset.id}
                      className={`flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-lg transition-colors ${
                        active
                          ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF]'
                          : 'hover:bg-black/[0.04] dark:hover:bg-white/[0.05]'
                      }`}
                    >
                      <button
                        type="button"
                        onClick={() => onApplyPreset(selectedApp.id, preset.id)}
                        className="flex-1 text-left text-[12.5px] font-medium truncate"
                      >
                        {preset.name}
                      </button>
                      <button
                        type="button"
                        onClick={() => onDeleteCustomPreset(preset.id)}
                        aria-label={`Delete custom preset ${preset.name}`}
                        className="h-6 w-6 inline-flex items-center justify-center rounded text-slate-400 hover:text-red-500 transition-colors shrink-0"
                      >
                        <Trash2 className="h-3.5 w-3.5" />
                      </button>
                    </div>
                  );
                })}
              </div>
            </div>
          )}

          <div className="space-y-1.5 pt-3 border-t border-black/[0.07] dark:border-white/[0.08]">
            <h3 className="text-[11.5px] font-semibold text-slate-500 dark:text-slate-400">
              Built-in Presets
            </h3>
            <div className="space-y-1 max-h-[320px] overflow-y-auto thin-scroll pr-1">
              {builtInPresets.map((preset) => {
                const active = selectedApp.presetId === preset.id;
                return (
                  <button
                    key={preset.id}
                    type="button"
                    onClick={() => onApplyPreset(selectedApp.id, preset.id)}
                    className={`w-full text-left px-2.5 py-2 rounded-lg transition-colors ${
                      active
                        ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF]'
                        : 'hover:bg-black/[0.04] dark:hover:bg-white/[0.05] text-slate-700 dark:text-slate-200'
                    }`}
                  >
                    <div className="text-[12.5px] font-medium">{preset.name}</div>
                    {preset.description && (
                      <div className="text-[11px] text-slate-500 dark:text-slate-400 line-clamp-1">
                        {preset.description}
                      </div>
                    )}
                  </button>
                );
              })}
            </div>
          </div>
        </aside>
      </div>
    </div>
  );
}

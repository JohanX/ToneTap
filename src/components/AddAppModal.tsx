import React, { useState } from 'react';
import { Plus, X } from 'lucide-react';
import { APP_CATALOG } from '../data/defaults';
import type { AudioAppChannel, AuditionSignal } from '../types/audio';
import { generateBundleId, isValidAppName } from '../utils/audioMath';
import { AppGlyph } from './AppGlyph';

interface AddAppModalProps {
  open: boolean;
  existingApps: AudioAppChannel[];
  onClose: () => void;
  onAddApp: (app: AudioAppChannel) => void;
}

const ACCENT_CHOICES = ['#3B8EFF', '#1DB954', '#F97316', '#E11D48', '#8B5CF6', '#0D9488'];

export function AddAppModal({ open, existingApps, onClose, onAddApp }: AddAppModalProps) {
  const [name, setName] = useState('');
  const [category, setCategory] = useState<AudioAppChannel['category']>('Media');
  const [accentHex, setAccentHex] = useState(ACCENT_CHOICES[0]);
  const [signal, setSignal] = useState<AuditionSignal>('music');
  const [error, setError] = useState<string | null>(null);

  if (!open) return null;

  const availableCatalog = APP_CATALOG.filter(
    (entry) => !existingApps.some((a) => a.bundleId === entry.bundleId),
  );

  const createChannel = (
    entry: Pick<AudioAppChannel, 'id' | 'name' | 'bundleId' | 'category' | 'glyph' | 'accentHex' | 'auditionSignal'>,
  ) => {
    onAddApp({
      ...entry,
      volume: 100,
      overdriveEnabled: true,
      muted: false,
      solo: false,
      pinned: true,
      outputDeviceId: 'default',
      presetId: 'flat',
      preampDb: 0,
      bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      effects: {
        eqEnabled: true,
        highPassHz: 20,
        magicBoost: false,
        softLimiter: true,
        stereoPan: 0,
      },
      active: true,
      baseLevel: 0.56,
    });
    setName('');
    setError(null);
    onClose();
  };

  const handleCustomSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    const check = isValidAppName(name);
    if (!check.valid) {
      setError(check.error ?? 'Invalid application name.');
      return;
    }
    const slug = name.trim().toLowerCase().replace(/[^a-z0-9]+/g, '-');
    if (existingApps.some((a) => a.name.toLowerCase() === name.trim().toLowerCase())) {
      setError('This application is already in your mixer.');
      return;
    }
    createChannel({
      id: `${slug || 'app'}-${Date.now()}`,
      name: name.trim(),
      bundleId: generateBundleId(name),
      category,
      glyph: 'custom',
      accentHex,
      auditionSignal: signal,
    });
  };

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center p-4">
      <div
        className="absolute inset-0 bg-black/50 backdrop-blur-sm"
        onClick={onClose}
        aria-hidden="true"
      />
      <div
        role="dialog"
        aria-modal="true"
        aria-label="Add application to ToneTap"
        className="relative z-10 w-full max-w-lg rounded-2xl border border-black/[0.1] dark:border-white/[0.12] bg-white dark:bg-[#171920] shadow-2xl overflow-hidden text-slate-900 dark:text-slate-100"
      >
        <div className="flex items-center justify-between px-5 py-4 border-b border-black/[0.07] dark:border-white/[0.08]">
          <div>
            <h2 className="text-[16px] font-semibold">Add Application</h2>
            <p className="text-[12.5px] text-slate-500 dark:text-slate-400">
              Capture and route audio for another macOS application.
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close add application dialog"
            className="h-8 w-8 inline-flex items-center justify-center rounded-lg text-slate-500 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <div className="p-5 space-y-5 max-h-[75vh] overflow-y-auto thin-scroll">
          {availableCatalog.length > 0 && (
            <div className="space-y-2.5">
              <h3 className="text-[12px] font-semibold text-slate-500 dark:text-slate-400">
                Quick Add from Installed Apps
              </h3>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-2">
                {availableCatalog.map((entry) => (
                  <button
                    key={entry.id}
                    type="button"
                    onClick={() => createChannel(entry)}
                    className="flex items-center gap-3 p-2.5 rounded-xl border border-black/[0.08] dark:border-white/[0.08] hover:border-[#0A66E6]/60 dark:hover:border-[#3B8EFF]/60 hover:bg-black/[0.02] dark:hover:bg-white/[0.04] text-left transition-colors"
                  >
                    <AppGlyph glyph={entry.glyph} accentHex={entry.accentHex} name={entry.name} size="sm" />
                    <div className="min-w-0 flex-1">
                      <div className="text-[13px] font-medium truncate">{entry.name}</div>
                      <div className="text-[11px] text-slate-500 dark:text-slate-400 truncate">
                        {entry.category}
                      </div>
                    </div>
                    <Plus className="h-4 w-4 text-slate-400 shrink-0" />
                  </button>
                ))}
              </div>
            </div>
          )}

          <form onSubmit={handleCustomSubmit} className="space-y-3.5 pt-4 border-t border-black/[0.07] dark:border-white/[0.08]">
            <h3 className="text-[12px] font-semibold text-slate-500 dark:text-slate-400">
              Custom Application
            </h3>

            <div>
              <label htmlFor="custom-app-name" className="block text-[12px] font-medium mb-1">
                Application name
              </label>
              <input
                id="custom-app-name"
                type="text"
                value={name}
                onChange={(e) => {
                  setName(e.target.value);
                  if (error) setError(null);
                }}
                placeholder="e.g. Ableton Live"
                className="w-full h-9 px-3 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-transparent text-[13px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6] dark:focus:ring-[#3B8EFF]"
              />
              {error && <p className="mt-1 text-[12px] text-red-500">{error}</p>}
            </div>

            <div className="grid grid-cols-2 gap-3">
              <div>
                <label htmlFor="custom-app-category" className="block text-[12px] font-medium mb-1">
                  Category
                </label>
                <select
                  id="custom-app-category"
                  value={category}
                  onChange={(e) => setCategory(e.target.value as AudioAppChannel['category'])}
                  className="w-full h-9 px-2.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-white dark:bg-[#171920] text-[13px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6]"
                >
                  <option value="Media">Media</option>
                  <option value="Production">Production</option>
                  <option value="Communication">Communication</option>
                  <option value="Browser">Browser</option>
                  <option value="Utility">Utility</option>
                </select>
              </div>
              <div>
                <label htmlFor="custom-app-signal" className="block text-[12px] font-medium mb-1">
                  Audition signal
                </label>
                <select
                  id="custom-app-signal"
                  value={signal}
                  onChange={(e) => setSignal(e.target.value as AuditionSignal)}
                  className="w-full h-9 px-2.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-white dark:bg-[#171920] text-[13px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6]"
                >
                  <option value="music">Music synth</option>
                  <option value="voice">Vocal formants</option>
                  <option value="ambient">Ambient pad</option>
                  <option value="pink">Pink noise</option>
                </select>
              </div>
            </div>

            <div className="flex items-center justify-between pt-1">
              <div className="flex items-center gap-2">
                <span className="text-[12px] font-medium text-slate-500 dark:text-slate-400">Icon tint</span>
                <div className="flex items-center gap-1.5">
                  {ACCENT_CHOICES.map((hex) => (
                    <button
                      key={hex}
                      type="button"
                      onClick={() => setAccentHex(hex)}
                      aria-label={`Select color ${hex}`}
                      className={`h-5 w-5 rounded-full transition-transform ${
                        accentHex === hex ? 'ring-2 ring-offset-2 ring-[#0A66E6] dark:ring-offset-[#171920] scale-110' : ''
                      }`}
                      style={{ backgroundColor: hex }}
                    />
                  ))}
                </div>
              </div>

              <button
                type="submit"
                className="px-4 py-2 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] dark:hover:bg-[#5CA1FF] text-white text-[13px] font-medium transition-colors whitespace-nowrap shrink-0"
              >
                Add App
              </button>
            </div>
          </form>
        </div>
      </div>
    </div>
  );
}

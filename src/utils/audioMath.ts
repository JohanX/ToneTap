import {
  EQ_BAND_FREQUENCIES,
  type AudioAppChannel,
  type AudioDevice,
  type EqBands,
  type EqPreset,
} from '../types/audio';

export const MIN_EQ_DB = -12;
export const MAX_EQ_DB = 12;

export function clamp(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) return min;
  return Math.min(max, Math.max(min, value));
}

export function clampBandGain(db: number): number {
  return Math.round(clamp(db, MIN_EQ_DB, MAX_EQ_DB) * 2) / 2;
}

export function sanitizeVolume(percent: number, maxPercent = 400): number {
  return Math.round(clamp(percent, 0, clamp(maxPercent, 100, 400)));
}

/**
 * Converts a UI volume percentage (0..400%) to linear audio gain.
 * Uses a gentle perceptual taper below 100% and linear boost up to 400% (+12 dB).
 */
export function volumePercentToGain(percent: number, muted = false): number {
  if (muted || percent <= 0) return 0;
  const clamped = clamp(percent, 0, 400);
  if (clamped <= 100) {
    const normalized = clamped / 100;
    return Math.pow(normalized, 1.5);
  }
  // Overdrive: 100% -> 1.0 (0 dB), 200% -> 2.0 (+6 dB), 400% -> 4.0 (+12 dB)
  return clamped / 100;
}

export function gainToDb(gain: number): number {
  if (!Number.isFinite(gain) || gain <= 0.0001) return -Infinity;
  return 20 * Math.log10(gain);
}

export function dbToGain(db: number): number {
  if (!Number.isFinite(db) || db <= -90) return 0;
  return Math.pow(10, db / 20);
}

export function formatDb(db: number, showPlus = true): string {
  if (!Number.isFinite(db) || db <= -60) return '-∞ dB';
  const rounded = Math.round(db * 10) / 10;
  if (Object.is(rounded, -0) || rounded === 0) return '0.0 dB';
  const sign = rounded > 0 && showPlus ? '+' : '';
  return `${sign}${rounded.toFixed(1)} dB`;
}

export function formatVolumeDb(volumePercent: number, muted = false): string {
  if (muted || volumePercent <= 0) return 'Muted';
  const gain = volumePercentToGain(volumePercent, false);
  return formatDb(gainToDb(gain));
}

export function formatFrequency(hz: number): string {
  if (hz >= 1000) {
    const khz = hz / 1000;
    return Number.isInteger(khz) ? `${khz} kHz` : `${khz.toFixed(1)} kHz`;
  }
  return `${Math.round(hz)} Hz`;
}

export function formatFrequencyShort(hz: number): string {
  if (hz >= 1000) {
    return `${hz / 1000}k`;
  }
  return `${hz}`;
}

export function formatSampleRate(hz: number): string {
  return `${(hz / 1000).toFixed(hz % 1000 === 0 ? 0 : 1)} kHz`;
}

/**
 * Evaluates a smooth log-frequency EQ response curve (in dB) for SVG plotting.
 * Uses summed bell kernels centered at each octave band plus optional preamp and HPF rolloff.
 */
export interface EqCurvePoint {
  freq: number;
  x: number; // normalized 0..1 on log axis (20 Hz .. 20 kHz)
  db: number;
  y: number; // normalized 0..1 where 0 is +15 dB and 1 is -15 dB
}

export function freqToNormalizedX(freq: number, minFreq = 20, maxFreq = 20000): number {
  const f = clamp(freq, minFreq, maxFreq);
  return (Math.log10(f) - Math.log10(minFreq)) / (Math.log10(maxFreq) - Math.log10(minFreq));
}

export function dbToNormalizedY(db: number, rangeDb = 15): number {
  return clamp((rangeDb - db) / (rangeDb * 2), 0, 1);
}

export function computeEqResponseDb(
  freq: number,
  bands: EqBands,
  preampDb = 0,
  enabled = true,
  highPassHz = 20,
): number {
  if (!enabled) return 0;
  const logF = Math.log2(clamp(freq, 20, 20000));
  let total = preampDb * 0.65;

  for (let i = 0; i < EQ_BAND_FREQUENCIES.length; i++) {
    const center = EQ_BAND_FREQUENCIES[i];
    const logCenter = Math.log2(center);
    const distOct = logF - logCenter;
    // Peaking bell kernel with natural ~1.35 octave width matching Q≈1.41
    const influence = Math.exp(-Math.pow(distOct / 0.85, 2));
    total += bands[i] * influence;
  }

  // First-order / second-order high-pass filter rolloff preview
  if (highPassHz > 24) {
    const ratio = highPassHz / Math.max(freq, 1);
    const attenuation = -10 * Math.log10(1 + Math.pow(ratio, 4));
    total += attenuation;
  }

  return clamp(total, -18, 18);
}

export function computeEqCurvePoints(
  bands: EqBands,
  preampDb = 0,
  enabled = true,
  highPassHz = 20,
  samples = 96,
): EqCurvePoint[] {
  const minFreq = 20;
  const maxFreq = 20000;
  const logMin = Math.log10(minFreq);
  const logMax = Math.log10(maxFreq);
  const points: EqCurvePoint[] = [];

  for (let i = 0; i <= samples; i++) {
    const t = i / samples;
    const freq = Math.pow(10, logMin + t * (logMax - logMin));
    const db = computeEqResponseDb(freq, bands, preampDb, enabled, highPassHz);
    points.push({
      freq,
      x: t,
      db,
      y: dbToNormalizedY(db, 15),
    });
  }
  return points;
}

export function isValidPresetName(name: string, existingPresets: EqPreset[]): { valid: boolean; error?: string } {
  const trimmed = name.trim();
  if (trimmed.length === 0) {
    return { valid: false, error: 'Enter a preset name.' };
  }
  if (trimmed.length > 32) {
    return { valid: false, error: 'Preset name must be 32 characters or fewer.' };
  }
  const duplicate = existingPresets.some(
    (p) => p.name.trim().toLowerCase() === trimmed.toLowerCase(),
  );
  if (duplicate) {
    return { valid: false, error: 'A preset with this name already exists.' };
  }
  return { valid: true };
}

export function isValidAppName(name: string): { valid: boolean; error?: string } {
  const trimmed = name.trim();
  if (!trimmed) {
    return { valid: false, error: 'Application name is required.' };
  }
  if (trimmed.length > 36) {
    return { valid: false, error: 'Application name must be 36 characters or fewer.' };
  }
  return { valid: true };
}

export function isValidDeviceName(name: string, existing: AudioDevice[]): { valid: boolean; error?: string } {
  const trimmed = name.trim();
  if (!trimmed) {
    return { valid: false, error: 'Device name is required.' };
  }
  if (trimmed.length > 40) {
    return { valid: false, error: 'Device name must be 40 characters or fewer.' };
  }
  if (existing.some((d) => d.name.trim().toLowerCase() === trimmed.toLowerCase())) {
    return { valid: false, error: 'A device with this name already exists.' };
  }
  return { valid: true };
}

export function isEffectivelyAudible(app: AudioAppChannel, allApps: AudioAppChannel[]): boolean {
  if (app.muted || app.volume <= 0) return false;
  const anySolo = allApps.some((a) => a.solo);
  if (anySolo && !app.solo) return false;
  return true;
}

export function resolveOutputDevice(
  outputDeviceId: string,
  devices: AudioDevice[],
  defaultOutputId: string,
): AudioDevice | undefined {
  const targetId = outputDeviceId === 'default' ? defaultOutputId : outputDeviceId;
  return (
    devices.find((d) => d.id === targetId && d.kind !== 'input') ??
    devices.find((d) => d.id === defaultOutputId) ??
    devices.find((d) => d.kind !== 'input')
  );
}

export function applyPresetToApp(app: AudioAppChannel, preset: EqPreset): AudioAppChannel {
  return {
    ...app,
    presetId: preset.id,
    preampDb: preset.preampDb,
    bands: [...preset.bands] as EqBands,
    effects: {
      ...app.effects,
      eqEnabled: true,
    },
  };
}

export function createCustomPreset(
  name: string,
  bands: EqBands,
  preampDb: number,
  existingPresets: EqPreset[],
): EqPreset {
  const slug = name
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
  let id = `custom-${slug || 'preset'}`;
  let counter = 2;
  while (existingPresets.some((p) => p.id === id)) {
    id = `custom-${slug || 'preset'}-${counter}`;
    counter += 1;
  }
  return {
    id,
    name: name.trim(),
    category: 'custom',
    preampDb: clampBandGain(preampDb),
    bands: bands.map((b) => clampBandGain(b)) as EqBands,
    description: 'Custom saved preset',
  };
}

export function countAppsRoutedToDevice(
  deviceId: string,
  apps: AudioAppChannel[],
  defaultOutputId: string,
): number {
  return apps.filter((app) => {
    const resolved = app.outputDeviceId === 'default' ? defaultOutputId : app.outputDeviceId;
    return resolved === deviceId;
  }).length;
}

export function generateBundleId(name: string): string {
  const clean = name
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '');
  return `com.user.${clean || 'app'}`;
}

/**
 * Computes left/right channel gain multipliers for a stereo balance control (-1 = full L, 0 = center, +1 = full R).
 * Preserves unity (1.0) on the dominant side without boosting above 0 dB.
 */
export function computeStereoBalanceGains(balance: number): { left: number; right: number } {
  const b = clamp(balance, -1, 1);
  if (b === 0) return { left: 1, right: 1 };
  if (b < 0) return { left: 1, right: Math.round((1 + b) * 1000) / 1000 };
  return { left: Math.round((1 - b) * 1000) / 1000, right: 1 };
}

export function formatBalance(balance: number): string {
  const b = clamp(balance, -1, 1);
  if (Math.abs(b) < 0.02) return 'Center';
  const pct = Math.round(Math.abs(b) * 100);
  return b < 0 ? `L ${pct}%` : `R ${pct}%`;
}

/**
 * Returns true when an output device requires ToneTap's software CoreAudio Process Tap
 * to control volume (e.g. M-Audio AIR 192|4 or user-enabled override).
 */
export function deviceUsesSoftwareVolume(device: AudioDevice | undefined): boolean {
  if (!device) return false;
  if (device.softwareVolumeOverride) return true;
  return device.hasHardwareVolume === false;
}


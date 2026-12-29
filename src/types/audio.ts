export const EQ_BAND_FREQUENCIES = [
  32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
] as const;

export type EqBandIndex = 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9;

export type EqBands = [
  number,
  number,
  number,
  number,
  number,
  number,
  number,
  number,
  number,
  number,
];

export type DeviceKind = 'output' | 'input' | 'virtual';

export type SampleRate = 44100 | 48000 | 88200 | 96000 | 192000;

export type AuditionSignal = 'music' | 'voice' | 'ambient' | 'pink';

export type WorkspaceView = 'mixer' | 'equalizer' | 'routing' | 'macos';

export type AppGlyphKey =
  | 'spotify'
  | 'logic'
  | 'safari'
  | 'zoom'
  | 'discord'
  | 'music'
  | 'finalcut'
  | 'slack'
  | 'chrome'
  | 'meet'
  | 'facetime'
  | 'vlc'
  | 'custom';

export interface AudioDevice {
  id: string;
  name: string;
  kind: DeviceKind;
  transport: string;
  sampleRate: SampleRate;
  bitDepth: 16 | 24 | 32;
  channels: number;
  volume: number; // 0 to 100
  muted: boolean;
  balance: number; // -1 (L) to 1 (R)
  magicBoost: boolean;
  connected: boolean;
  isVirtual?: boolean;
  /** False for class-compliant USB interfaces (e.g. M-Audio AIR 192|4) that omit macOS volume controls. */
  hasHardwareVolume?: boolean;
  /** Forces ToneTap software volume Tap interception even if hardware control exists. */
  softwareVolumeOverride?: boolean;
}

export interface EqPreset {
  id: string;
  name: string;
  category: 'built-in' | 'custom';
  preampDb: number; // -12 to +12
  bands: EqBands; // each -12 to +12 dB
  description?: string;
}

export interface AppEffects {
  eqEnabled: boolean;
  highPassHz: number; // 20 (off) to 240 Hz
  magicBoost: boolean;
  softLimiter: boolean;
  stereoPan: number; // -1 to 1
}

export interface AudioAppChannel {
  id: string;
  name: string;
  bundleId: string;
  category: 'Media' | 'Communication' | 'Production' | 'Browser' | 'Utility';
  glyph: AppGlyphKey;
  accentHex: string;
  volume: number; // 0 to 400 (with overdrive)
  overdriveEnabled: boolean;
  muted: boolean;
  solo: boolean;
  pinned: boolean;
  outputDeviceId: string; // 'default' or AudioDevice.id
  presetId: string;
  preampDb: number;
  bands: EqBands;
  effects: AppEffects;
  active: boolean; // whether app is currently producing audio
  auditionSignal: AuditionSignal;
  baseLevel: number; // 0 to 1 simulation energy when active
}

export interface SystemState {
  defaultOutputId: string;
  defaultInputId: string;
  effectsOutputId: string;
  effectsVolume: number; // 0 to 100
  effectsMuted: boolean;
  overdriveCap: 200 | 400;
  launchAtLogin: boolean;
  showMenuBarMeters: boolean;
  globalShortcut: string;
  theme: 'dark' | 'light';
}

export interface ToneTapStore {
  devices: AudioDevice[];
  apps: AudioAppChannel[];
  presets: EqPreset[];
  system: SystemState;
}

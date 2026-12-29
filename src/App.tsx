import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Volume2 } from 'lucide-react';
import { audioEngine } from './audio/webAudioEngine';
import { AddAppModal } from './components/AddAppModal';
import { MenuBar } from './components/MenuBar';
import { SoundSourcePopover, type DrawerMode } from './components/SoundSourcePopover';
import { INITIAL_STORE } from './data/defaults';
import type {
  AudioAppChannel,
  AudioDevice,
  EqBandIndex,
  EqBands,
  SystemState,
  ToneTapStore,
} from './types/audio';
import {
  applyPresetToApp,
  clampBandGain,
  createCustomPreset,
  isEffectivelyAudible,
} from './utils/audioMath';

const STORAGE_KEY = 'tonetap-macos27-store-v1';
const WALLPAPER_URL = '/src/assets/images/macos_studio_wallpaper_1798551521933.jpg';

function loadInitialStore(): ToneTapStore {
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return INITIAL_STORE;
    const parsed = JSON.parse(raw) as Partial<ToneTapStore>;
    if (!parsed || !Array.isArray(parsed.apps) || !Array.isArray(parsed.devices) || !parsed.system) {
      return INITIAL_STORE;
    }
    const existingDevices = parsed.devices.length ? parsed.devices : INITIAL_STORE.devices;
    const hasMAudioOut = existingDevices.some((d) => d.id === 'm-audio-air-192-4');
    const hasMAudioIn = existingDevices.some((d) => d.id === 'm-audio-air-192-4-in');
    const mergedDevices = [
      ...(!hasMAudioOut
        ? INITIAL_STORE.devices.filter((d) => d.id === 'm-audio-air-192-4')
        : []),
      ...existingDevices,
      ...(!hasMAudioIn
        ? INITIAL_STORE.devices.filter((d) => d.id === 'm-audio-air-192-4-in')
        : []),
    ];
    return {
      devices: mergedDevices,
      apps: parsed.apps,
      presets:
        Array.isArray(parsed.presets) && parsed.presets.length
          ? parsed.presets
          : INITIAL_STORE.presets,
      system: { ...INITIAL_STORE.system, ...parsed.system },
    };
  } catch {
    return INITIAL_STORE;
  }
}

export default function App() {
  const [store, setStore] = useState<ToneTapStore>(loadInitialStore);
  const [selectedAppId, setSelectedAppId] = useState<string>(() => store.apps[0]?.id ?? 'spotify');
  const [popoverOpen, setPopoverOpen] = useState(true);
  const [drawer, setDrawer] = useState<DrawerMode>('none');
  const [addModalOpen, setAddModalOpen] = useState(false);
  const [auditioningAppId, setAuditioningAppId] = useState<string | null>(null);
  const [levels, setLevels] = useState<Record<string, number>>({});
  const [spectrumBars, setSpectrumBars] = useState<number[]>(() => new Array(28).fill(0));
  const [toast, setToast] = useState<string | null>(null);
  const [wallpaperFailed, setWallpaperFailed] = useState(false);

  const toastTimerRef = useRef<number | null>(null);

  const showToast = useCallback((message: string) => {
    setToast(message);
    if (toastTimerRef.current !== null) {
      window.clearTimeout(toastTimerRef.current);
    }
    toastTimerRef.current = window.setTimeout(() => setToast(null), 2400);
  }, []);

  // Persist state in localStorage
  useEffect(() => {
    try {
      window.localStorage.setItem(STORAGE_KEY, JSON.stringify(store));
    } catch {
      // Ignore quota errors
    }
  }, [store]);

  // Sync Tailwind v4 class-based dark mode on <html> without mid-fade flicker
  useEffect(() => {
    const root = document.documentElement;
    root.classList.add('theme-switching');
    if (store.system.theme === 'dark') {
      root.classList.add('dark');
    } else {
      root.classList.remove('dark');
    }
    const raf = window.requestAnimationFrame(() => {
      window.requestAnimationFrame(() => {
        root.classList.remove('theme-switching');
      });
    });
    return () => window.cancelAnimationFrame(raf);
  }, [store.system.theme]);

  // Global keyboard shortcut (Cmd/Ctrl+M toggles menu bar popover)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'm') {
        e.preventDefault();
        setPopoverOpen((prev) => !prev);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  const defaultOutput = useMemo(
    () =>
      store.devices.find((d) => d.id === store.system.defaultOutputId) ??
      store.devices.find((d) => d.kind !== 'input'),
    [store.devices, store.system.defaultOutputId],
  );

  // Keep Web Audio DSP engine synced with live state while auditioning (including global balance!)
  useEffect(() => {
    if (!auditioningAppId) return;
    const app = store.apps.find((a) => a.id === auditioningAppId);
    if (!app) {
      audioEngine.stop();
      setAuditioningAppId(null);
      return;
    }
    const audible = isEffectivelyAudible(app, store.apps);
    audioEngine.syncParams(
      { ...app, muted: !audible },
      defaultOutput?.volume ?? 70,
      defaultOutput?.muted ?? false,
      defaultOutput?.balance ?? 0,
    );
  }, [auditioningAppId, store.apps, defaultOutput]);

  useEffect(() => {
    return () => {
      audioEngine.stop();
      if (toastTimerRef.current !== null) window.clearTimeout(toastTimerRef.current);
    };
  }, []);

  // Gentle live stereo metering loop
  useEffect(() => {
    const id = window.setInterval(() => {
      const nextLevels: Record<string, number> = {};
      const now = performance.now() / 1000;
      const realRms = auditioningAppId ? audioEngine.getLevelRms() : 0;

      store.apps.forEach((app, idx) => {
        if (!app.active || !isEffectivelyAudible(app, store.apps)) {
          nextLevels[app.id] = 0;
          return;
        }
        if (auditioningAppId === app.id && realRms > 0.01) {
          nextLevels[app.id] = Math.min(1.2, realRms * Math.min(1.6, app.volume / 85));
          return;
        }
        const wave =
          0.5 +
          0.25 * Math.sin(now * (2.6 + idx * 0.45) + idx * 1.3) +
          0.18 * Math.sin(now * (5.9 + idx * 0.7));
        const gainScale = Math.min(1.5, Math.pow(app.volume / 100, 0.85));
        nextLevels[app.id] = Math.max(0.05, Math.min(1.18, app.baseLevel * wave * gainScale));
      });

      setLevels(nextLevels);
      if (auditioningAppId) {
        setSpectrumBars(audioEngine.getSpectrumBars(28));
      } else {
        setSpectrumBars((prev) => (prev.some((v) => v > 0) ? new Array(28).fill(0) : prev));
      }
    }, 110);

    return () => window.clearInterval(id);
  }, [store.apps, auditioningAppId]);

  const handleUpdateSystem = useCallback((patch: Partial<SystemState>) => {
    setStore((prev) => ({
      ...prev,
      system: { ...prev.system, ...patch },
    }));
  }, []);

  const handleUpdateDevice = useCallback((deviceId: string, patch: Partial<AudioDevice>) => {
    setStore((prev) => ({
      ...prev,
      devices: prev.devices.map((d) => (d.id === deviceId ? { ...d, ...patch } : d)),
    }));
  }, []);

  const handleUpdateApp = useCallback((appId: string, patch: Partial<AudioAppChannel>) => {
    setStore((prev) => ({
      ...prev,
      apps: prev.apps.map((a) => (a.id === appId ? { ...a, ...patch } : a)),
    }));
  }, []);

  const handleUpdateAppBand = useCallback((appId: string, bandIndex: EqBandIndex, db: number) => {
    setStore((prev) => ({
      ...prev,
      apps: prev.apps.map((a) => {
        if (a.id !== appId) return a;
        const nextBands = [...a.bands] as EqBands;
        nextBands[bandIndex] = clampBandGain(db);
        return {
          ...a,
          presetId: 'custom',
          bands: nextBands,
          effects: { ...a.effects, eqEnabled: true },
        };
      }),
    }));
  }, []);

  const handleApplyPreset = useCallback((appId: string, presetId: string) => {
    if (presetId === 'custom') return;
    setStore((prev) => {
      const preset = prev.presets.find((p) => p.id === presetId);
      if (!preset) return prev;
      return {
        ...prev,
        apps: prev.apps.map((a) => (a.id === appId ? applyPresetToApp(a, preset) : a)),
      };
    });
  }, []);

  const handleSaveCustomPreset = useCallback(
    (appId: string, name: string) => {
      setStore((prev) => {
        const app = prev.apps.find((a) => a.id === appId);
        if (!app) return prev;
        const created = createCustomPreset(name, app.bands, app.preampDb, prev.presets);
        return {
          ...prev,
          presets: [...prev.presets, created],
          apps: prev.apps.map((a) => (a.id === appId ? { ...a, presetId: created.id } : a)),
        };
      });
      showToast(`Saved EQ preset "${name}"`);
    },
    [showToast],
  );

  const handleDeleteCustomPreset = useCallback(
    (presetId: string) => {
      setStore((prev) => ({
        ...prev,
        presets: prev.presets.filter((p) => !(p.id === presetId && p.category === 'custom')),
        apps: prev.apps.map((a) => (a.presetId === presetId ? { ...a, presetId: 'custom' } : a)),
      }));
      showToast('Deleted custom preset');
    },
    [showToast],
  );

  const handleResetAppEq = useCallback((appId: string) => {
    setStore((prev) => ({
      ...prev,
      apps: prev.apps.map((a) =>
        a.id === appId
          ? {
              ...a,
              presetId: 'flat',
              preampDb: 0,
              bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
              effects: { ...a.effects, highPassHz: 20, stereoPan: 0 },
            }
          : a,
      ),
    }));
  }, []);

  const handleToggleAudition = useCallback(
    (appId: string) => {
      if (auditioningAppId === appId) {
        audioEngine.stop();
        setAuditioningAppId(null);
        return;
      }
      const app = store.apps.find((a) => a.id === appId);
      if (!app) return;
      const audible = isEffectivelyAudible(app, store.apps);
      audioEngine.startAudition(
        { ...app, muted: !audible },
        defaultOutput?.volume ?? 70,
        defaultOutput?.muted ?? false,
      );
      setAuditioningAppId(appId);
      setSelectedAppId(appId);
      showToast(`Listening to ${app.name} through live EQ`);
    },
    [auditioningAppId, store.apps, defaultOutput, showToast],
  );

  const handleAddApp = useCallback(
    (app: AudioAppChannel) => {
      setStore((prev) => ({ ...prev, apps: [app, ...prev.apps] }));
      setSelectedAppId(app.id);
      showToast(`Added ${app.name}`);
    },
    [showToast],
  );

  const handleRemoveApp = useCallback(
    (appId: string) => {
      if (auditioningAppId === appId) {
        audioEngine.stop();
        setAuditioningAppId(null);
      }
      setStore((prev) => {
        const nextApps = prev.apps.filter((a) => a.id !== appId);
        if (selectedAppId === appId) {
          setSelectedAppId(nextApps[0]?.id ?? '');
        }
        return { ...prev, apps: nextApps };
      });
    },
    [auditioningAppId, selectedAppId],
  );

  const handleAddVirtualDevice = useCallback(
    (device: AudioDevice) => {
      setStore((prev) => ({ ...prev, devices: [...prev.devices, device] }));
      showToast(`Created virtual bus "${device.name}"`);
    },
    [showToast],
  );

  const handleRemoveDevice = useCallback(
    (deviceId: string) => {
      setStore((prev) => ({
        ...prev,
        devices: prev.devices.filter((d) => d.id !== deviceId),
        apps: prev.apps.map((a) =>
          a.outputDeviceId === deviceId ? { ...a, outputDeviceId: 'default' } : a,
        ),
        system:
          prev.system.defaultOutputId === deviceId
            ? { ...prev.system, defaultOutputId: 'mbp-speakers' }
            : prev.system,
      }));
      showToast('Removed virtual output bus');
    },
    [showToast],
  );

  const handleResetDefaults = useCallback(() => {
    audioEngine.stop();
    setAuditioningAppId(null);
    setStore(INITIAL_STORE);
    setSelectedAppId(INITIAL_STORE.apps[0].id);
    showToast('Restored default ToneTap configuration');
  }, [showToast]);

  const auditioningApp = store.apps.find((a) => a.id === auditioningAppId) ?? null;

  return (
    <div className="min-h-screen w-full relative overflow-x-hidden bg-[#ECEFF4] dark:bg-[#090B0F] text-slate-900 dark:text-slate-100">
      {/* Full-screen macOS 27 Studio Desktop Wallpaper */}
      <div
        className="fixed inset-0 overflow-hidden"
        aria-hidden="true"
        onClick={() => {
          if (drawer !== 'none') setDrawer('none');
        }}
      >
        {!wallpaperFailed ? (
          <img
            src={WALLPAPER_URL}
            alt=""
            referrerPolicy="no-referrer"
            onError={() => setWallpaperFailed(true)}
            className="w-full h-full object-cover opacity-35 dark:opacity-95 scale-[1.01]"
          />
        ) : (
          <div className="w-full h-full bg-gradient-to-br from-slate-200 via-slate-100 to-slate-300 dark:from-[#0C0F16] dark:via-[#0E121A] dark:to-[#090B10]" />
        )}
        <div className="absolute inset-0 bg-gradient-to-b from-white/45 via-white/25 to-white/40 dark:from-black/25 dark:via-black/15 dark:to-black/35" />
      </div>

      {/* Authentic macOS 27+ Top Menu Bar */}
      <MenuBar
        popoverOpen={popoverOpen}
        onTogglePopover={() => setPopoverOpen((prev) => !prev)}
        systemMuted={defaultOutput?.muted ?? false}
        systemVolume={defaultOutput?.volume ?? 0}
        theme={store.system.theme}
        onToggleTheme={() =>
          handleUpdateSystem({ theme: store.system.theme === 'dark' ? 'light' : 'dark' })
        }
        auditioningName={auditioningApp?.name ?? null}
        onStopAudition={() => {
          audioEngine.stop();
          setAuditioningAppId(null);
        }}
      />

      {/* Compact SoundSource-style Popover anchored top-right beneath Menu Bar */}
      <main className="relative z-10 min-h-[calc(100vh-36px)] flex flex-col items-end">
        <SoundSourcePopover
          open={popoverOpen}
          drawer={drawer}
          onChangeDrawer={setDrawer}
          onClose={() => {
            setDrawer('none');
            setPopoverOpen(false);
          }}
          devices={store.devices}
          apps={store.apps}
          presets={store.presets}
          system={store.system}
          selectedAppId={selectedAppId}
          auditioningAppId={auditioningAppId}
          levels={levels}
          spectrumBars={spectrumBars}
          onSelectApp={setSelectedAppId}
          onUpdateDevice={handleUpdateDevice}
          onUpdateSystem={handleUpdateSystem}
          onUpdateApp={handleUpdateApp}
          onUpdateAppBand={handleUpdateAppBand}
          onApplyPreset={handleApplyPreset}
          onSaveCustomPreset={handleSaveCustomPreset}
          onDeleteCustomPreset={handleDeleteCustomPreset}
          onResetAppEq={handleResetAppEq}
          onToggleAudition={handleToggleAudition}
          onRemoveApp={handleRemoveApp}
          onOpenAddApp={() => setAddModalOpen(true)}
          onAddVirtualDevice={handleAddVirtualDevice}
          onRemoveDevice={handleRemoveDevice}
          onResetDefaults={handleResetDefaults}
        />

        {/* Quiet reopen prompt when popover is collapsed */}
        {!popoverOpen && (
          <div className="absolute bottom-8 left-1/2 -translate-x-1/2">
            <button
              type="button"
              onClick={() => setPopoverOpen(true)}
              className="inline-flex items-center gap-2 px-4 py-2 rounded-full border border-black/[0.1] dark:border-white/[0.14] bg-white/75 dark:bg-[#171920]/75 backdrop-blur-2xl text-[12.5px] font-medium shadow-lg hover:bg-white dark:hover:bg-[#1E222B] transition-colors whitespace-nowrap"
            >
              <Volume2 className="h-3.5 w-3.5 text-[#0A66E6] dark:text-[#5CA1FF]" />
              <span>Open ToneTap from Menu Bar</span>
            </button>
          </div>
        )}
      </main>

      {/* Add App Modal */}
      <AddAppModal
        open={addModalOpen}
        existingApps={store.apps}
        onClose={() => setAddModalOpen(false)}
        onAddApp={handleAddApp}
      />

      {/* Transient toast notification */}
      {toast && (
        <div
          role="status"
          aria-live="polite"
          className="fixed bottom-4 left-4 z-50 px-3.5 py-2 rounded-xl border border-black/[0.1] dark:border-white/[0.14] bg-white/92 dark:bg-[#1C2029]/92 backdrop-blur-xl shadow-lg text-[12px] font-medium"
        >
          {toast}
        </div>
      )}
    </div>
  );
}

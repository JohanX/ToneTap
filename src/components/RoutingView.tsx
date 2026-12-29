import React, { useState } from 'react';
import { Check, Headphones, Plus, Trash2, Volume2, VolumeX } from 'lucide-react';
import type { AudioAppChannel, AudioDevice, SampleRate, SystemState } from '../types/audio';
import {
  countAppsRoutedToDevice,
  formatSampleRate,
  isValidDeviceName,
} from '../utils/audioMath';
import { AppGlyph } from './AppGlyph';
import { FaderSlider } from './FaderSlider';

interface RoutingViewProps {
  devices: AudioDevice[];
  apps: AudioAppChannel[];
  system: SystemState;
  onUpdateApp: (appId: string, patch: Partial<AudioAppChannel>) => void;
  onUpdateDevice: (deviceId: string, patch: Partial<AudioDevice>) => void;
  onUpdateSystem: (patch: Partial<SystemState>) => void;
  onAddVirtualDevice: (device: AudioDevice) => void;
  onRemoveDevice: (deviceId: string) => void;
}

const SAMPLE_RATES: SampleRate[] = [44100, 48000, 88200, 96000];

export function RoutingView({
  devices,
  apps,
  system,
  onUpdateApp,
  onUpdateDevice,
  onUpdateSystem,
  onAddVirtualDevice,
  onRemoveDevice,
}: RoutingViewProps) {
  const [virtualName, setVirtualName] = useState('');
  const [virtualChannels, setVirtualChannels] = useState(2);
  const [virtualError, setVirtualError] = useState<string | null>(null);

  const outputDevices = devices.filter((d) => d.kind !== 'input');
  const inputDevices = devices.filter((d) => d.kind === 'input');

  const handleCreateVirtual = (e: React.FormEvent) => {
    e.preventDefault();
    const check = isValidDeviceName(virtualName, devices);
    if (!check.valid) {
      setVirtualError(check.error ?? 'Enter a valid device name.');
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
    });
    setVirtualName('');
    setVirtualError(null);
  };

  return (
    <div className="space-y-6">
      {/* Interactive Patchbay Matrix */}
      <section
        aria-label="Audio routing patchbay matrix"
        className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 overflow-hidden"
      >
        <div className="flex flex-wrap items-center justify-between gap-3 px-5 py-4 border-b border-black/[0.07] dark:border-white/[0.08]">
          <div>
            <h2 className="text-[16px] font-semibold tracking-tight text-slate-900 dark:text-slate-100">
              Output Patchbay Matrix
            </h2>
            <p className="text-[12.5px] text-slate-500 dark:text-slate-400">
              Click any crosspoint to route an application directly to that output device.
            </p>
          </div>
          <span className="text-[12px] text-slate-500 dark:text-slate-400 tabular-nums">
            {apps.length} sources · {outputDevices.length} outputs
          </span>
        </div>

        <div className="overflow-x-auto thin-scroll">
          <table className="w-full border-collapse min-w-[680px]">
            <thead>
              <tr className="border-b border-black/[0.07] dark:border-white/[0.08] bg-black/[0.02] dark:bg-white/[0.02]">
                <th className="text-left px-5 py-3 text-[12px] font-semibold text-slate-500 dark:text-slate-400 w-[220px]">
                  Application Source
                </th>
                {outputDevices.map((device) => {
                  const count = countAppsRoutedToDevice(
                    device.id,
                    apps,
                    system.defaultOutputId,
                  );
                  const isDefault = device.id === system.defaultOutputId;
                  return (
                    <th
                      key={device.id}
                      className="px-3 py-3 text-center align-bottom min-w-[128px]"
                    >
                      <div className="text-[12px] font-semibold text-slate-800 dark:text-slate-100 truncate max-w-[140px] mx-auto">
                        {device.name}
                      </div>
                      <div className="text-[10.5px] font-normal text-slate-500 dark:text-slate-400 tabular-nums">
                        {isDefault ? 'Default · ' : ''}
                        {count} {count === 1 ? 'app' : 'apps'}
                      </div>
                    </th>
                  );
                })}
              </tr>
            </thead>
            <tbody className="divide-y divide-black/[0.06] dark:divide-white/[0.07]">
              {apps.map((app) => {
                const resolvedId =
                  app.outputDeviceId === 'default'
                    ? system.defaultOutputId
                    : app.outputDeviceId;

                return (
                  <tr
                    key={app.id}
                    className="hover:bg-black/[0.015] dark:hover:bg-white/[0.02] transition-colors"
                  >
                    <td className="px-5 py-3">
                      <div className="flex items-center gap-2.5">
                        <AppGlyph glyph={app.glyph} accentHex={app.accentHex} name={app.name} size="sm" />
                        <div className="min-w-0">
                          <div className="text-[13px] font-semibold truncate">{app.name}</div>
                          <div className="text-[11px] text-slate-500 dark:text-slate-400">
                            {app.outputDeviceId === 'default' ? 'Follows System Default' : 'Dedicated Route'}
                          </div>
                        </div>
                      </div>
                    </td>

                    {outputDevices.map((device) => {
                      const isRouted = resolvedId === device.id;
                      return (
                        <td key={device.id} className="px-3 py-3 text-center">
                          <button
                            type="button"
                            onClick={() =>
                              onUpdateApp(app.id, { outputDeviceId: device.id })
                            }
                            aria-label={`Route ${app.name} to ${device.name}`}
                            aria-pressed={isRouted}
                            className={`h-8 w-8 mx-auto inline-flex items-center justify-center rounded-lg border transition-colors ${
                              isRouted
                                ? 'border-[#0A66E6] bg-[#0A66E6] text-white dark:border-[#3B8EFF] dark:bg-[#3B8EFF]'
                                : 'border-black/[0.1] dark:border-white/[0.1] text-transparent hover:border-[#0A66E6]/60 dark:hover:border-[#3B8EFF]/60 hover:bg-[#0A66E6]/[0.06]'
                            }`}
                          >
                            <Check className="h-4 w-4" strokeWidth={2.6} />
                          </button>
                        </td>
                      );
                    })}
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </section>

      {/* Output Device Inspector & Add Virtual Bus */}
      <div className="grid grid-cols-1 xl:grid-cols-[minmax(0,1fr)_340px] gap-5 items-start">
        <section
          aria-label="Audio output and input hardware devices"
          className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 overflow-hidden"
        >
          <div className="px-5 py-3.5 border-b border-black/[0.07] dark:border-white/[0.08]">
            <h3 className="text-[15px] font-semibold">Audio Devices</h3>
            <p className="text-[12px] text-slate-500 dark:text-slate-400">
              Manage sample rates, default output selection, and virtual loopback buses.
            </p>
          </div>

          <div className="divide-y divide-black/[0.06] dark:divide-white/[0.07]">
            {[...outputDevices, ...inputDevices].map((device) => {
              const isDefaultOut = device.id === system.defaultOutputId;
              const isDefaultIn = device.id === system.defaultInputId;
              return (
                <div
                  key={device.id}
                  className="px-5 py-3.5 flex flex-col md:flex-row md:items-center justify-between gap-3"
                >
                  <div className="flex items-center gap-3 min-w-0 md:w-[240px] shrink-0">
                    <span className="h-8 w-8 rounded-lg bg-black/[0.05] dark:bg-white/[0.07] flex items-center justify-center text-slate-600 dark:text-slate-300 shrink-0">
                      <Headphones className="h-4 w-4" />
                    </span>
                    <div className="min-w-0">
                      <div className="text-[13.5px] font-semibold truncate">{device.name}</div>
                      <div className="text-[11px] text-slate-500 dark:text-slate-400">
                        {device.transport} · {device.channels}ch · {device.bitDepth}-bit
                      </div>
                    </div>
                  </div>

                  <div className="flex-1 flex items-center gap-2.5 max-w-[220px]">
                    <button
                      type="button"
                      onClick={() => onUpdateDevice(device.id, { muted: !device.muted })}
                      aria-label={device.muted ? `Unmute ${device.name}` : `Mute ${device.name}`}
                      className={`h-7 w-7 inline-flex items-center justify-center rounded-md shrink-0 transition-colors ${
                        device.muted
                          ? 'bg-red-500/15 text-red-600 dark:text-red-400'
                          : 'text-slate-500 dark:text-slate-400 hover:bg-black/[0.06] dark:hover:bg-white/[0.08]'
                      }`}
                    >
                      {device.muted ? <VolumeX className="h-3.5 w-3.5" /> : <Volume2 className="h-3.5 w-3.5" />}
                    </button>
                    <FaderSlider
                      value={device.volume}
                      max={100}
                      muted={device.muted}
                      label={`${device.name} volume`}
                      compact
                      onChange={(volume) =>
                        onUpdateDevice(device.id, { volume, muted: volume === 0 ? true : false })
                      }
                    />
                    <span className="w-9 text-right text-[11.5px] font-mono tabular-nums text-slate-600 dark:text-slate-300 shrink-0">
                      {device.volume}%
                    </span>
                  </div>

                  <div className="flex items-center gap-2 shrink-0">
                    <label htmlFor={`sr-${device.id}`} className="sr-only">
                      Sample rate for {device.name}
                    </label>
                    <select
                      id={`sr-${device.id}`}
                      value={device.sampleRate}
                      onChange={(e) =>
                        onUpdateDevice(device.id, {
                          sampleRate: Number(e.target.value) as SampleRate,
                        })
                      }
                      className="h-7 px-2 rounded-md border border-black/[0.1] dark:border-white/[0.1] bg-white dark:bg-[#1E222B] text-[11.5px] font-mono cursor-pointer"
                    >
                      {SAMPLE_RATES.map((sr) => (
                        <option key={sr} value={sr}>
                          {formatSampleRate(sr)}
                        </option>
                      ))}
                    </select>

                    {device.kind !== 'input' ? (
                      <button
                        type="button"
                        onClick={() => onUpdateSystem({ defaultOutputId: device.id })}
                        className={`h-7 px-2.5 rounded-md text-[11.5px] font-medium transition-colors whitespace-nowrap shrink-0 ${
                          isDefaultOut
                            ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF]'
                            : 'border border-black/[0.1] dark:border-white/[0.1] text-slate-600 dark:text-slate-300 hover:bg-black/[0.04] dark:hover:bg-white/[0.06]'
                        }`}
                      >
                        {isDefaultOut ? 'Default Out' : 'Set Default'}
                      </button>
                    ) : (
                      <button
                        type="button"
                        onClick={() => onUpdateSystem({ defaultInputId: device.id })}
                        className={`h-7 px-2.5 rounded-md text-[11.5px] font-medium transition-colors whitespace-nowrap shrink-0 ${
                          isDefaultIn
                            ? 'bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF]'
                            : 'border border-black/[0.1] dark:border-white/[0.1] text-slate-600 dark:text-slate-300 hover:bg-black/[0.04] dark:hover:bg-white/[0.06]'
                        }`}
                      >
                        {isDefaultIn ? 'Default In' : 'Set Default'}
                      </button>
                    )}

                    {device.isVirtual && device.id !== 'blackhole-2ch' && (
                      <button
                        type="button"
                        onClick={() => onRemoveDevice(device.id)}
                        aria-label={`Remove virtual device ${device.name}`}
                        className="h-7 w-7 inline-flex items-center justify-center rounded-md text-slate-400 hover:text-red-500 hover:bg-red-500/10 transition-colors"
                      >
                        <Trash2 className="h-3.5 w-3.5" />
                      </button>
                    )}
                  </div>
                </div>
              );
            })}
          </div>
        </section>

        {/* Create Virtual Output Device */}
        <aside className="rounded-xl border border-black/[0.08] dark:border-white/[0.08] bg-white/85 dark:bg-[#171A21]/88 p-5 space-y-4">
          <div>
            <h3 className="text-[15px] font-semibold">Add Virtual Output Bus</h3>
            <p className="text-[12px] text-slate-500 dark:text-slate-400 mt-0.5">
              Create loopback or aggregate buses for OBS, podcast mix-minus, or recording.
            </p>
          </div>

          <form onSubmit={handleCreateVirtual} className="space-y-3">
            <div>
              <label htmlFor="virtual-device-name" className="block text-[12px] font-medium mb-1">
                Bus name
              </label>
              <input
                id="virtual-device-name"
                type="text"
                value={virtualName}
                onChange={(e) => {
                  setVirtualName(e.target.value);
                  if (virtualError) setVirtualError(null);
                }}
                placeholder="e.g. Stream Mix 2ch"
                className="w-full h-9 px-3 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-transparent text-[13px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6] dark:focus:ring-[#3B8EFF]"
              />
              {virtualError && <p className="mt-1 text-[11.5px] text-red-500">{virtualError}</p>}
            </div>

            <div>
              <label htmlFor="virtual-device-channels" className="block text-[12px] font-medium mb-1">
                Channel count
              </label>
              <select
                id="virtual-device-channels"
                value={virtualChannels}
                onChange={(e) => setVirtualChannels(Number(e.target.value))}
                className="w-full h-9 px-2.5 rounded-lg border border-black/[0.12] dark:border-white/[0.14] bg-white dark:bg-[#171A21] text-[13px] focus:outline-none focus:ring-2 focus:ring-[#0A66E6]"
              >
                <option value={2}>2 channels (Stereo)</option>
                <option value={4}>4 channels (Quad)</option>
                <option value={8}>8 channels (Broadcast)</option>
              </select>
            </div>

            <button
              type="submit"
              className="w-full h-9 inline-flex items-center justify-center gap-1.5 rounded-lg bg-[#0A66E6] hover:bg-[#0855C2] dark:bg-[#3B8EFF] dark:hover:bg-[#5CA1FF] text-white text-[13px] font-medium transition-colors"
            >
              <Plus className="h-4 w-4" />
              <span>Create Virtual Bus</span>
            </button>
          </form>
        </aside>
      </div>
    </div>
  );
}

import { useEffect, useState } from 'react';
import { Moon, SlidersHorizontal, Sun, Volume2, VolumeX, Wifi } from 'lucide-react';

interface MenuBarProps {
  popoverOpen: boolean;
  onTogglePopover: () => void;
  systemMuted: boolean;
  systemVolume: number;
  theme: 'dark' | 'light';
  onToggleTheme: () => void;
  auditioningName: string | null;
  onStopAudition: () => void;
}

export function MenuBar({
  popoverOpen,
  onTogglePopover,
  systemMuted,
  systemVolume,
  theme,
  onToggleTheme,
  auditioningName,
  onStopAudition,
}: MenuBarProps) {
  const [clock, setClock] = useState<string>(() =>
    new Date().toLocaleTimeString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' }),
  );

  useEffect(() => {
    const id = window.setInterval(() => {
      setClock(
        new Date().toLocaleTimeString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' }),
      );
    }, 15000);
    return () => window.clearInterval(id);
  }, []);

  return (
    <header
      className="relative z-40 h-9 w-full flex items-center justify-between gap-4 px-4 sm:px-5 border-b border-black/[0.08] dark:border-white/[0.1] bg-white/70 dark:bg-[#0E1015]/75 backdrop-blur-2xl select-none shrink-0"
      aria-label="macOS menu bar"
    >
      {/* Left: Brand & macOS menu bar items */}
      <div className="flex items-center gap-5 min-w-0">
        <div className="flex items-center gap-2 shrink-0">
          <span
            className="h-3.5 w-3.5 rounded-[4px] bg-[#0A66E6] dark:bg-[#3B8EFF] flex items-center justify-center text-white"
            aria-hidden="true"
          >
            <SlidersHorizontal className="h-2.5 w-2.5" strokeWidth={2.5} />
          </span>
          <span className="font-display text-[13px] font-semibold tracking-tight text-slate-900 dark:text-slate-100 whitespace-nowrap shrink-0">
            ToneTap
          </span>
        </div>

        <nav className="hidden md:flex items-center gap-4 text-[12px] text-slate-600 dark:text-slate-300" aria-label="Application menu">
          <span className="font-medium text-slate-900 dark:text-white whitespace-nowrap shrink-0">
            macOS 26+
          </span>
          <span className="text-slate-400 dark:text-slate-600" aria-hidden="true">·</span>
          <span className="whitespace-nowrap shrink-0 tabular-nums">
            Output {systemMuted ? 'Muted' : `${systemVolume}%`}
          </span>
        </nav>
      </div>

      {/* Right: System icons & interactive ToneTap menu bar trigger */}
      <div className="flex items-center gap-1.5 sm:gap-2 shrink-0">
        {auditioningName && (
          <button
            type="button"
            onClick={onStopAudition}
            className="hidden sm:inline-flex items-center gap-1.5 px-2 py-0.5 rounded text-[11.5px] font-medium bg-[#0A66E6]/12 text-[#0A66E6] dark:bg-[#3B8EFF]/20 dark:text-[#7BB4FF] hover:bg-[#0A66E6]/20 transition-colors whitespace-nowrap shrink-0"
            aria-label={`Stop auditioning ${auditioningName}`}
          >
            <span>Stop {auditioningName}</span>
          </button>
        )}

        <button
          type="button"
          onClick={onToggleTheme}
          className="h-6 w-7 inline-flex items-center justify-center rounded-md text-slate-600 dark:text-slate-300 hover:bg-black/[0.06] dark:hover:bg-white/[0.1] transition-colors shrink-0"
          aria-label={theme === 'dark' ? 'Switch to light mode' : 'Switch to dark mode'}
          title={theme === 'dark' ? 'Switch to light mode' : 'Switch to dark mode'}
        >
          {theme === 'dark' ? <Sun className="h-3.5 w-3.5" /> : <Moon className="h-3.5 w-3.5" />}
        </button>

        <span
          className="hidden sm:inline-flex h-6 w-6 items-center justify-center text-slate-500 dark:text-slate-400"
          aria-hidden="true"
        >
          <Wifi className="h-3.5 w-3.5" />
        </span>

        {/* Primary interactive ToneTap menu bar icon */}
        <button
          type="button"
          onClick={onTogglePopover}
          aria-expanded={popoverOpen}
          aria-controls="tonetap-menubar-popover"
          aria-label="Toggle ToneTap menu bar controls"
          className={`h-6 px-2 inline-flex items-center gap-1.5 rounded-md text-[12px] font-medium transition-colors whitespace-nowrap shrink-0 ${
            popoverOpen
              ? 'bg-black/[0.12] text-slate-900 dark:bg-white/[0.18] dark:text-white'
              : 'text-slate-800 dark:text-slate-100 hover:bg-black/[0.07] dark:hover:bg-white/[0.12]'
          }`}
        >
          {systemMuted ? (
            <VolumeX className="h-3.5 w-3.5" />
          ) : (
            <Volume2 className="h-3.5 w-3.5" />
          )}
          <span className="hidden sm:inline tabular-nums text-[11.5px]">
            {systemMuted ? 'Mute' : `${systemVolume}%`}
          </span>
        </button>

        <span className="hidden sm:inline pl-1 text-[12px] font-medium text-slate-700 dark:text-slate-200 tabular-nums whitespace-nowrap shrink-0">
          {clock}
        </span>
      </div>
    </header>
  );
}

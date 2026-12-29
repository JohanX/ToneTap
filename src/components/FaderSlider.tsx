interface FaderSliderProps {
  value: number;
  min?: number;
  max: number;
  step?: number;
  muted?: boolean;
  label: string;
  onChange: (value: number) => void;
  showUnityMark?: boolean;
  compact?: boolean;
}

export function FaderSlider({
  value,
  min = 0,
  max,
  step = 1,
  muted = false,
  label,
  onChange,
  showUnityMark = false,
  compact = false,
}: FaderSliderProps) {
  const safeMax = Math.max(min + 1, max);
  const clamped = Math.max(min, Math.min(safeMax, value));
  const fillPct = ((clamped - min) / (safeMax - min)) * 100;
  const unityPct = showUnityMark && safeMax > 100 ? ((100 - min) / (safeMax - min)) * 100 : null;
  const isOverdrive = showUnityMark && clamped > 100 && !muted;

  const fillColor = muted
    ? 'rgba(148, 163, 184, 0.45)'
    : isOverdrive
      ? '#F59E0B'
      : 'var(--accent)';

  return (
    <div className={`relative flex items-center w-full ${compact ? 'h-5' : 'h-6'}`}>
      {/* Track background */}
      <div className="absolute inset-x-0 h-[5px] rounded-full bg-black/[0.11] dark:bg-white/[0.13] pointer-events-none overflow-hidden">
        <div
          className="h-full rounded-full transition-[background-color] duration-150"
          style={{ width: `${fillPct}%`, backgroundColor: fillColor }}
        />
      </div>

      {/* 100% unity detent tick when overdrive is enabled */}
      {unityPct !== null && (
        <span
          className="absolute h-2.5 w-[1.5px] rounded-full bg-slate-500/70 dark:bg-white/45 pointer-events-none"
          style={{ left: `calc(${unityPct}% - 0.75px)` }}
          aria-hidden="true"
        />
      )}

      <input
        type="range"
        className="audio-fader relative z-10 w-full m-0"
        min={min}
        max={safeMax}
        step={step}
        value={clamped}
        aria-label={label}
        onChange={(e) => onChange(Number(e.target.value))}
      />
    </div>
  );
}

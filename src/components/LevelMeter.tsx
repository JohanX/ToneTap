interface LevelMeterProps {
  level: number; // 0 to 1.25 (>1 indicates overdrive clipping zone)
  muted?: boolean;
  segments?: number;
  orientation?: 'horizontal' | 'vertical';
  label?: string;
}

export function LevelMeter({
  level,
  muted = false,
  segments = 16,
  orientation = 'horizontal',
  label,
}: LevelMeterProps) {
  const effective = muted ? 0 : Math.max(0, Math.min(1.25, level));
  const litCount = Math.round((effective / 1.15) * segments);

  if (orientation === 'vertical') {
    return (
      <div
        className="flex flex-col-reverse gap-[2px] h-14 w-2"
        role="meter"
        aria-label={label ?? 'Audio level'}
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={Math.round(Math.min(100, effective * 100))}
      >
        {Array.from({ length: segments }).map((_, idx) => {
          const isLit = idx < litCount;
          const ratio = idx / segments;
          let activeColor = 'bg-[#3B8EFF] dark:bg-[#3B8EFF]';
          if (ratio > 0.86) activeColor = 'bg-red-500';
          else if (ratio > 0.68) activeColor = 'bg-amber-400';

          return (
            <span
              key={idx}
              className={`block w-full flex-1 rounded-[1px] transition-colors duration-75 ${
                isLit ? activeColor : 'bg-black/[0.08] dark:bg-white/[0.08]'
              }`}
            />
          );
        })}
      </div>
    );
  }

  return (
    <div
      className="flex items-center gap-[2px] h-2 w-full"
      role="meter"
      aria-label={label ?? 'Audio level'}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(Math.min(100, effective * 100))}
    >
      {Array.from({ length: segments }).map((_, idx) => {
        const isLit = idx < litCount;
        const ratio = idx / segments;
        let activeColor = 'bg-[#0A66E6] dark:bg-[#3B8EFF]';
        if (ratio > 0.86) activeColor = 'bg-red-500';
        else if (ratio > 0.68) activeColor = 'bg-amber-500 dark:bg-amber-400';

        return (
          <span
            key={idx}
            className={`block h-full flex-1 rounded-[1.5px] transition-colors duration-75 ${
              isLit ? activeColor : 'bg-black/[0.08] dark:bg-white/[0.08]'
            }`}
          />
        );
      })}
    </div>
  );
}

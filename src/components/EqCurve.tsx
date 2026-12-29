import React, { useMemo, useRef, useState } from 'react';
import { EQ_BAND_FREQUENCIES, type EqBandIndex, type EqBands } from '../types/audio';
import {
  clampBandGain,
  computeEqCurvePoints,
  dbToNormalizedY,
  formatDb,
  formatFrequencyShort,
  freqToNormalizedX,
} from '../utils/audioMath';

interface EqCurveProps {
  bands: EqBands;
  preampDb: number;
  enabled: boolean;
  highPassHz: number;
  spectrumBars?: number[];
  interactive?: boolean;
  compact?: boolean;
  slim?: boolean;
  onBandChange?: (index: EqBandIndex, value: number) => void;
}

const DB_GRID_LINES = [12, 6, 0, -6, -12];

export function EqCurve({
  bands,
  preampDb,
  enabled,
  highPassHz,
  spectrumBars,
  interactive = true,
  compact = false,
  slim = false,
  onBandChange,
}: EqCurveProps) {
  const svgRef = useRef<SVGSVGElement | null>(null);
  const [draggingIndex, setDraggingIndex] = useState<number | null>(null);

  const width = compact ? 330 : 760;
  const height = compact ? 152 : slim ? 184 : 248;
  const padLeft = compact ? 28 : 42;
  const padRight = compact ? 10 : 20;
  const padTop = compact ? 14 : slim ? 16 : 22;
  const padBottom = compact ? 22 : 30;
  const plotW = width - padLeft - padRight;
  const plotH = height - padTop - padBottom;

  const points = useMemo(
    () => computeEqCurvePoints(bands, preampDb, enabled, highPassHz, compact ? 64 : 96),
    [bands, preampDb, enabled, highPassHz, compact],
  );

  const linePath = useMemo(() => {
    return points
      .map((pt, i) => {
        const px = padLeft + pt.x * plotW;
        const py = padTop + pt.y * plotH;
        return `${i === 0 ? 'M' : 'L'} ${px.toFixed(2)} ${py.toFixed(2)}`;
      })
      .join(' ');
  }, [points, padLeft, padTop, plotW, plotH]);

  const zeroY = padTop + dbToNormalizedY(0, 15) * plotH;

  const fillPath = useMemo(() => {
    if (!points.length) return '';
    const last = points[points.length - 1];
    const first = points[0];
    return `${linePath} L ${(padLeft + last.x * plotW).toFixed(2)} ${zeroY.toFixed(2)} L ${(padLeft + first.x * plotW).toFixed(2)} ${zeroY.toFixed(2)} Z`;
  }, [linePath, points, padLeft, plotW, zeroY]);

  const updateBandFromPointer = (clientY: number, index: number) => {
    if (!svgRef.current || !onBandChange) return;
    const rect = svgRef.current.getBoundingClientRect();
    const relY = ((clientY - rect.top) / rect.height) * height;
    const norm = (relY - padTop) / plotH;
    const rawDb = 15 - norm * 30;
    onBandChange(index as EqBandIndex, clampBandGain(rawDb));
  };

  const handlePointerMove = (e: React.PointerEvent<SVGSVGElement>) => {
    if (draggingIndex === null || !interactive) return;
    updateBandFromPointer(e.clientY, draggingIndex);
  };

  const handlePointerUp = () => {
    setDraggingIndex(null);
  };

  return (
    <div className="relative w-full select-none">
      <svg
        ref={svgRef}
        viewBox={`0 0 ${width} ${height}`}
        className="w-full h-auto block touch-none"
        role="img"
        aria-label="10-band equalizer frequency response curve"
        onPointerMove={handlePointerMove}
        onPointerUp={handlePointerUp}
        onPointerLeave={handlePointerUp}
      >
        <defs>
          <linearGradient id="eqFillGradient" x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stopColor={enabled ? '#3B8EFF' : '#94A3B8'} stopOpacity={enabled ? 0.28 : 0.08} />
            <stop offset="100%" stopColor={enabled ? '#3B8EFF' : '#94A3B8'} stopOpacity="0.02" />
          </linearGradient>
        </defs>

        {/* Horizontal dB grid lines */}
        {DB_GRID_LINES.map((db) => {
          const y = padTop + dbToNormalizedY(db, 15) * plotH;
          const isZero = db === 0;
          return (
            <g key={db}>
              <line
                x1={padLeft}
                x2={width - padRight}
                y1={y}
                y2={y}
                className={
                  isZero
                    ? 'stroke-slate-400/50 dark:stroke-white/20'
                    : 'stroke-slate-300/60 dark:stroke-white/[0.07]'
                }
                strokeWidth={isZero ? 1.1 : 1}
                strokeDasharray={isZero ? undefined : '3 4'}
              />
              {(!compact || db === 12 || db === 0 || db === -12) && (
                <text
                  x={padLeft - 6}
                  y={y + 3.5}
                  textAnchor="end"
                  className="fill-slate-500 dark:fill-slate-400 font-mono text-[9.5px]"
                >
                  {db > 0 ? `+${db}` : db}
                </text>
              )}
            </g>
          );
        })}

        {/* Vertical frequency grid lines */}
        {EQ_BAND_FREQUENCIES.map((freq, idx) => {
          const x = padLeft + freqToNormalizedX(freq) * plotW;
          const showLabel = !compact || idx % 2 === 0 || idx === EQ_BAND_FREQUENCIES.length - 1;
          return (
            <g key={freq}>
              <line
                x1={x}
                x2={x}
                y1={padTop}
                y2={height - padBottom}
                className="stroke-slate-300/45 dark:stroke-white/[0.05]"
                strokeWidth={1}
              />
              {showLabel && (
                <text
                  x={x}
                  y={height - 6}
                  textAnchor="middle"
                  className="fill-slate-500 dark:fill-slate-400 font-mono text-[9.5px]"
                >
                  {formatFrequencyShort(freq)}
                </text>
              )}
            </g>
          );
        })}

        {/* Live Web Audio FFT spectrum bars when auditioning */}
        {spectrumBars && spectrumBars.some((v) => v > 0.01) && (
          <g opacity={0.35}>
            {spectrumBars.map((val, i) => {
              const barW = plotW / spectrumBars.length;
              const bx = padLeft + i * barW + 2;
              const bh = Math.max(2, val * plotH * 0.92);
              const by = height - padBottom - bh;
              return (
                <rect
                  key={i}
                  x={bx}
                  y={by}
                  width={Math.max(2, barW - 4)}
                  height={bh}
                  rx={2}
                  className="fill-[#0A66E6]/45 dark:fill-[#3B8EFF]/55"
                />
              );
            })}
          </g>
        )}

        {/* Response fill & stroke */}
        <path d={fillPath} fill="url(#eqFillGradient)" />
        <path
          d={linePath}
          fill="none"
          className={
            enabled
              ? 'stroke-[#0A66E6] dark:stroke-[#4C9AFF]'
              : 'stroke-slate-400 dark:stroke-slate-500'
          }
          strokeWidth={compact ? 2 : 2.5}
          strokeLinecap="round"
          strokeLinejoin="round"
        />

        {/* High-pass cutoff indicator */}
        {enabled && highPassHz > 24 && (
          <line
            x1={padLeft + freqToNormalizedX(highPassHz) * plotW}
            x2={padLeft + freqToNormalizedX(highPassHz) * plotW}
            y1={padTop}
            y2={height - padBottom}
            className="stroke-amber-500/70"
            strokeWidth={1.25}
            strokeDasharray="4 3"
          />
        )}

        {/* Draggable control handles */}
        {interactive &&
          EQ_BAND_FREQUENCIES.map((freq, idx) => {
            const x = padLeft + freqToNormalizedX(freq) * plotW;
            const y = padTop + dbToNormalizedY(enabled ? bands[idx] : 0, 15) * plotH;
            const isDragging = draggingIndex === idx;
            return (
              <g key={freq}>
                <circle
                  cx={x}
                  cy={y}
                  r={isDragging ? 14 : 11}
                  fill="transparent"
                  className="cursor-ns-resize"
                  onPointerDown={(e) => {
                    e.currentTarget.setPointerCapture(e.pointerId);
                    setDraggingIndex(idx);
                    updateBandFromPointer(e.clientY, idx);
                  }}
                  onDoubleClick={() => onBandChange?.(idx as EqBandIndex, 0)}
                >
                  <title>{`${formatFrequencyShort(freq)} Hz: ${formatDb(bands[idx])} (drag to adjust, double-click to reset)`}</title>
                </circle>
                <circle
                  cx={x}
                  cy={y}
                  r={compact ? 3.5 : isDragging ? 6 : 4.5}
                  className={
                    enabled
                      ? 'fill-white stroke-[#0A66E6] dark:fill-[#0E1117] dark:stroke-[#4C9AFF] pointer-events-none'
                      : 'fill-slate-200 stroke-slate-400 dark:fill-slate-800 dark:stroke-slate-500 pointer-events-none'
                  }
                  strokeWidth={2}
                />
              </g>
            );
          })}
      </svg>
    </div>
  );
}

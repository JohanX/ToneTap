import {
  AudioLines,
  Compass,
  Disc3,
  Film,
  Globe,
  Hash,
  Headphones,
  MessageSquare,
  Music2,
  Play,
  SlidersHorizontal,
  Video,
} from 'lucide-react';
import type { AppGlyphKey } from '../types/audio';

interface AppGlyphProps {
  glyph: AppGlyphKey;
  accentHex: string;
  name: string;
  size?: 'sm' | 'md' | 'lg';
}

const SIZE_CLASSES: Record<NonNullable<AppGlyphProps['size']>, { box: string; icon: string }> = {
  sm: { box: 'h-7 w-7 rounded-[8px]', icon: 'h-3.5 w-3.5' },
  md: { box: 'h-9 w-9 rounded-[10px]', icon: 'h-4.5 w-4.5' },
  lg: { box: 'h-11 w-11 rounded-[12px]', icon: 'h-5 w-5' },
};

export function AppGlyph({ glyph, accentHex, name, size = 'md' }: AppGlyphProps) {
  const { box, icon } = SIZE_CLASSES[size];

  const renderIcon = () => {
    switch (glyph) {
      case 'spotify':
        return <AudioLines className={icon} strokeWidth={2.2} />;
      case 'logic':
        return <SlidersHorizontal className={icon} strokeWidth={2.1} />;
      case 'safari':
        return <Compass className={icon} strokeWidth={2.1} />;
      case 'zoom':
        return <Video className={icon} strokeWidth={2.1} />;
      case 'discord':
        return <Headphones className={icon} strokeWidth={2.1} />;
      case 'music':
        return <Music2 className={icon} strokeWidth={2.2} />;
      case 'finalcut':
        return <Film className={icon} strokeWidth={2.1} />;
      case 'slack':
        return <Hash className={icon} strokeWidth={2.2} />;
      case 'chrome':
        return <Globe className={icon} strokeWidth={2.1} />;
      case 'meet':
        return <MessageSquare className={icon} strokeWidth={2.1} />;
      case 'facetime':
        return <Video className={icon} strokeWidth={2.1} />;
      case 'vlc':
        return <Play className={icon} strokeWidth={2.2} />;
      default:
        return <Disc3 className={icon} strokeWidth={2.1} />;
    }
  };

  return (
    <div
      className={`${box} shrink-0 flex items-center justify-center text-white shadow-sm select-none`}
      style={{
        background: `linear-gradient(155deg, ${accentHex} 0%, color-mix(in srgb, ${accentHex} 72%, #090B10) 100%)`,
        boxShadow: 'inset 0 1px 0 rgba(255,255,255,0.22), 0 1px 2px rgba(0,0,0,0.24)',
      }}
      aria-hidden="true"
      title={name}
    >
      {renderIcon()}
    </div>
  );
}

import { BrowserResolvedThemeMode, BrowserToolbarChromeStyle } from '../../common/models/BrowserModels';

export interface BrowserWebToolbarPalette {
  background: string;
  foreground: string;
  secondary: string;
  field: string;
  lightContent: boolean;
}

function linear(channel: number): number {
  const value = channel / 255;
  return value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4);
}

function luminance(rgb: number): number {
  return 0.2126 * linear(rgb >> 16) + 0.7152 * linear((rgb >> 8) & 255) + 0.0722 * linear(rgb & 255);
}

function contrast(a: number, b: number): number {
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
}

function mixChannel(channel: number, target: number, amount: number): number {
  return Math.round(channel + (target - channel) * amount);
}

function mix(rgb: number, target: number, amount: number): number {
  return (mixChannel(rgb >> 16, target, amount) << 16) |
    (mixChannel((rgb >> 8) & 255, target, amount) << 8) |
    mixChannel(rgb & 255, target, amount);
}

function hex(rgb: number): string {
  return '#' + rgb.toString(16).padStart(6, '0').toUpperCase();
}

/**
 * Consume the active tab's resolved status strip. No Web calls or per-scroll work.
 * Reuse the previous palette on repeated status-bar syncs, including during immersion.
 */
export function resolveWebToolbarPalette(
  background: string,
  mode: BrowserResolvedThemeMode,
  style: BrowserToolbarChromeStyle,
  enabled: boolean,
  previous?: BrowserWebToolbarPalette
): BrowserWebToolbarPalette | undefined {
  if (!enabled || mode !== 'light' || (style !== 'split' && style !== 'dock') || !background) {
    return undefined;
  }
  if (previous?.background === background) {
    return previous;
  }
  if (!/^#[0-9a-fA-F]{6}$/.test(background)) {
    return undefined;
  }

  const base = parseInt(background.slice(1), 16);
  const level = luminance(base);
  const lightContent = contrast(level, 1) > contrast(level, 0);
  const ink = lightContent ? 255 : 0;
  const foreground = lightContent ? '#FFFFFF' : '#000000';
  // The dock field and pressed buttons share a subtle fill. For midtones, tint
  // away from the foreground if tinting towards it would make the text hard to read.
  let field = mix(base, ink, 0.10);
  if (contrast(luminance(field), lightContent ? 1 : 0) < 4.5) {
    field = mix(base, 255 - ink, 0.10);
  }
  // Keep secondary symbols distinguishable on both the page and the dock field.
  const fieldLevel = luminance(field);
  let secondary = foreground;
  for (const amount of [0.62, 0.76, 0.88]) {
    const candidate = mix(base, ink, amount);
    const candidateLevel = luminance(candidate);
    if (contrast(level, candidateLevel) >= 3 && contrast(fieldLevel, candidateLevel) >= 3) {
      secondary = hex(candidate);
      break;
    }
  }
  return {
    background: background,
    foreground: foreground,
    secondary: secondary,
    field: hex(field),
    lightContent: lightContent
  };
}

// 第十六轮：深浅色两套配色（跟随系统）。纯逻辑，Node 单测可跑。
// 系统色 token (sys.color.*) 会自动跟随深浅色；这里给 Canvas / 渐变 / 状态栏等无法用 token 的地方
// 提供与两套主题一致的颜色，并做对比度校验（文字对比度 >= 4.5:1）。
export interface ThemePalette {
  pageBg: string;
  cardBg: string;
  textPrimary: string;
  textSecondary: string;
  brand: string;
  ringTrack: string;
  ringColor: string;
  speedAvg: string;
  speedNow: string;
  chart: string[];
  highlight: string;
  dockGlow: string;
}

export const LIGHT_PALETTE: ThemePalette = {
  pageBg: '#F4F9F6',
  cardBg: '#FFFFFF',
  textPrimary: '#1A1C1E',
  textSecondary: '#46505C',
  brand: '#2A62E8',
  ringTrack: '#DCE3EA',
  ringColor: '#2A62E8',
  speedAvg: '#2A62E8',
  speedNow: '#1E8E4F',
  chart: ['#8A8F98', '#3E7BFA', '#2EA44F', '#E5484D', '#D98A2B'],
  highlight: '#335E8BFF',
  dockGlow: '#66FFFFFF'
};

export const DARK_PALETTE: ThemePalette = {
  pageBg: '#0E1116',
  cardBg: '#1A1E25',
  textPrimary: '#EEF1F5',
  textSecondary: '#A7B0BC',
  brand: '#7FA6FF',
  ringTrack: '#2A303A',
  ringColor: '#7FA6FF',
  speedAvg: '#7FA6FF',
  speedNow: '#5ED18D',
  chart: ['#9AA1AB', '#6E9CFF', '#5ED18D', '#FF7A7F', '#F0B45A'],
  highlight: '#6693B4FF',
  dockGlow: '#55A8C0FF'
};

export function paletteFor(dark: boolean): ThemePalette {
  return dark ? DARK_PALETTE : LIGHT_PALETTE;
}

// ConfigurationConstant.ColorMode: COLOR_MODE_DARK = 0, COLOR_MODE_LIGHT = 1, NOT_SET = -1。
export function isDarkColorMode(colorMode: number | undefined): boolean {
  return colorMode === 0;
}

export function systemBarContentColor(dark: boolean): string {
  return dark ? '#FFFFFFFF' : '#FF000000';
}

export function hexToRgb(hex: string): number[] {
  let s = hex;
  if (s.length > 0 && s[0] === '#') s = s.slice(1);
  if (s.length === 8) s = s.slice(2); // #AARRGGBB → 忽略 alpha
  if (s.length !== 6) return [0, 0, 0];
  const r = parseInt(s.slice(0, 2), 16);
  const g = parseInt(s.slice(2, 4), 16);
  const b = parseInt(s.slice(4, 6), 16);
  return [r, g, b];
}

export function relativeLuminance(hex: string): number {
  const rgb = hexToRgb(hex);
  const out: number[] = [];
  for (let i = 0; i < 3; i++) {
    const c = rgb[i] / 255;
    out.push(c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4));
  }
  return 0.2126 * out[0] + 0.7152 * out[1] + 0.0722 * out[2];
}

export function contrastRatio(a: string, b: string): number {
  const la = relativeLuminance(a);
  const lb = relativeLuminance(b);
  const hi = Math.max(la, lb);
  const lo = Math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

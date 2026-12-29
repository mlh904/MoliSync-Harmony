// 第十六轮：详情页顶部「进度环」+「速度曲线」的纯数据模型（Node 单测可跑）。
// 关键约束：没有足够的速度采样时，绝不给假数据（speedChartPoints 返回空数组，页面不画线）。
import { RunSnapshot } from './Models';

export const SPEED_WINDOW_MS: number = 180000; // 近 3 分钟
export const MAX_SPEED_SAMPLES: number = 120;

export interface ProgressRingData {
  percent: number;      // 0..100 整数
  processed: number;
  total: number;
  synced: number;
  skipped: number;
  failed: number;
  sweepRadians: number; // 0..2π（页面画弧用）
  empty: boolean;       // total <= 0（空数据）
}

export interface SpeedSample {
  at: number;      // 采样时间（单调时钟毫秒）
  avg: number;     // 近 3 分钟滚动平均 bytes/s（蓝线）
  now: number;     // 平滑瞬时速度 bytes/s（绿线）
  gap?: boolean;   // true = 与上一个点之间断线（重置基线后的第一个点）
}

export interface SpeedPoint {
  x: number;
  y: number;
  gap?: boolean;   // true = 这个点与上一个点之间断线（不连线，直接 moveTo）
}

export function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 0;
  if (value < 0) return 0;
  if (value > 100) return 100;
  return Math.round(value);
}

export function ringSweepRadians(percent: number): number {
  return (clampPercent(percent) / 100) * Math.PI * 2;
}

export function progressRingData(snap: RunSnapshot): ProgressRingData {
  const percent = clampPercent(snap.percent);
  return {
    percent: percent,
    processed: snap.processed,
    total: snap.total,
    synced: snap.synced,
    skipped: snap.skipped,
    failed: snap.failed,
    sweepRadians: ringSweepRadians(percent),
    empty: snap.total <= 0
  };
}

// 只有真的有速度数据才采一个点（speedAvg / speedNow 都 <= 0 → null，不编造 0 速度点）。
export function validSpeedSample(snap: RunSnapshot, at: number): SpeedSample | null {
  const avg = Number.isFinite(snap.speedAvg) && snap.speedAvg > 0 ? snap.speedAvg : 0;
  const now = Number.isFinite(snap.speedNow) && snap.speedNow > 0 ? snap.speedNow : 0;
  if (avg <= 0 && now <= 0) return null;
  return { at: at, avg: avg, now: now };
}

// 追加并裁掉窗口外 / 超上限的旧点（保持时间升序）。
export function appendSpeedSample(samples: SpeedSample[], sample: SpeedSample | null,
  max: number = MAX_SPEED_SAMPLES, windowMs: number = SPEED_WINDOW_MS): SpeedSample[] {
  const out: SpeedSample[] = [];
  for (const s of samples) out.push({ at: s.at, avg: s.avg, now: s.now });
  if (sample !== null) out.push({ at: sample.at, avg: sample.avg, now: sample.now });
  if (out.length === 0) return out;
  const lastAt = out[out.length - 1].at;
  const kept: SpeedSample[] = [];
  for (const s of out) {
    if (lastAt - s.at <= windowMs) kept.push(s);
  }
  while (kept.length > max) kept.shift();
  return kept;
}

export function hasEnoughSpeedData(samples: SpeedSample[]): boolean {
  return samples.length >= 2;
}

export function speedChartMax(samples: SpeedSample[]): number {
  let max = 0;
  for (const s of samples) {
    if (s.avg > max) max = s.avg;
    if (s.now > max) max = s.now;
  }
  return max;
}

// 把采样点映射到 [0,width] × [0,height] 的画布坐标；数据不足 / 最大速度为 0 → 返回 []（不画假线）。
// windowMs > 0（页面用 SPEED_WINDOW_MS）→ 横轴固定为「最近 3 分钟」，x 按真实时间戳映射（越界裁到边缘）；
// windowMs = 0（旧测试用）→ 按首尾跨度映射。
export function speedChartPoints(samples: SpeedSample[], width: number, height: number,
  which: string, maxValue: number, windowMs: number = 0): SpeedPoint[] {
  if (samples.length < 2 || maxValue <= 0 || width <= 0 || height <= 0) return [];
  const lastAt = samples[samples.length - 1].at;
  const firstAt = samples[0].at;
  const win: number = windowMs > 0 ? windowMs : (lastAt - firstAt);
  const origin: number = lastAt - win;
  const points: SpeedPoint[] = [];
  for (let i = 0; i < samples.length; i++) {
    const s = samples[i];
    const value = which === 'now' ? s.now : s.avg;
    let x: number;
    if (win > 0) {
      x = ((s.at - origin) / win) * width;
      if (x < 0) x = 0;
      if (x > width) x = width;
    } else {
      x = (i / (samples.length - 1)) * width;
    }
    let y = height - (value / maxValue) * height;
    if (y < 0) y = 0;
    if (y > height) y = height;
    points.push({ x: x, y: y, gap: s.gap === true });
  }
  return points;
}

// 折线转成 path 字符串（Canvas 的 moveTo/lineTo 用）；点数不足 → 空串。
export function speedChartPath(points: SpeedPoint[]): string {
  if (points.length < 2) return '';
  let path = '';
  for (let i = 0; i < points.length; i++) {
    const p = points[i];
    path += (i === 0 ? 'M' : 'L') + p.x.toFixed(1) + ' ' + p.y.toFixed(1);
    if (i < points.length - 1) path += ' ';
  }
  return path;
}

// ---------------------------------------------------------------------------
// 第十八轮：速度曲线纵轴刻度 / 峰值标注 / 单位 MB/s
// ---------------------------------------------------------------------------

// 统一以 MB/s 显示（纵轴刻度 / 峰值标注）。0 → '0 MB/s'。
export function formatSpeedMBps(bytesPerSec: number): string {
  if (!Number.isFinite(bytesPerSec) || bytesPerSec <= 0) return '0 MB/s';
  const mb: number = bytesPerSec / (1024 * 1024);
  if (mb >= 100) return `${Math.round(mb)} MB/s`;
  if (mb >= 10) return `${mb.toFixed(1)} MB/s`;
  if (mb >= 0.01) return `${mb.toFixed(2)} MB/s`;
  return `${mb.toFixed(4)} MB/s`;
}

// 把峰值向上取整到「好读」的刻度上界（1/2/5 × 10^n），作为纵轴最大值。
export function niceSpeedAxisMax(peak: number): number {
  if (!Number.isFinite(peak) || peak <= 0) return 0;
  const exp: number = Math.floor(Math.log10(peak));
  const base: number = Math.pow(10, exp);
  const n: number = peak / base;
  let top: number = 10;
  if (n <= 1) top = 1;
  else if (n <= 2) top = 2;
  else if (n <= 5) top = 5;
  return top * base;
}

// 纵轴刻度：0 / 一半 / 上界（3 个刻度）。
export function speedAxisTicks(maxValue: number): number[] {
  if (!Number.isFinite(maxValue) || maxValue <= 0) return [];
  return [0, maxValue / 2, maxValue];
}

// 峰值 = 平滑瞬时（绿线 now）的最大值 —— 与绿色曲线逐点一致。
// （第二十二轮：不再拿「平均」线当峰值：旧的全程累计平均被首点污染后会给出 186 MB/s 假峰值。）
export function speedCurvePeak(samples: SpeedSample[]): number {
  let max = 0;
  for (const s of samples) if (s.now > max) max = s.now;
  return max;
}

// 纵轴基准 = 平滑瞬时与近 3 分钟滚动平均里较大的那个（两者都要画进图里）。
export function speedAxisPeak(samples: SpeedSample[]): number {
  let max = 0;
  for (const s of samples) {
    if (s.now > max) max = s.now;
    if (s.avg > max) max = s.avg;
  }
  return max;
}

// 纵轴上限：最大值 × 1.2 留边距后取「整齐刻度」上界（1/2/5 × 10^n）。异常尖峰不会撑爆纵轴。
export const SPEED_AXIS_HEADROOM: number = 1.2;
export function speedAxisMax(samples: SpeedSample[]): number {
  const base = speedAxisPeak(samples);
  if (base <= 0) return 0;
  return niceSpeedAxisMax(base * SPEED_AXIS_HEADROOM);
}

// 采样间隔文案用：按真实时间戳算相邻采样间隔的中位数（毫秒）；不足 2 个 → 0。
export function speedSampleIntervalMs(samples: SpeedSample[]): number {
  const dts: number[] = [];
  for (let i = 1; i < samples.length; i++) {
    const dt = samples[i].at - samples[i - 1].at;
    if (dt > 0 && samples[i].gap !== true) dts.push(dt);
  }
  if (dts.length === 0) return 0;
  dts.sort((a: number, b: number): number => a - b);
  return dts[Math.floor(dts.length / 2)];
}

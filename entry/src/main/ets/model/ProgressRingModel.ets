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
  at: number;   // 采样时间（毫秒）
  avg: number;  // 平均（有效）速度 bytes/s
  now: number;  // 瞬时速度 bytes/s
}

export interface SpeedPoint {
  x: number;
  y: number;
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
export function speedChartPoints(samples: SpeedSample[], width: number, height: number,
  which: string, maxValue: number): SpeedPoint[] {
  if (samples.length < 2 || maxValue <= 0 || width <= 0 || height <= 0) return [];
  const firstAt = samples[0].at;
  const lastAt = samples[samples.length - 1].at;
  const span = lastAt - firstAt;
  const points: SpeedPoint[] = [];
  for (let i = 0; i < samples.length; i++) {
    const s = samples[i];
    const value = which === 'now' ? s.now : s.avg;
    const x = span > 0 ? ((s.at - firstAt) / span) * width : (i / (samples.length - 1)) * width;
    let y = height - (value / maxValue) * height;
    if (y < 0) y = 0;
    if (y > height) y = height;
    points.push({ x: x, y: y });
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

// 峰值：取 avg / now 两段折线里的最大值（与速度曲线画的是同一组点）。
export function speedCurvePeak(samples: SpeedSample[]): number {
  return speedChartMax(samples);
}

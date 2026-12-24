// Pure speed / ETA estimation. No ArkUI, no network: unit-testable in isolation.
//
// 第八轮口径（同时写在进度页的「?」说明里）：
//  - 平均（有效）速度 = 已传字节 / 有效传输时长
//      · 有效传输时长只累计「真正处于 copying / retrying 且未暂停、未请求停止」的时段，
//        扫描（refreshing / scanning）、比对（comparing）、暂停等待、网络等待都不算。
//      · 显示的「平均」是这份有效平均速度再做指数平滑后的值（speedAvg）。
//  - 瞬时速度 = 最近 10 秒滑动窗口内 字节增量 / 时间增量（再经指数平滑）
//      · 只用于展示，不参与预计时间。
//  - 本次预计还需 = 本次总剩余字节 / 平均（有效）速度
//      · 剩余字节 = 所有「等待」文件大小之和 + 「进行中」文件的未传部分 大小 × (1 - 进度)
//  - 本次预计完成 = 现在 + 本次预计还需
//  - 有效样本不足（有效传输不足 2 秒 / 少于 2 次有效观测）或速度低于 1 KB/s 或估算超过 24 小时 → 估算中

export interface SpeedSample {
  time: number;
  bytes: number;
}

export const ETA_UNKNOWN: number = -1;
const WINDOW_MS: number = 10000;
const MIN_SPEED_BYTES: number = 1024;
const MAX_ETA_SECONDS: number = 24 * 3600;
const MAX_SAMPLES: number = 120;

// 第八轮：ETA 口径常量。
export const ETA_MIN_ACTIVE_MS: number = 2000;
export const ETA_MIN_SAMPLES: number = 2;
const SPEED_EMA: number = 0.4; // 新「有效平均速度」对平滑值的权重
const ETA_EMA: number = 0.3;   // 新「预计还需」对平滑值的权重（避免每秒大跳）

export class SpeedEstimator {
  private samples: SpeedSample[] = [];
  private smoothed: number = 0;

  reset(): void {
    this.samples = [];
    this.smoothed = 0;
  }

  // Feeds the cumulative number of transferred bytes at time nowMs.
  add(bytesDone: number, nowMs: number): void {
    this.samples.push({ time: nowMs, bytes: bytesDone });
    // Drop samples that fell out of the sliding window (keep at least two).
    while (this.samples.length > 2 && nowMs - this.samples[0].time > WINDOW_MS) {
      this.samples.shift();
    }
    if (this.samples.length > MAX_SAMPLES) this.samples.shift();
    const raw = this.rawSpeed();
    if (raw > 0) {
      // Exponential smoothing: new samples move the estimate gently.
      this.smoothed = this.smoothed <= 0 ? raw : this.smoothed * 0.65 + raw * 0.35;
    } else if (nowMs - this.samples[this.samples.length - 1].time > WINDOW_MS) {
      this.smoothed = 0;
    }
  }

  private rawSpeed(): number {
    const n = this.samples.length;
    if (n < 2) return 0;
    const first = this.samples[0];
    const last = this.samples[n - 1];
    const dt = (last.time - first.time) / 1000;
    if (dt < 0.5) return 0;
    const delta = last.bytes - first.bytes;
    if (delta <= 0) return 0;
    return delta / dt;
  }

  // Smoothed recent transfer speed in bytes/second (0 when unknown).
  instantSpeed(): number {
    return this.smoothed > 0 ? Math.round(this.smoothed) : 0;
  }

  // Average speed over the whole run in bytes/second.
  static averageSpeed(bytesDone: number, startedAt: number, nowMs: number): number {
    const elapsed = (nowMs - startedAt) / 1000;
    if (elapsed <= 0 || bytesDone <= 0) return 0;
    return Math.round(bytesDone / elapsed);
  }

  // Remaining time in seconds, or ETA_UNKNOWN when it cannot be estimated reliably.
  static etaSeconds(remainingBytes: number, speed: number): number {
    if (remainingBytes <= 0) return 0;
    if (speed < MIN_SPEED_BYTES) return ETA_UNKNOWN;
    const seconds = Math.ceil(remainingBytes / speed);
    if (seconds > MAX_ETA_SECONDS) return ETA_UNKNOWN;
    return seconds;
  }
}

// ---------------------------------------------------------------------------
// 第八轮：按「本次总任务剩余量」算预计还需 / 预计完成
// ---------------------------------------------------------------------------

export interface EtaItemLike {
  status: string;
  size: number;
  progress: number;
}

function clampPct(value: number): number {
  if (!Number.isFinite(value)) return 0;
  if (value < 0) return 0;
  if (value > 100) return 100;
  return value;
}

// 本次总任务剩余字节：
//   = 所有「等待」文件大小之和
//   + 「进行中」文件的未传部分（大小 × (1 - 进度/100)）
// 已同步 / 跳过 / 失败 / 已取消 不计入剩余。
export function remainingBytesOf(items: EtaItemLike[]): number {
  let remaining = 0;
  for (const item of items) {
    const size = Number.isFinite(item.size) && item.size > 0 ? item.size : 0;
    if (item.status === 'waiting') remaining += size;
    else if (item.status === 'copying') remaining += size * (1 - clampPct(item.progress) / 100);
  }
  return Math.round(remaining);
}

// 当前文件的单文件预计（只在当前文件卡片里单独标注「单文件」，不与总预计混用）。
export function singleFileEtaSeconds(size: number, progress: number, effectiveSpeed: number): number {
  if (!Number.isFinite(size) || size <= 0) return 0;
  return SpeedEstimator.etaSeconds(size * (1 - clampPct(progress) / 100), effectiveSpeed);
}

export interface EtaUpdateResult {
  etaSeconds: number;      // 平滑后的本次总任务预计还需（秒）；ETA_UNKNOWN = 估算中
  effectiveSpeed: number;  // 平滑后的平均（有效）速度（bytes/s）；0 = 还没有有效样本
  sufficient: boolean;     // 速度样本是否足够给出预计
  samples: number;         // 已累计的有效速度样本数
  activeMs: number;        // 有效传输时长（毫秒）
}

// 第八轮：总任务 ETA 状态。
//  - tick() 只在真正复制的时段累计「有效传输时长」；扫描 / 比对 / 暂停等待 / 网络等待不累计。
//  - update() 用 已传字节 / 有效传输时长 得平均（有效）速度，再做指数平滑；样本不足 → 估算中。
//  - 瞬时速度没有入参：它只供 UI 展示，永远不会把 ETA 压短。
export class EtaTracker {
  private lastTickMs: number = 0;
  private hasTick: boolean = false;
  private wasTransferring: boolean = false;
  private activeMs: number = 0;
  private smoothedSpeed: number = 0;
  private etaSeconds: number = ETA_UNKNOWN;
  private samples: number = 0;

  reset(): void {
    this.lastTickMs = 0;
    this.hasTick = false;
    this.wasTransferring = false;
    this.activeMs = 0;
    this.smoothedSpeed = 0;
    this.etaSeconds = ETA_UNKNOWN;
    this.samples = 0;
  }

  // 每个进度刷新点调用。transferring 只在 copying / retrying 且未暂停、未请求停止时为 true。
  // 上一次 tick 到这一次 tick 的间隔，只有「上一次处于传输中」才计入有效传输时长。
  tick(nowMs: number, transferring: boolean): void {
    if (this.hasTick && this.wasTransferring && nowMs > this.lastTickMs) {
      this.activeMs += nowMs - this.lastTickMs;
    }
    this.lastTickMs = nowMs;
    this.hasTick = true;
    this.wasTransferring = transferring;
  }

  activeDurationMs(): number { return this.activeMs; }

  // 平滑后的平均（有效）速度（bytes/s）。只由 已传字节 / 有效传输时长 决定。
  effectiveSpeed(bytesDone: number): number {
    if (this.activeMs <= 0 || bytesDone <= 0) return 0;
    return Math.round(bytesDone * 1000 / this.activeMs);
  }

  // 每次进度刷新都调用：remainingBytes = 本次总任务剩余字节（见 remainingBytesOf）。
  update(remainingBytes: number, bytesDone: number, nowMs: number): EtaUpdateResult {
    if (remainingBytes <= 0) {
      this.etaSeconds = 0;
      return { etaSeconds: 0, effectiveSpeed: Math.round(this.smoothedSpeed), sufficient: true,
        samples: this.samples, activeMs: Math.round(this.activeMs) };
    }
    if (this.activeMs <= 0 || bytesDone <= 0) {
      this.etaSeconds = ETA_UNKNOWN;
      return { etaSeconds: ETA_UNKNOWN, effectiveSpeed: 0, sufficient: false,
        samples: this.samples, activeMs: Math.round(this.activeMs) };
    }
    const rawSpeed = bytesDone * 1000 / this.activeMs;
    this.smoothedSpeed = this.smoothedSpeed <= 0
      ? rawSpeed : this.smoothedSpeed * (1 - SPEED_EMA) + rawSpeed * SPEED_EMA;
    this.samples++;
    const sufficient = this.activeMs >= ETA_MIN_ACTIVE_MS && this.samples >= ETA_MIN_SAMPLES;
    if (!sufficient) {
      this.etaSeconds = ETA_UNKNOWN;
      return { etaSeconds: ETA_UNKNOWN, effectiveSpeed: Math.round(this.smoothedSpeed), sufficient: false,
        samples: this.samples, activeMs: Math.round(this.activeMs) };
    }
    const rawEta = SpeedEstimator.etaSeconds(remainingBytes, this.smoothedSpeed);
    if (rawEta === ETA_UNKNOWN) {
      this.etaSeconds = ETA_UNKNOWN;
      return { etaSeconds: ETA_UNKNOWN, effectiveSpeed: Math.round(this.smoothedSpeed), sufficient: false,
        samples: this.samples, activeMs: Math.round(this.activeMs) };
    }
    // ETA 平滑：避免随每次刷新大跳。
    if (this.etaSeconds === ETA_UNKNOWN || this.etaSeconds <= 0) this.etaSeconds = rawEta;
    else this.etaSeconds = Math.max(1, Math.round(this.etaSeconds * (1 - ETA_EMA) + rawEta * ETA_EMA));
    return { etaSeconds: this.etaSeconds, effectiveSpeed: Math.round(this.smoothedSpeed), sufficient: true,
      samples: this.samples, activeMs: Math.round(this.activeMs) };
  }
}

export function formatEta(seconds: number): string {
  if (seconds === ETA_UNKNOWN || seconds < 0) return '估算中';
  if (seconds <= 0) return '即将完成';
  if (seconds < 60) return `${seconds} 秒`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} 分 ${seconds % 60} 秒`;
  const hours = Math.floor(minutes / 60);
  return `${hours} 小时 ${minutes % 60} 分`;
}

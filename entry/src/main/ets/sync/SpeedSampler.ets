// 第二十二轮：速度采样 / 速度曲线（唯一口径）。
//
// 上一轮的三处根因（真机截图「186 MB/s 尖峰 → 一路衰减」的来源）：
//  1) 「平均」其实是「本次已完成字节 ÷ 有效传输时长」（累计平均，从本次运行开始算）再做 EMA；
//  2) 「有效传输时长」错过了一段：开始计时那一刻，服务器其实已经传了很多字节
//     （派发 1179 个任务期间就在传），于是第一个样本 = 167MB ÷ 0.9s ≈ 186 MB/s；
//  3) 之后累计平均被这个首点污染，EMA 一路「双曲线」衰减。
//
// 本轮口径（全部在这里实现，页面 / 通知 / 卡片 / ETA 共用同一份结果）：
//   · 基线：第一次观测只记 (at, bytes) 当基线 → 不产生速度点、不产生速度。
//   · 增量：相邻两次观测的字节差 ÷ 两次观测的「实际经过时间」（单调时钟毫秒）→ 原始瞬时速度。
//           绝不用「名义 1 秒」或「有效传输时长」去摊。
//   · 断线/重置：重开 App（进程内无历史）、重进详情（breakSegment）、或轮询间隔异常拉长
//           （> max(10s, 3×最近间隔中位数)）→ 重新只记基线，曲线的下一个点 gap=true（断线）。
//   · 丢弃：字节回退（delta < 0）、或 delta > 本次剩余总量（不可能增量）→ 丢弃该观测、
//           重新记基线（gap=true），不画尖峰；同 ms 重复上报 / 间隔 < 0.5s（同一轮询的重复快照）
//           一律忽略。reason 只写原因码，不写服务器地址 / Token。
//   · 瞬时（绿线）：最近 3 个「有效原始速度」的中位数（短窗平滑，抗单点跳变，正常速度下有起伏）。
//   · 平均（蓝线）：近 3 分钟滚动平均 = 窗口内（字节增量 ÷ 窗口实际时长），窗口 = 当前连续段内最近 180s。
//           和瞬时同窗口可比；不再画「全程累计平均」。
//   · 峰值：平滑后的瞬时峰值（= 绿线最大值）。
//   · ETA：剩余字节 ÷ 近 3 分钟滚动平均（样本足够时）；样本不足 / 速度 < 1 KB/s → ETA_UNKNOWN（估算中）。
//
// 纯逻辑：不依赖 ArkUI / 网络，Node 单测可直接转译执行。

export interface SpeedTick {
  at: number;     // 单调时钟毫秒（不是墙钟，不受系统时间被改的影响）
  bytes: number;  // 该次观测的「本次已传输字节」（跳过文件不计，已完成只计一次，进行中按百分比折算）
}

export interface SpeedCurvePoint {
  at: number;    // 采样时刻（单调时钟毫秒）
  now: number;   // 瞬时速度（最近 3 个有效原始值的中位数）bytes/s
  avg: number;   // 近 3 分钟滚动平均 bytes/s
  gap: boolean;  // true = 与上一个点之间断线（重置基线后的第一个点）
}

export interface SpeedSampleResult {
  accepted: boolean;   // 这次观测是否形成了有效速度点
  hasInstant: boolean; // 是否已有平滑瞬时速度
  instant: number;     // 平滑瞬时速度 bytes/s（= 最近 3 个有效原始值的中位数）
  avg: number;         // 近 3 分钟滚动平均 bytes/s
  samples: number;     // 窗口内有效速度点数（= 曲线的点数）
  sufficient: boolean; // 是否够算 ETA（>=2 个有效速度点且平均速度 >= 1 KB/s）
  reason: string;      // 被忽略/丢弃/重置的原因码：'' | baseline | same-time | too-close | gap | backward | jump
  gap: boolean;        // 这次是否把曲线断开（重置了基线）
  peak: number;        // 平滑瞬时峰值（= 窗口内 Green 线最大值）
}

export const SPEED_SAMPLE_WINDOW_MS: number = 180000; // 近 3 分钟（滚动平均 + 曲线横轴窗口）
export const SPEED_SAMPLE_MAX_COUNT: number = 240;    // 3 分钟窗口内的点数上限
export const SPEED_GAP_FLOOR_MS: number = 10000;       // 间隔 > 10 秒 → 视为异常拉长
export const SPEED_GAP_FACTOR: number = 3;             // 或 > 最近间隔中位数的 3 倍
export const SPEED_MIN_DT_MS: number = 500;            // < 0.5 秒 = 同一轮询的重复快照，忽略
export const SPEED_SMOOTH_WINDOW: number = 3;          // 瞬时平滑：最近 3 个有效原始速度取中位数
export const SPEED_MIN_AVG_BYTES: number = 1024;       // < 1 KB/s → 样本不足（ETA 估算中）
export const SPEED_MIN_POINTS_FOR_ETA: number = 2;     // 至少 2 个有效速度点才给 ETA

function medianOf(values: number[]): number {
  const n: number = values.length;
  if (n === 0) return 0;
  const sorted: number[] = values.slice().sort((a: number, b: number): number => a - b);
  const mid: number = Math.floor(n / 2);
  if (n % 2 === 1) return sorted[mid];
  return (sorted[mid - 1] + sorted[mid]) / 2;
}

export class SpeedSampler {
  private points: SpeedCurvePoint[] = [];
  private rawRecent: number[] = [];   // 最近 3 个有效原始速度（中位数平滑用）
  private obs: SpeedTick[] = [];      // 当前连续段内、3 分钟窗口内的观测（含基线）
  private dts: number[] = [];         // 最近 5 个有效间隔（ms）→ 自适应「异常拉长」阈值
  private hasBaseline: boolean = false;
  private lastAt: number = 0;
  private lastBytes: number = 0;
  private gapPending: boolean = false;

  reset(): void {
    this.points = [];
    this.rawRecent = [];
    this.obs = [];
    this.dts = [];
    this.hasBaseline = false;
    this.lastAt = 0;
    this.lastBytes = 0;
    this.gapPending = false;
  }

  /** 重进详情 / 暂停后继续：保留已画出的曲线历史，但下一次观测只当新基线（曲线在这里断线）。 */
  breakSegment(): void {
    this.hasBaseline = false;
    this.lastAt = 0;
    this.lastBytes = 0;
    this.obs = [];
    this.rawRecent = [];
    this.dts = [];
    this.gapPending = true;
  }

  sampleCount(): number { return this.points.length; }

  /** 曲线点（时间升序）的拷贝。 */
  pointsCopy(): SpeedCurvePoint[] {
    const out: SpeedCurvePoint[] = [];
    for (const p of this.points) out.push({ at: p.at, now: p.now, avg: p.avg, gap: p.gap });
    return out;
  }

  /** 当前连续段内的观测（含基线）—— 测试 / 调试用。 */
  ticksCopy(): SpeedTick[] {
    const out: SpeedTick[] = [];
    for (const t of this.obs) out.push({ at: t.at, bytes: t.bytes });
    return out;
  }

  private gapThresholdMs(): number {
    if (this.dts.length === 0) return Number.POSITIVE_INFINITY; // 还没形成正常间隔：按真实间隔直接算（绝不用名义 1 秒）
    const med: number = medianOf(this.dts);
    return Math.max(SPEED_GAP_FLOOR_MS, med * SPEED_GAP_FACTOR);
  }

  /** 只保留「近 3 分钟窗口」内的曲线点：窗口外的旧点不再参与曲线 / 峰值 / 平均。 */
  private pruneWindow(at: number): void {
    while (this.points.length > 0 && at - this.points[0].at > SPEED_SAMPLE_WINDOW_MS) this.points.shift();
  }

  private rebaseline(at: number, bytes: number): void {
    this.hasBaseline = true;
    this.lastAt = at;
    this.lastBytes = bytes;
    this.obs = [{ at: at, bytes: bytes }];
    this.rawRecent = [];
    this.gapPending = true;
    this.pruneWindow(at);
  }

  private result(accepted: boolean, reason: string, gap: boolean): SpeedSampleResult {
    const n: number = this.points.length;
    const last: SpeedCurvePoint | undefined = n > 0 ? this.points[n - 1] : undefined;
    const instant: number = last !== undefined ? last.now : 0;
    const avg: number = last !== undefined ? last.avg : 0;
    let peak: number = 0;
    for (const p of this.points) if (p.now > peak) peak = p.now;
    const sufficient: boolean = n >= SPEED_MIN_POINTS_FOR_ETA && avg >= SPEED_MIN_AVG_BYTES;
    return { accepted: accepted, hasInstant: n > 0, instant: instant, avg: avg, samples: n,
      sufficient: sufficient, reason: reason, gap: gap, peak: peak };
  }

  /**
   * 记录一次「服务器轮询得到的本次已传输字节」的观测。
   * @param at 单调时钟毫秒
   * @param bytes 本次已传输字节（跳过文件不计，已完成只计一次，进行中按百分比折算）
   * @param remainingBytes 本次总剩余字节（用于识别「跳变超过剩余总量」的不可能增量；<=0 / 未传时不做这项检查）
   */
  record(at: number, bytes: number, remainingBytes?: number): SpeedSampleResult {
    const safeBytes: number = Number.isFinite(bytes) && bytes > 0 ? bytes : 0;
    this.pruneWindow(at);
    if (!this.hasBaseline) {
      // 首次观测：只做基线，不产生速度点（不制造尖峰）。
      this.hasBaseline = true;
      this.lastAt = at;
      this.lastBytes = safeBytes;
      this.obs = [{ at: at, bytes: safeBytes }];
      return this.result(false, 'baseline', this.gapPending);
    }
    if (at <= this.lastAt) {
      // 同一时刻/倒序重复上报（多个调用点拿到同一份快照）：不重复计相邻差。
      return this.result(false, 'same-time', false);
    }
    const dt: number = at - this.lastAt;
    if (dt < SPEED_MIN_DT_MS) {
      // 同一个轮询轮次里的重复快照（间隔太短）：忽略，不制造假尖峰。
      return this.result(false, 'too-close', false);
    }
    if (dt > this.gapThresholdMs()) {
      // 轮询间隔异常拉长：重置基线，曲线断线；绝不把间隔期累计字节 ÷ 1 秒。
      this.rebaseline(at, safeBytes);
      return this.result(false, 'gap', true);
    }
    const delta: number = safeBytes - this.lastBytes;
    if (delta < 0) {
      // 字节回退（状态回退 / 进度重算 / 重试）：丢弃该采样，不产生负速度，重置基线。
      this.rebaseline(at, safeBytes);
      return this.result(false, 'backward', true);
    }
    if (remainingBytes !== undefined && remainingBytes > 0 && delta > remainingBytes) {
      // 跳变超过本次剩余总量：不可能增量，丢弃并重置基线。
      this.rebaseline(at, safeBytes);
      return this.result(false, 'jump', true);
    }

    // ---- 有效采样 ----
    const raw: number = delta * 1000 / dt; // bytes/s，真正用实际经过时间算
    this.rawRecent.push(raw);
    while (this.rawRecent.length > SPEED_SMOOTH_WINDOW) this.rawRecent.shift();
    const now: number = Math.round(medianOf(this.rawRecent));

    this.obs.push({ at: at, bytes: safeBytes });
    while (this.obs.length > 2 && at - this.obs[0].at > SPEED_SAMPLE_WINDOW_MS) this.obs.shift();
    const w0: SpeedTick = this.obs[0];
    const span: number = at - w0.at;
    const avg: number = span > 0 ? Math.round((safeBytes - w0.bytes) * 1000 / span) : 0;

    const gap: boolean = this.gapPending;
    this.gapPending = false;
    this.points.push({ at: at, now: now, avg: avg, gap: gap });
    while (this.points.length > 1 && at - this.points[0].at > SPEED_SAMPLE_WINDOW_MS) this.points.shift();
    while (this.points.length > SPEED_SAMPLE_MAX_COUNT) this.points.shift();

    this.dts.push(dt);
    while (this.dts.length > 5) this.dts.shift();

    this.lastAt = at;
    this.lastBytes = safeBytes;
    return this.result(true, '', false);
  }
}

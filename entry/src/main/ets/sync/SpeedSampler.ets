// 第十八轮：真实速度采样。
//
// 每次轮询服务器进度 → 记录 (时间, 已完成字节)；由相邻两次采样算瞬时速度，
// 由「本次已完成字节 ÷ 已用时」算平均速度（口径与详情页 / 通知 / 卡片共用）。
//
//  · 瞬时速度 = (bytes[i] - bytes[i-1]) / (at[i] - at[i-1])  （字节/秒）
//  · 平滑防尖峰：指数平滑（EMA），且单次原始值超过上次平滑值的 4 倍时先封顶再平滑
//  · 停滞（这一次字节没有增加）→ 瞬时速度明确为 0（不是「—」）
//  · 只有 1 次采样时还没有瞬时速度（hasInstant=false）→ 页面显示采集中/—
//  · 只保留近 3 分钟（180000ms）的采样（窗口裁剪），最多存放 120 个采样点
//
// 纯逻辑：不依赖 ArkUI / 网络，Node 单测可直接转译执行。

export interface SpeedTick {
  at: number;     // 采样时间（毫秒）
  bytes: number;  // 该次轮询时的已完成字节（累计）
}

export interface SpeedSampleResult {
  hasInstant: boolean;  // 是否已有瞬时速度（>= 2 次采样）
  instant: number;      // 平滑后的瞬时速度（bytes/s）；停滞 = 0；未出数 = 0
  avg: number;          // 平均速度 = 本次已完成字节 / 已用时（bytes/s）
  samples: number;      // 当前窗口内采样数
}

export const SPEED_SAMPLE_WINDOW_MS: number = 180000; // 近 3 分钟
export const SPEED_SAMPLE_MAX_COUNT: number = 120;
const SPEED_INSTANT_EMA: number = 0.4;   // 新原始瞬时值对平滑值的权重
const SPEED_SPIKE_GUARD: number = 4;     // 单次原始值最多是上次平滑值的 4 倍（防尖峰）

export class SpeedSampler {
  private ticks: SpeedTick[] = [];
  private ema: number = 0;
  private emaValid: boolean = false;

  reset(): void {
    this.ticks = [];
    this.ema = 0;
    this.emaValid = false;
  }

  sampleCount(): number { return this.ticks.length; }

  /** 窗口内采样（时间升序）的拷贝 — 曲线测试 / 调试用。 */
  ticksCopy(): SpeedTick[] {
    const out: SpeedTick[] = [];
    for (const t of this.ticks) out.push({ at: t.at, bytes: t.bytes });
    return out;
  }

  /**
   * 记录一次轮询采样并返回本刻的速度。
   * @param at 采样时间（毫秒）；同一时刻重复上报会被忽略（不制造 0 时间差的假样本）
   * @param bytes 该次轮询的已完成字节（累计）
   * @param runStartedAt 本次运行开始时间（毫秒）；<=0 时退回「第一次采样时刻」当已用时起点
   */
  record(at: number, bytes: number, runStartedAt: number): SpeedSampleResult {
    const safeBytes: number = Number.isFinite(bytes) && bytes > 0 ? bytes : 0;
    const last: SpeedTick | undefined = this.ticks.length > 0 ? this.ticks[this.ticks.length - 1] : undefined;
    if (last !== undefined && at <= last.at) {
      // 同一时刻重复上报（多个调用点拿到同一份快照）：不重复计相邻差，直接返回当前状态。
      return this.currentResult(at, safeBytes, runStartedAt);
    }
    this.ticks.push({ at: at, bytes: safeBytes });
    // 窗口裁剪：只留近 3 分钟（至少保留 2 个才能算相邻差）；超上限再丢掉最旧的。
    while (this.ticks.length > 2 && at - this.ticks[0].at > SPEED_SAMPLE_WINDOW_MS) this.ticks.shift();
    while (this.ticks.length > SPEED_SAMPLE_MAX_COUNT) this.ticks.shift();

    const n: number = this.ticks.length;
    if (n >= 2) {
      const prev: SpeedTick = this.ticks[n - 2];
      const cur: SpeedTick = this.ticks[n - 1];
      const dt: number = (cur.at - prev.at) / 1000;
      const delta: number = cur.bytes - prev.bytes;
      if (dt > 0 && delta > 0) {
        let raw: number = delta / dt;
        if (this.emaValid && this.ema > 0 && raw > this.ema * SPEED_SPIKE_GUARD) {
          raw = this.ema * SPEED_SPIKE_GUARD; // 防尖峰：一次暴涨先封顶
        }
        if (this.emaValid && this.ema > 0) {
          this.ema = this.ema * (1 - SPEED_INSTANT_EMA) + raw * SPEED_INSTANT_EMA;
        } else {
          this.ema = raw;
        }
        this.emaValid = true;
      } else {
        // 停滞（这次字节没增加）→ 瞬时速度明确显示 0；下次有进度时重新起 EMA。
        this.ema = 0;
        this.emaValid = true;
      }
    }
    return this.currentResult(at, safeBytes, runStartedAt);
  }

  private currentResult(at: number, bytes: number, runStartedAt: number): SpeedSampleResult {
    const n: number = this.ticks.length;
    const hasInstant: boolean = n >= 2;
    const instant: number = hasInstant && this.ema > 0 ? Math.round(this.ema) : 0;
    let origin: number = runStartedAt;
    if (!(origin > 0)) origin = n > 0 ? this.ticks[0].at : at;
    const elapsedSec: number = (at - origin) / 1000;
    const avg: number = elapsedSec > 0 && bytes > 0 ? Math.round(bytes / elapsedSec) : 0;
    return { hasInstant: hasInstant, instant: instant, avg: avg, samples: n };
  }
}

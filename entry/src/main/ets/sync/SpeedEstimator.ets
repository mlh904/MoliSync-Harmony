// 纯速度 / ETA 公式（无 ArkUI、无网络，Node 单测可跑）。
//
// 第二十二轮口径：
//  - 速度的唯一来源 = SpeedSampler 的采样结果：
//      · 瞬时（绿线）= 相邻两次观测字节差 ÷ 实际经过时间，再取最近 3 个有效原始值的中位数；
//      · 平均（蓝线 / 下方「近3分钟平均」数字）= 近 3 分钟滚动平均（窗口内增量字节 ÷ 窗口实际时长）。
//  - 本次预计还需 = 本次总剩余字节 ÷ 近 3 分钟滚动平均（样本足够且 >= 1 KB/s 时）。
//      · 剩余字节 remainingBytesOf = 所有「等待」文件大小 + 「进行中」文件未传部分（大小 × (1 - 进度)）
//      · 已同步 / 跳过 / 失败 / 已取消 不计入剩余。
//  - 单文件预计 = 该文件未传部分 ÷ 同一个滚动平均速度（样本不足 → ETA_UNKNOWN「估算中」）。
//  - 本次预计完成 = 现在 + 本次预计还需。
//  - 样本不足（< 2 个有效速度点）或速度 < 1 KB/s 或估算 > 24 小时 → ETA_UNKNOWN。
//  - 暂停时调用方把速度置 0、ETA 置 ETA_UNKNOWN，页面显示「已暂停」。
//
// （旧的「全程累计平均 + EMA」EtaTracker 已在第二十二轮删除：它会把首点尖峰一路带下去。）

export interface SpeedSample {
  time: number;
  bytes: number;
}

export const ETA_UNKNOWN: number = -1;
const MIN_SPEED_BYTES: number = 1024;
const MAX_ETA_SECONDS: number = 24 * 3600;

// 第二十二轮：ETA 样本门槛（与 SpeedSampler 的 sufficient 同义，集中写在这里）。
export const ETA_MIN_POINTS: number = 2;

export class SpeedEstimator {
  // 剩余时间（秒），算不出来返回 ETA_UNKNOWN（页面显示「估算中」）。
  static etaSeconds(remainingBytes: number, speed: number): number {
    if (remainingBytes <= 0) return 0;
    if (!Number.isFinite(speed) || speed < MIN_SPEED_BYTES) return ETA_UNKNOWN;
    const seconds = Math.ceil(remainingBytes / speed);
    if (seconds > MAX_ETA_SECONDS) return ETA_UNKNOWN;
    return seconds;
  }

  // 全程（含扫描等）累计平均 —— 第二十二轮已不用于任何显示 / ETA，仅留作兼容查询。
  static averageSpeed(bytesDone: number, startedAt: number, nowMs: number): number {
    const elapsed = (nowMs - startedAt) / 1000;
    if (elapsed <= 0 || bytesDone <= 0) return 0;
    return Math.round(bytesDone / elapsed);
  }
}

export function etaSeconds(remainingBytes: number, speed: number): number {
  return SpeedEstimator.etaSeconds(remainingBytes, speed);
}

// ---------------------------------------------------------------------------
// 本次总任务剩余量 / 已传输字节（纯函数，两处 recount 共用同一口径）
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

// 本次已传输字节（第二十二轮明确口径）：
//   = 所有「已同步」文件大小（每个只算一次）
//   + 「进行中」文件 × 进度百分比
//   「跳过」/「失败」/「已取消」/「等待」不计。
// 每次都从 item 列表整体重算（不是累加）→ 重试 / 状态回退不会重复计数。
export function transferredBytesOf(items: EtaItemLike[]): number {
  let done = 0;
  for (const item of items) {
    const size = Number.isFinite(item.size) && item.size > 0 ? item.size : 0;
    if (item.status === 'synced') done += size;
    else if (item.status === 'copying') done += size * clampPct(item.progress) / 100;
  }
  return Math.round(done);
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

export function formatEta(seconds: number): string {
  if (seconds === ETA_UNKNOWN || seconds < 0) return '估算中';
  if (seconds <= 0) return '即将完成';
  if (seconds < 60) return `${seconds} 秒`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} 分 ${seconds % 60} 秒`;
  const hours = Math.floor(minutes / 60);
  return `${hours} 小时 ${minutes % 60} 分`;
}

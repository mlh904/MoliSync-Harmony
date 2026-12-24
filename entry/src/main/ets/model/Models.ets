// Local data models for MoliSync.

export interface ServerConfig {
  id: string;
  name: string;
  address: string;
  credentialId: string;
  createdAt: number;
}

export interface SyncTask {
  id: string;
  serverId: string;
  name: string;
  enabled: boolean;
  sourcePath: string;
  targetPath: string;
  deleteExtra: boolean;
  whitelistMode: boolean;
  whitelistExts: string[];
  blacklistExts: string[];
  concurrency: number;
  sizeMismatch: string; // 'overwrite' | 'skip'
  maxRetries: number;
  createdAt: number;
  lastRunAt: number;
  lastRunResult: string; // '' | 'success' | 'failed' | 'stopped'
}

export interface RunItem {
  relPath: string;
  size: number;
  status: string; // waiting | copying | synced | skipped | failed | canceled
  reason: string;
  progress: number;
  overwrite: boolean;
}

export interface RunLog {
  time: number;
  level: string; // info | warn | error
  text: string;
}

export interface RunRecord {
  id: string;
  taskId: string;
  taskName: string;
  serverId: string;
  startedAt: number;
  endedAt: number;
  durationMs: number;
  total: number;
  synced: number;
  skipped: number;
  failed: number;
  deleted: number;
  result: string; // success | failed | stopped
  items: RunItem[];
  logs: RunLog[];
}

export interface GlobalSettings {
  whitelistExts: string[];
  blacklistExts: string[];
  notifyComplete: boolean;
  notifyFail: boolean;
  notifyProgress: boolean;
  notifySound: boolean;
  notifyPermissionAsked: boolean; // 第十六轮：首次运行是否已请求过通知权限（被拒后不再反复弹）
  motionEnabled: boolean; // 第四轮：Dock 指示器/缩放/弹跳等动效
  hapticEnabled: boolean; // 第四轮：轻触觉反馈
}

// Persisted snapshot of a run that was still in flight when the app was killed.
// Used to offer "恢复续跑" on the next launch.
export interface ActiveRunState {
  runId: string;
  taskId: string;
  taskName: string;
  serverId: string;
  startedAt: number;
  updatedAt: number;
  phase: string;
  lastFile: string;
  total: number;
  synced: number;
  skipped: number;
  failed: number;
}

// 第七轮：本地保存的「已提交服务器任务 ID 映射」（监控型架构的数据之一）。
// tid 是 OpenList 复制任务 ID；srcPath / dstPath 供本地记录丢失后按源/目标路径找回任务。
export interface ServerTaskBinding {
  tid: string;
  taskId: string;
  relPath: string;
  size: number;
  srcPath: string;
  dstPath: string;
  submittedAt: number;
}

// 第十四轮：一次运行（「本次下发」）的范围。
// 卡片手动刷新 / App 详情对账只更新本次运行的服务器进度：
//   - 总数固定为本次下发数 dispatchTotal（绝不被服务器上的历史复制任务撑大）；
//   - 先按本次运行的服务器任务 ID 集合 tids 匹配；
//   - ID 丢失（tids 为空或服务器列表里找不到）时，按 源/目标路径 + 本次运行时间窗 找回，时间窗外的历史任务不算。
export interface RunScope {
  taskId: string;
  runId: string;
  serverId: string;
  startedAt: number;     // 本次运行开始（本机毫秒时间戳）
  endedAt: number;       // 本次运行结束（0 = 仍在进行）
  dispatchTotal: number; // 本次下发数（总数口径）
  tids: string[];        // 本次运行下发的服务器复制任务 ID 集合
}

// 第十四轮：最近一次桌面卡片手动刷新的诊断记录（App 设置 / 操作日志里可看）。
// 只记时间与结果（成功条数或失败原因），绝不记 token / 服务器地址。
export interface CardRefreshDiag {
  at: number;       // 结束时间
  result: string;   // 'success' | 'failed'
  reason: string;   // '' | 'network' | 'auth' | 'no_task' | 'unknown'
  count: number;    // 成功时：写回的本次运行进度条数
}

export interface RunSnapshot {
  runId: string;
  taskId: string;
  taskName: string;
  phase: string; // idle | refreshing | comparing | dispatching | copying | retrying | finished | paused | error
  scanSide: string;
  scannedFiles: number;
  scannedDirs: number;
  scanningPath: string;
  pausedMessage: string;
  total: number;
  synced: number;
  skipped: number;
  failed: number;
  deleted: number;
  processed: number;
  percent: number;
  currentFile: string;
  currentPath: string;
  currentSize: number;
  currentProgress: number;
  paused: boolean;
  pauseState: string; // '' | 'pausing' | 'paused'
  totalBytes: number;
  syncedBytes: number;
  speedAvg: number;
  speedNow: number;
  speedEstimated: boolean;
  etaSeconds: number;
  // 第八轮：本次总任务剩余字节 / ETA 计算时刻 / 暂停时刻
  remainingBytes: number;
  etaAt: number;
  pausedAt: number;
  // 第十轮：一次性下发的进度（下发阶段把全部待复制文件按目录分组、names[] 批量提交给 OpenList）。
  // dispatchTotal = 本次需要下发的文件总数；dispatchDone = 已成功交给服务器的文件数；dispatchFailed = 下发失败的文件数。
  dispatchTotal: number;
  dispatchDone: number;
  dispatchFailed: number;
  items: RunItem[];
  logs: RunLog[];
  active: boolean;
  stopRequested: boolean;
  result: string;
  error: string;
  startedAt: number;
  endedAt: number;
  // 第七轮（监控型架构）：
  // serverDriven = 这份快照是从 OpenList 的 undone/done 任务列表重建的（不是本机引擎实时快照）；
  // serverMissing = 查询成功但按本地任务 ID 与源/目标路径都没找到对应服务器任务（如实显示「服务器无此任务」）；
  // snapshotAt = 该快照对应的服务器查询时间（0 = 本机引擎实时快照）。
  serverDriven: boolean;
  serverMissing: boolean;
  snapshotAt: number;
}

// 第九轮：OpenList 服务器上未匹配到本机同步任务的复制任务
// （本地状态丢失 / 重装后按源/目标路径也找不到对应任务时，在执行记录页单列「服务器任务」可点看）。
export interface ServerTaskView {
  tid: string;
  serverId: string;
  name: string;
  srcPath: string;
  dstPath: string;
  state: string;
  progress: number;
  totalBytes: number;
  snapshotAt: number;
  snapshot: RunSnapshot;
}

export function defaultWhitelist(): string[] {
  return ['mp4', 'mkv', 'avi', 'mov', 'wmv', 'flv', 'webm', 'm4v', 'ts', 'm2ts', 'mpg', 'mpeg', 'rmvb', '3gp'];
}

export function defaultBlacklist(): string[] {
  return ['tmp', 'part', 'crdownload'];
}

export function defaultSettings(): GlobalSettings {
  const settings: GlobalSettings = {
    whitelistExts: defaultWhitelist(), blacklistExts: defaultBlacklist(),
    notifyComplete: true, notifyFail: true, notifyProgress: true, notifySound: false,
    notifyPermissionAsked: false,
    motionEnabled: true, hapticEnabled: true
  };
  return settings;
}

// Older stored settings may lack the notification flags.
export function normalizeSettings(input: GlobalSettings | null | undefined): GlobalSettings {
  const fallback = defaultSettings();
  if (input === null || input === undefined) return fallback;
  const out: GlobalSettings = {
    whitelistExts: Array.isArray(input.whitelistExts) ? input.whitelistExts : fallback.whitelistExts,
    blacklistExts: Array.isArray(input.blacklistExts) ? input.blacklistExts : fallback.blacklistExts,
    notifyComplete: typeof input.notifyComplete === 'boolean' ? input.notifyComplete : fallback.notifyComplete,
    notifyFail: typeof input.notifyFail === 'boolean' ? input.notifyFail : fallback.notifyFail,
    notifyProgress: typeof input.notifyProgress === 'boolean' ? input.notifyProgress : fallback.notifyProgress,
    notifySound: typeof input.notifySound === 'boolean' ? input.notifySound : fallback.notifySound,
    notifyPermissionAsked: typeof input.notifyPermissionAsked === 'boolean' ? input.notifyPermissionAsked : fallback.notifyPermissionAsked,
    motionEnabled: typeof input.motionEnabled === 'boolean' ? input.motionEnabled : fallback.motionEnabled,
    hapticEnabled: typeof input.hapticEnabled === 'boolean' ? input.hapticEnabled : fallback.hapticEnabled
  };
  return out;
}

export function emptySnapshot(taskId: string, taskName: string): RunSnapshot {
  const snapshot: RunSnapshot = {
    runId: '',
    taskId: taskId,
    taskName: taskName,
    phase: 'idle',
    scanSide: '',
    scannedFiles: 0,
    scannedDirs: 0,
    scanningPath: '',
    pausedMessage: '',
    total: 0,
    synced: 0,
    skipped: 0,
    failed: 0,
    deleted: 0,
    processed: 0,
    percent: 0,
    currentFile: '',
    currentPath: '',
    currentSize: 0,
    currentProgress: 0,
    paused: false,
    pauseState: '',
    totalBytes: 0,
    syncedBytes: 0,
    speedAvg: 0,
    speedNow: 0,
    speedEstimated: false,
    etaSeconds: -1,
    remainingBytes: 0,
    etaAt: 0,
    pausedAt: 0,
    dispatchTotal: 0,
    dispatchDone: 0,
    dispatchFailed: 0,
    items: [],
    logs: [],
    active: false,
    stopRequested: false,
    result: '',
    error: '',
    startedAt: 0,
    endedAt: 0,
    serverDriven: false,
    serverMissing: false,
    snapshotAt: 0
  };
  return snapshot;
}

export function cloneItem(item: RunItem): RunItem {
  const copy: RunItem = {
    relPath: item.relPath, size: item.size, status: item.status, reason: item.reason,
    progress: item.progress, overwrite: item.overwrite
  };
  return copy;
}

export function cloneSnapshot(snapshot: RunSnapshot): RunSnapshot {
  const items: RunItem[] = [];
  for (const item of snapshot.items) items.push(cloneItem(item));
  const logs: RunLog[] = [];
  for (const log of snapshot.logs) logs.push({ time: log.time, level: log.level, text: log.text });
  const copy: RunSnapshot = {
    runId: snapshot.runId, taskId: snapshot.taskId, taskName: snapshot.taskName, phase: snapshot.phase,
    scanSide: snapshot.scanSide, scannedFiles: snapshot.scannedFiles, scannedDirs: snapshot.scannedDirs,
    scanningPath: snapshot.scanningPath, pausedMessage: snapshot.pausedMessage,
    total: snapshot.total, synced: snapshot.synced, skipped: snapshot.skipped, failed: snapshot.failed,
    deleted: snapshot.deleted, processed: snapshot.processed, percent: snapshot.percent,
    currentFile: snapshot.currentFile, currentPath: snapshot.currentPath, currentSize: snapshot.currentSize,
    currentProgress: snapshot.currentProgress, paused: snapshot.paused, pauseState: snapshot.pauseState,
    totalBytes: snapshot.totalBytes, syncedBytes: snapshot.syncedBytes, speedAvg: snapshot.speedAvg,
    speedNow: snapshot.speedNow, speedEstimated: snapshot.speedEstimated, etaSeconds: snapshot.etaSeconds,
    remainingBytes: snapshot.remainingBytes > 0 ? snapshot.remainingBytes : 0,
    etaAt: snapshot.etaAt > 0 ? snapshot.etaAt : 0,
    pausedAt: snapshot.pausedAt > 0 ? snapshot.pausedAt : 0,
    dispatchTotal: snapshot.dispatchTotal > 0 ? snapshot.dispatchTotal : 0,
    dispatchDone: snapshot.dispatchDone > 0 ? snapshot.dispatchDone : 0,
    dispatchFailed: snapshot.dispatchFailed > 0 ? snapshot.dispatchFailed : 0,
    items: items, logs: logs, active: snapshot.active,
    stopRequested: snapshot.stopRequested, result: snapshot.result, error: snapshot.error,
    startedAt: snapshot.startedAt, endedAt: snapshot.endedAt,
    serverDriven: snapshot.serverDriven === true, serverMissing: snapshot.serverMissing === true,
    snapshotAt: snapshot.snapshotAt > 0 ? snapshot.snapshotAt : 0
  };
  return copy;
}

// 第七轮：本地只留一份「最近进度快照」作打开瞬间的占位（随后会被服务器查询结果覆盖）。
// 快照可能很大（明细数千条、日志数千行），落盘前裁成摘要：保留统计 / 速度 / 前 120 条明细 / 前 30 行日志。
export function compactSnapshot(snapshot: RunSnapshot): RunSnapshot {
  const copy = cloneSnapshot(snapshot);
  if (copy.items.length > 120) copy.items = copy.items.slice(0, 120);
  if (copy.logs.length > 30) copy.logs = copy.logs.slice(Math.max(0, copy.logs.length - 30));
  return copy;
}

export function cloneTask(task: SyncTask): SyncTask {
  const copy: SyncTask = {
    id: task.id, serverId: task.serverId, name: task.name, enabled: task.enabled,
    sourcePath: task.sourcePath, targetPath: task.targetPath, deleteExtra: task.deleteExtra,
    whitelistMode: task.whitelistMode, whitelistExts: task.whitelistExts.slice(),
    blacklistExts: task.blacklistExts.slice(), concurrency: task.concurrency,
    sizeMismatch: task.sizeMismatch, maxRetries: task.maxRetries, createdAt: task.createdAt,
    lastRunAt: task.lastRunAt, lastRunResult: task.lastRunResult
  };
  return copy;
}

// Converts a finished RunRecord into the snapshot shape used by the progress page.
export function snapshotFromRecord(record: RunRecord): RunSnapshot {
  const snap: RunSnapshot = emptySnapshot(record.taskId, record.taskName);
  snap.runId = record.id;
  snap.phase = 'finished';
  snap.total = record.total;
  snap.synced = record.synced;
  snap.skipped = record.skipped;
  snap.failed = record.failed;
  snap.deleted = record.deleted;
  snap.processed = record.synced + record.skipped + record.failed;
  snap.percent = record.total > 0 ? Math.round((snap.processed * 100) / record.total) : 100;
  snap.items = [];
  for (const item of record.items) snap.items.push(cloneItem(item));
  snap.logs = [];
  for (const log of record.logs) snap.logs.push({ time: log.time, level: log.level, text: log.text });
  snap.active = false;
  snap.result = record.result;
  snap.startedAt = record.startedAt;
  snap.endedAt = record.endedAt;
  let totalBytes = 0;
  for (const item of record.items) {
    if (item.status !== 'skipped') totalBytes += item.size;
  }
  snap.totalBytes = totalBytes;
  return snap;
}


export interface StatusBuckets {
  waiting: number;
  copying: number;
  synced: number;
  failed: number;
  skipped: number;
}

// Fixed five-bucket distribution: 等待 / 进行中 / 成功 / 失败 / 跳过.
// Every item lands in exactly one bucket, so waiting+copying+synced+failed+skipped === items.length
// (the old chart counted skipped twice: once as skipped and again in 其他).
// `canceled` items belong to the failed bucket because recount() already reports them as failed.
export function countStatusBuckets(items: RunItem[]): StatusBuckets {
  const out: StatusBuckets = { waiting: 0, copying: 0, synced: 0, failed: 0, skipped: 0 };
  for (const item of items) {
    if (item.status === 'waiting') out.waiting++;
    else if (item.status === 'copying') out.copying++;
    else if (item.status === 'synced') out.synced++;
    else if (item.status === 'failed' || item.status === 'canceled') out.failed++;
    else if (item.status === 'skipped') out.skipped++;
    else out.skipped++;
  }
  return out;
}

export function bucketOfStatus(status: string): number {
  if (status === 'waiting') return 0;
  if (status === 'copying') return 1;
  if (status === 'synced') return 2;
  if (status === 'failed' || status === 'canceled') return 3;
  return 4;
}

// 第八轮：文件明细筛选（纯函数，Node 单测可直接验证「计数与列表一致」）。
// 注意 failed 筛选与状态分布图的「失败」桶保持一致：failed + canceled。
export function filterRunItems(items: RunItem[], filter: string): RunItem[] {
  if (filter === 'all') return items.slice();
  if (filter === 'failed') {
    return items.filter((i: RunItem): boolean => i.status === 'failed' || i.status === 'canceled');
  }
  return items.filter((i: RunItem): boolean => i.status === filter);
}

export function countRunItems(items: RunItem[], filter: string): number {
  return filterRunItems(items, filter).length;
}

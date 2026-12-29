// 第十六轮：通知栏进度 —— 内容绑定 / 防刷屏 / 完成失败通知 / 权限路径 / 二次确认语义 的纯逻辑。
// 不依赖 ArkUI 与 NotificationKit，Node 单测可直接转译执行。
import { RunSnapshot, RunRecord, GlobalSettings } from './Models';
import { formatClock, formatSpeed } from './Format';

export const PROGRESS_NOTIFICATION_ID: number = 1001;
export const DONE_NOTIFICATION_ID: number = 1002;

export const NOTIFY_ACTION_PAUSE: string = 'pause';
export const NOTIFY_ACTION_STOP: string = 'stop';
export const NOTIFY_ACTION_RETRY_FAILED: string = 'retryFailed';

// 通知 → EntryAbility 的 Want 参数名（consumeWant 里读取）。
export const NOTIFY_PARAM_ACTION: string = 'molisyncNotifyAction';
export const NOTIFY_PARAM_TASK: string = 'molisyncNotifyTaskId';
export const NOTIFY_PARAM_RECORD: string = 'molisyncRecordId';
export const NOTIFY_PARAM_RETRY: string = 'molisyncRetryFailed';
export const NOTIFY_PARAM_OPEN_TASK: string = 'molisyncOpenTaskId';

// 每个 WantAgent 用不同的 requestCode（避免同 requestCode 互相覆盖）。
export const NOTIFY_REQUEST_CODE_OPEN_TASK: number = 2101;
export const NOTIFY_REQUEST_CODE_PAUSE: number = 2102;
export const NOTIFY_REQUEST_CODE_STOP: number = 2103;
export const NOTIFY_REQUEST_CODE_FINISHED: number = 2104;
export const NOTIFY_REQUEST_CODE_RETRY: number = 2105;
export const NOTIFY_REQUEST_CODE_REOPEN_RESULT: number = 2106;

// 同一通知 ID 的更新最小间隔（防刷屏；内容没变根本不发）。
export const PROGRESS_NOTIFY_MIN_INTERVAL_MS: number = 1200;

export interface ProgressNotificationSpec {
  id: number;
  taskId: string;
  title: string;
  text: string;
  additionalText: string;
  percent: number;
  fileName: string;
  paused: boolean;
}

export interface ProgressNotifyMemory {
  key: string;
  at: number;
}

export interface FinishedSummary {
  taskName: string;
  taskId: string;
  recordId: string;
  result: string; // success | failed | stopped
  synced: number;
  skipped: number;
  failed: number;
  durationMs: number;
}

export interface FinishedNotificationSpec {
  id: number;
  title: string;
  text: string;
  additionalText: string;
  retry: boolean;
  recordId: string;
  taskId: string;
}

function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 0;
  if (value < 0) return 0;
  if (value > 100) return 100;
  return Math.round(value);
}

function shorten(text: string, max: number): string {
  if (text.length <= max) return text;
  return text.slice(0, max - 1) + '…';
}

export function progressEtaText(snap: RunSnapshot): string {
  if (snap.etaSeconds <= 0 || snap.etaAt <= 0) return '预计完成 估算中';
  return '预计完成 ' + formatClock(snap.etaAt + snap.etaSeconds * 1000);
}

// 进度通知内容：任务名（标题）、百分比、已完成/总数、当前文件、预计完成。
export function buildProgressNotification(snap: RunSnapshot): ProgressNotificationSpec {
  const percent = clampPercent(snap.percent);
  const parts: string[] = [];
  parts.push(`${percent}%`);
  if (snap.total > 0) parts.push(`已完成 ${snap.processed}/${snap.total}`);
  if (snap.currentFile.length > 0) parts.push(`当前：${shorten(snap.currentFile, 30)}`);
  else if (snap.phase === 'scanning' || snap.phase === 'refreshing') parts.push(`扫描中 ${snap.scannedFiles} 个文件`);
  else if (snap.phase === 'dispatching') parts.push(`下发中 ${snap.dispatchDone + snap.dispatchFailed}/${snap.dispatchTotal}`);
  if (snap.paused) parts.push('已暂停');
  // 第十八轮：速度与详情页共用一个 snapshot.speedAvg / speedNow 口径（同一采样器产出）。
  if (snap.speedAvg > 0 || snap.speedNow > 0) {
    const speedParts: string[] = [];
    if (snap.speedAvg > 0) speedParts.push(`平均 ${formatSpeed(snap.speedAvg)}`);
    if (snap.speedNow > 0) speedParts.push(`瞬时 ${formatSpeed(snap.speedNow)}`);
    if (speedParts.length > 0) parts.push(speedParts.join(' '));
  }
  parts.push(progressEtaText(snap));
  const taskName = snap.taskName.length > 0 ? snap.taskName : '同步任务';
  return {
    id: PROGRESS_NOTIFICATION_ID,
    taskId: snap.taskId,
    title: `Moli List · ${taskName}`,
    text: parts.join(' · '),
    additionalText: snap.paused ? '已暂停（点按查看详情）' : '点按查看详情',
    percent: percent,
    fileName: snap.currentFile.length > 0 ? snap.currentFile : taskName,
    paused: snap.paused
  };
}

// 防刷屏指纹：只包含用户真正关心的进度字段；不含 snapshotAt / speedNow（每秒抖动会造成刷屏）。
export function progressNotificationKey(snap: RunSnapshot): string {
  let etaKey = 'eta-unknown';
  if (snap.etaSeconds > 0 && snap.etaAt > 0) etaKey = formatClock(snap.etaAt + snap.etaSeconds * 1000).slice(0, 5);
  return [
    snap.taskId, snap.phase, clampPercent(snap.percent), snap.processed, snap.total,
    snap.currentFile, snap.paused ? '1' : '0', snap.pauseState, etaKey,
    snap.dispatchDone, snap.dispatchFailed, snap.dispatchTotal
  ].join('|');
}

// 同一条通知（同一 id）更新：内容没变 → 不发；内容变了但离上次发布太近 → 先等下一次；
// 关键状态变化（阶段 / 暂停）可以 force 绕过间隔。
export function shouldPublishProgress(memory: ProgressNotifyMemory | null, snap: RunSnapshot,
  nowMs: number, minIntervalMs: number = PROGRESS_NOTIFY_MIN_INTERVAL_MS, force: boolean = false): boolean {
  if (!snap.active) return false;
  const key = progressNotificationKey(snap);
  if (memory !== null && memory.key === key) return false;
  if (!force && memory !== null && nowMs - memory.at < minIntervalMs) return false;
  return true;
}

export function summaryFromRecord(record: RunRecord): FinishedSummary {
  return {
    taskName: record.taskName, taskId: record.taskId, recordId: record.id, result: record.result,
    synced: record.synced, skipped: record.skipped, failed: record.failed, durationMs: record.durationMs
  };
}

// App 被杀后服务器继续传；重开 App 时从服务器快照补发结果通知（没有 record，用快照数字）。
export function summaryFromSnapshot(snap: RunSnapshot): FinishedSummary {
  return {
    taskName: snap.taskName, taskId: snap.taskId, recordId: '', result: snap.result,
    synced: snap.synced, skipped: snap.skipped, failed: snap.failed, durationMs: 0
  };
}

export function buildFinishedNotification(s: FinishedSummary): FinishedNotificationSpec {
  const failed = s.result !== 'success';
  const title = failed ? (s.result === 'stopped' ? '同步已停止' : '同步有失败项') : '同步完成';
  const parts: string[] = [];
  parts.push(`「${s.taskName}」`);
  parts.push(`成功 ${s.synced}`);
  parts.push(`跳过 ${s.skipped}`);
  parts.push(`失败 ${s.failed}`);
  if (s.durationMs > 0) parts.push(`用时 ${Math.round(s.durationMs / 1000)} 秒`);
  const retry = failed && s.failed > 0;
  return {
    id: DONE_NOTIFICATION_ID,
    title: title,
    text: parts.join(' · '),
    additionalText: retry ? '点击重试失败项' : '点击查看本次执行详情',
    retry: retry,
    recordId: s.recordId,
    taskId: s.taskId
  };
}

export function shouldPublishFinished(settings: GlobalSettings, result: string): boolean {
  if (result === 'success') return settings.notifyComplete !== false;
  return settings.notifyFail !== false;
}

// 通知权限：未授权且没问过 → request（首次运行弹一次）；问过仍被拒 → hint（App 内提示去设置，不再弹）。
export function decideNotificationPermission(enabled: boolean, asked: boolean, anyNotifyOn: boolean): string {
  if (!anyNotifyOn) return 'skip';
  if (enabled) return 'granted';
  if (!asked) return 'request';
  return 'hint';
}

export function isNotificationDeniedCode(code: number): boolean {
  return code === 1600004;
}

export function afterPermissionRequest(ok: boolean): string {
  return ok ? 'granted' : 'denied';
}

export function notificationActionNeedsConfirm(action: string): boolean {
  return action === NOTIFY_ACTION_PAUSE || action === NOTIFY_ACTION_STOP;
}

// 通知里的暂停/停止必须与 App 内二次确认的文案与语义完全一致（App 内和 Index 共用这些常量）。
export const PAUSE_CONFIRM_TITLE: string = '暂停？会取消服务器上未完成的复制任务';
export const PAUSE_CONFIRM_MESSAGE: string =
  '暂停 = 取消 OpenList 服务器上未完成（等待中/进行中）的复制任务，已完成的文件保留。\n继续 = 重新强制刷新源/目标目录、比对后，把剩余文件再次一次性下发给服务器。';
export const PAUSE_CONFIRM_NEGATIVE: string = '不暂停';
export const PAUSE_CONFIRM_POSITIVE: string = '暂停并取消未完成服务器任务';
export const STOP_CONFIRM_TITLE: string = '停止执行？会取消服务器上未完成的任务';
export const STOP_CONFIRM_MESSAGE: string =
  '停止 = 取消 OpenList 服务器上所有未完成（等待中/进行中）的复制任务，并结束本次运行（已完成的文件会保留）。\n停止后不会自动继续；之后可在详情页点「再次运行」重新扫描比对。';
export const STOP_CONFIRM_NEGATIVE: string = '继续同步';
export const STOP_CONFIRM_POSITIVE: string = '停止并取消服务器任务';

export const NOTIFY_PERMISSION_HINT: string = '通知权限已关闭：同步进度不会显示在通知栏。去设置开启通知后才会恢复。';

// ---- 第十七轮：通知发布可观测（失败不再被静默吞掉） ----

export interface NotifyPublishResult {
  at: number;
  ok: boolean;
  kind: string; // 'progress' | 'finished' | 'permission'
  code: number;
  reason: string;
}

// publish / requestEnableNotification 的错误码 → 中文原因（日志与设置页可见）。
export function describeNotifyError(code: number): string {
  if (code === 0) return '成功';
  if (code === 1600004) return '通知未授权（1600004）';
  if (code === 1600005) return '通知渠道被关闭（1600005）';
  if (code === 1600009) return '发送过于频繁（1600009）';
  if (code === 1600014) return '没有通知权限（1600014）';
  if (code === 1600020) return '应用在权限管控名单内，禁止发布通知（1600020）';
  if (code === 1600001) return '通知服务内部错误（1600001）';
  if (code === 401) return '通知参数错误（401）';
  return `发布失败（${code}）`;
}

// ---- 第十八轮：通知授权三态（已授权 / 未授权 / 已拒绝）+ 首开主动请求 ----
//
// 系统只给一个布尔值 isNotificationEnabled；「未授权」和「已拒绝」要靠「有没有问过」区分：
//   enabled=true                → 'granted' 已授权
//   enabled=false 且还没问过     → 'unasked' 未授权
//   enabled=false 且问过了(被拒) → 'denied'  已拒绝
// 旧版「未授权（未知）」的自相矛盾文案已删除：未知 = 还没问过 = 未授权。
export function resolveNotificationPermissionState(enabled: boolean, asked: boolean): string {
  if (enabled) return 'granted';
  return asked ? 'denied' : 'unasked';
}

// 设置页「通知权限状态」文案（三态 + 等待授权）。
export function permissionStateLabel(state: string): string {
  if (state === 'granted') return '已授权';
  if (state === 'denied') return '已拒绝';
  if (state === 'asking') return '等待用户授权';
  return '未授权';
}

// 第一次打开 App（及升级后首次）、且通知未授权 → 主动弹系统授权请求（像其他软件首开那样）。
// 已授权不打扰；同一版本已经主动请求过 → 不再每次启动都弹（可在设置页点「开启通知授权」再次拉起）。
export function shouldRequestNotificationOnLaunch(enabled: boolean, currentVersion: string,
  lastPromptVersion: string): boolean {
  if (enabled) return false;
  if (currentVersion.length === 0) return false;
  return lastPromptVersion !== currentVersion;
}

// 设置页「开启通知授权」按钮：没有授权（未授权 / 已拒绝）时都能再次主动拉起系统授权框。
export function shouldShowNotificationGrantButton(state: string): boolean {
  return state !== 'granted' && state !== 'asking';
}

// 被（永久）拒绝：不再自动弹窗，只给「去系统设置开启」入口。
export function isNotificationPermanentlyDenied(state: string): boolean {
  return state === 'denied';
}

// 设置页「最近一次通知发布结果」文案：成功或失败原因 + 时间。
export function notifyResultText(rec: NotifyPublishResult | null): string {
  if (rec === null) return '最近一次通知发布：暂无记录';
  const when = formatClock(rec.at);
  if (rec.ok) return `最近一次通知发布：成功 · ${when}`;
  return `最近一次通知发布：失败 · ${rec.reason} · ${when}`;
}

// 权限被拒 / 未授权时不再反复尝试 publish（必然 1600004），把原因留在设置页。
export function permissionBlocksPublish(state: string): boolean {
  return state === 'denied';
}

// 重开/回前台补发判定：有进行中任务且系统里没有同 id 的进度通知 → 立刻补发。
export function shouldRepublishProgressOnForeground(activeNotificationExists: boolean, hasActiveTask: boolean): boolean {
  if (!hasActiveTask) return false;
  return !activeNotificationExists;
}

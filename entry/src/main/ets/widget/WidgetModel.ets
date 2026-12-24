// Pure display model for the desktop service card (Form).
// Round 12: the card is a small dashboard —
//   left  big block = the task that is currently in progress (read-only detail on tap)
//   right small list = one compact row per sync task (name + status dot + run button)
// No ArkUI / FormKit imports here so the TS unit tests can load this file directly.

export interface WidgetBinding {
  formId: string;
  taskId: string;    // legacy from rounds 2-11; the round 12 card shows every task
  behavior: string;  // legacy from rounds 2-11
  dimension: string; // '2*2' | '2*4'
}

export interface WidgetTaskInput {
  taskId: string;
  name: string;
  enabled: boolean;
  lastRunAt: number;
  lastRunResult: string;
}

// Server-reconciled progress persisted by the App after it queried OpenList
// (undone/done). The card never polls the server itself — it only shows the
// latest numbers the App wrote, plus the timestamp of that query.
export interface WidgetProgressInput {
  taskId: string;
  inProgress: boolean;
  percent: number;
  synced: number;
  total: number;
  currentFile: string;
  // 第十五轮：etaAt 是 ETA 的「计算时刻」(epoch ms)，必须配 etaSeconds（本次预计还需秒数）
  // 才有意义：本次预计完成 = etaAt + etaSeconds * 1000（与 App 详情 etaClock 完全同口径）。
  // 单独一个 etaAt 不能当「预计完成时刻」用（上一版就是这么错把计算时刻当完成时刻的）。
  etaAt: number;      // ETA 计算时刻（epoch ms）；0 = 无
  etaSeconds?: number; // 本次预计还需（秒）；<=0 或缺失 = 估算中
  snapshotAt: number; // when the server query happened (0 = never)
}

export interface WidgetLiveView {
  taskId: string;
  phase: string; // refreshing | scanning | comparing | dispatching | copying | retrying | paused
  percent: number;
  currentFile: string;
  paused: boolean;
  updatedAt: number;
  synced?: number;
  total?: number;
  etaAt?: number;      // ETA 计算时刻（epoch ms）
  etaSeconds?: number; // 第十五轮：本次预计还需（秒）；<=0 / 缺失 = 估算中
}

// One small row in the right-hand task list.
export interface WidgetTaskRow {
  taskId: string;
  name: string;
  stateKey: string; // live | paused | failed | stopped | disabled | idle
  stateText: string;
  percentText: string;
  inProgress: boolean;
  enabled: boolean;
}

// Round 13: state of the card's bottom-right manual refresh button.
//   idle       = can tap; refreshText 刷新
//   refreshing = request in flight; button disabled + 刷新中…（防连点）
//   success    = last query updated N task entries; notice 「已更新 N 条」
//   failed     = last query failed; old progress kept, notice 「更新失败·连不上/登录失效/无任务 HH:MM」
export interface WidgetRefreshInput {
  state: string;     // idle | refreshing | success | failed
  startedAt: number; // when the in-flight query began (ms)
  finishedAt: number;
  reason?: string;   // '' | network(连不上) | auth(登录失效) | no_task(无任务) | unknown
  count?: number;    // success: how many task progress entries were written
}

// A 「refreshing」 flag older than this is treated as stale (e.g. process was
// killed mid-request) so the button can never stay disabled forever.
export const CARD_REFRESH_STALE_MS: number = 20000;

export function idleRefreshState(): WidgetRefreshInput {
  return { state: 'idle', startedAt: 0, finishedAt: 0 };
}

// True while a query is genuinely in flight → the next tap must be ignored
// (the card also disables its button via refreshDisabled).
export function cardRefreshShouldSkip(state: WidgetRefreshInput | null, now: number): boolean {
  if (state === null || state.state !== 'refreshing') return false;
  if (!Number.isFinite(state.startedAt) || state.startedAt <= 0) return false;
  const age = now - state.startedAt;
  return age >= 0 && age < CARD_REFRESH_STALE_MS;
}

// 第十四轮：失败原因分类文案（连不上 / 登录失效 / 无任务）。空 = 不写原因。
export function refreshReasonLabel(reason: string): string {
  if (reason === 'network') return '连不上';
  if (reason === 'auth') return '登录失效';
  if (reason === 'no_task') return '无任务';
  return '';
}

// 「更新失败 HH:mm」/「更新失败·连不上 HH:mm」— an honest failure stamp; the old data is left untouched.
export function refreshFailText(finishedAt: number, reason: string = ''): string {
  const clock = formatClock(finishedAt);
  const label = refreshReasonLabel(reason);
  let out = '更新失败';
  if (label.length > 0) out += '·' + label;
  if (clock.length > 0) out += ' ' + clock;
  return out;
}

export interface WidgetCardInput {
  dimension: string;
  tasks: WidgetTaskInput[];
  progress: WidgetProgressInput[];
  live: WidgetLiveView | null;
  now: number;
  refresh?: WidgetRefreshInput | null;
}

// Flat string fields: FormBindingData only carries simple key/value pairs and the
// card page reads them with @LocalStorageProp('fieldName').
export class WidgetCardData {
  dimension: string = '2*2';
  updatedAt: string = '0';
  updatedText: string = '未更新';
  // ---- left big block: current in-progress task (or idle + last result) ----
  leftStateKey: string = 'empty'; // empty | idle | live | paused
  leftTaskId: string = '';
  leftTitle: string = '空闲';
  leftStateText: string = '空闲';
  leftPercent: string = '0';
  leftCountText: string = '';
  leftFileText: string = '';
  leftEtaText: string = '';
  leftEtaShortText: string = '';
  leftResultText: string = '';
  leftHintText: string = '点按查看任务 · 只读';
  // ---- right small list: every sync task (serialised JSON array) ----
  taskCount: string = '0';
  taskRowsJson: string = '[]';
  moreText: string = '';
  // ---- round 13: bottom-right manual refresh (message event → FormExtensionAbility) ----
  refreshState: string = 'idle'; // idle | refreshing | failed
  refreshText: string = '刷新';
  refreshDisabled: string = '0'; // '1' while the query is in flight
  refreshNoticeText: string = ''; // 正在更新… / 更新失败 HH:mm
}

function pad2(value: number): string {
  return value < 10 ? '0' + value : `${value}`;
}

// '1'|'2'|'3' are FormDimension enum values (1x2, 2x2, 2x4); the desktop may also
// hand over the literal "2*2"/"2*4" string. The wide "4x2" is called "2*4" here.
export function dimensionFromParam(raw: string): string {
  if (raw === '1' || raw === '1*2' || raw === 'Dimension_1_2') return '1*2';
  if (raw === '3' || raw === '2*4' || raw === '4*2' || raw === 'Dimension_2_4') return '2*4';
  return '2*2';
}

// The card only declares 2x2 and 2x4 (wide). Anything else falls back to 2x2.
export function normalizeDimension(raw: string): string {
  return dimensionFromParam(raw) === '2*4' ? '2*4' : '2*2';
}

// How many task rows fit on one card without overflowing (the rest becomes "还有 N 个任务").
export function cardRowLimit(dimension: string): number {
  return normalizeDimension(dimension) === '2*4' ? 5 : 3;
}

export function formatCardTime(ts: number): string {
  if (!Number.isFinite(ts) || ts <= 0) return '未运行';
  const d = new Date(ts);
  return `${d.getMonth() + 1}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export function formatClock(ts: number): string {
  if (!Number.isFinite(ts) || ts <= 0) return '';
  const d = new Date(ts);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

export function widgetResultLabel(result: string): string {
  if (result === 'success') return '成功';
  if (result === 'failed') return '失败';
  if (result === 'stopped') return '已停止';
  return '未运行';
}

export function isLivePhase(phase: string): boolean {
  return phase === 'refreshing' || phase === 'scanning' || phase === 'comparing' || phase === 'dispatching'
    || phase === 'copying' || phase === 'retrying' || phase === 'paused';
}

export function liveStateText(phase: string, percent: number): string {
  if (phase === 'refreshing') return '正在刷新目录…';
  if (phase === 'scanning') return '正在扫描…';
  if (phase === 'comparing') return '正在比对…';
  if (phase === 'dispatching') return `一次性下发中 ${percent}%`;
  if (phase === 'retrying') return `重试中 ${percent}%`;
  if (phase === 'paused') return `已暂停 ${percent}%`;
  return `同步中 ${percent}%`;
}

// Short label for the left block (the big percent is shown separately).
export function liveStateShort(phase: string): string {
  if (phase === 'refreshing') return '正在刷新目录…';
  if (phase === 'scanning') return '正在扫描…';
  if (phase === 'comparing') return '正在比对…';
  if (phase === 'dispatching') return '一次性下发中';
  if (phase === 'retrying') return '重试中';
  if (phase === 'paused') return '已暂停';
  return '同步中';
}

export function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 0;
  const rounded = Math.round(value);
  if (rounded < 0) return 0;
  if (rounded > 100) return 100;
  return rounded;
}

// 第十五轮：本次预计完成的时刻 = ETA 计算时刻 + 本次预计还需（与 ProgressPage.etaClock 同口径）。
// 算不出（没有 etaAt、etaSeconds 缺失/<=0、或 etaSeconds 是 ETA_UNKNOWN=-1）→ 0。
export function cardEtaCompleteAt(etaAt: number, etaSeconds: number): number {
  if (!Number.isFinite(etaAt) || etaAt <= 0) return 0;
  if (!Number.isFinite(etaSeconds) || etaSeconds <= 0) return 0;
  return etaAt + etaSeconds * 1000;
}

// 「本次预计完成 HH:MM」——同 App 详情「本次预计完成」口径（etaAt + etaSeconds）。
// 算不出就如实写「估算中」；不再用「即将完成」冒充（旧版把 ETA 计算时刻当完成时刻，
// 因而只要时间一过就永远显示「即将完成」，与实际进度不符）。
export function cardEtaText(etaAt: number, etaSeconds: number): string {
  const at = cardEtaCompleteAt(etaAt, etaSeconds);
  if (at <= 0) return '本次预计完成 估算中';
  return `本次预计完成 ${formatClock(at)}`;
}

// 2x2 左栏只有约 63vp 宽：同一口径的短文案（预计 HH:MM / 预计 估算中）。
export function cardEtaShortText(etaAt: number, etaSeconds: number): string {
  const at = cardEtaCompleteAt(etaAt, etaSeconds);
  if (at <= 0) return '预计 估算中';
  return `预计 ${formatClock(at)}`;
}

function progressFor(progress: WidgetProgressInput[], taskId: string): WidgetProgressInput | null {
  for (const p of progress) {
    if (p.taskId === taskId) return p;
  }
  return null;
}

// 第十四轮：本机「实时快照」比服务器对账进度旧时（例如 App 被杀后遗留的旧 live）不再让它挡住刷新，
// 以较新的服务器对账进度为准。
function liveFor(live: WidgetLiveView | null, taskId: string,
  progress: WidgetProgressInput | null = null): WidgetLiveView | null {
  if (live === null) return null;
  if (live.taskId !== taskId) return null;
  if (!isLivePhase(live.phase)) return null;
  if (progress !== null && progress.snapshotAt > live.updatedAt) return null;
  return live;
}

function buildTaskRow(task: WidgetTaskInput, progress: WidgetProgressInput[],
  live: WidgetLiveView | null): WidgetTaskRow {
  const row: WidgetTaskRow = {
    taskId: task.taskId, name: task.name.length > 0 ? task.name : '未命名任务',
    stateKey: 'idle', stateText: '空闲', percentText: '', inProgress: false, enabled: task.enabled
  };
  const pr = progressFor(progress, task.taskId);
  const lp = liveFor(live, task.taskId, pr);
  if (lp !== null) {
    row.inProgress = true;
    row.percentText = `${clampPercent(lp.percent)}%`;
    if (lp.phase === 'paused' || lp.paused === true) {
      row.stateKey = 'paused'; row.stateText = '已暂停';
    } else {
      row.stateKey = 'live'; row.stateText = '执行中';
    }
    return row;
  }
  if (pr !== null && pr.inProgress === true) {
    row.inProgress = true;
    row.stateKey = 'live';
    row.stateText = '执行中';
    row.percentText = `${clampPercent(pr.percent)}%`;
    return row;
  }
  if (!task.enabled) { row.stateKey = 'disabled'; row.stateText = '已停用'; return row; }
  if (task.lastRunResult === 'failed') { row.stateKey = 'failed'; row.stateText = '上次失败'; return row; }
  if (task.lastRunResult === 'stopped') { row.stateKey = 'stopped'; row.stateText = '上次已停止'; return row; }
  return row;
}

export function buildTaskRows(tasks: WidgetTaskInput[], progress: WidgetProgressInput[],
  live: WidgetLiveView | null): WidgetTaskRow[] {
  const rows: WidgetTaskRow[] = [];
  for (const task of tasks) rows.push(buildTaskRow(task, progress, live));
  return rows;
}

export function upsertProgressEntry(list: WidgetProgressInput[], entry: WidgetProgressInput): WidgetProgressInput[] {
  const out: WidgetProgressInput[] = [];
  let replaced = false;
  for (const item of list) {
    if (item.taskId === entry.taskId) { out.push(entry); replaced = true; }
    else out.push(item);
  }
  if (!replaced) out.push(entry);
  return out;
}

export function clearProgressEntry(list: WidgetProgressInput[], taskId: string): WidgetProgressInput[] {
  return list.filter((item: WidgetProgressInput): boolean => item.taskId !== taskId);
}

export function buildWidgetCard(input: WidgetCardInput): WidgetCardData {
  const data = new WidgetCardData();
  data.dimension = normalizeDimension(input.dimension);
  const refresh: WidgetRefreshInput | null = input.refresh !== undefined && input.refresh !== null ? input.refresh : null;
  if (refresh !== null && refresh.state === 'refreshing') {
    data.refreshState = 'refreshing';
    data.refreshText = '刷新中…';
    data.refreshDisabled = '1';
    data.refreshNoticeText = '正在更新…';
  } else if (refresh !== null && refresh.state === 'failed') {
    data.refreshState = 'failed';
    data.refreshText = '刷新';
    data.refreshDisabled = '0';
    const reason = refresh.reason !== undefined ? refresh.reason : '';
    data.refreshNoticeText = refreshFailText(refresh.finishedAt, reason);
  } else if (refresh !== null && refresh.state === 'success') {
    data.refreshState = 'success';
    data.refreshText = '刷新';
    data.refreshDisabled = '0';
    const count = refresh.count !== undefined ? refresh.count : 0;
    data.refreshNoticeText = count > 0 ? `已更新 ${count} 条` : '已更新';
  } else {
    data.refreshState = 'idle';
    data.refreshText = '刷新';
    data.refreshDisabled = '0';
    data.refreshNoticeText = '';
  }
  const tasks: WidgetTaskInput[] = input.tasks;
  const compactCard = normalizeDimension(input.dimension) === '2*2';
  const progress: WidgetProgressInput[] = input.progress;
  const live: WidgetLiveView | null = input.live;
  const rows = buildTaskRows(tasks, progress, live);
  data.taskCount = `${rows.length}`;
  data.taskRowsJson = JSON.stringify(rows);
  const limit = cardRowLimit(input.dimension);
  data.moreText = rows.length > limit ? `还有 ${rows.length - limit} 个任务` : '';

  // 更新时间 = 最近一次服务器查询时刻（或本机实时快照时刻）。
  let updated = 0;
  for (const p of progress) {
    if (Number.isFinite(p.snapshotAt) && p.snapshotAt > updated) updated = p.snapshotAt;
  }
  if (live !== null && Number.isFinite(live.updatedAt) && live.updatedAt > updated) updated = live.updatedAt;
  data.updatedAt = updated > 0 ? `${updated}` : '0';
  data.updatedText = updated > 0 ? `${formatClock(updated)} 更新` : '未更新';

  // 左侧：当前进行中的任务（本机实时快照优先于服务器摘要）。
  let activeTask: WidgetTaskInput | null = null;
  for (const row of rows) {
    if (!row.inProgress) continue;
    for (const t of tasks) {
      if (t.taskId === row.taskId) activeTask = t;
    }
    break;
  }

  if (activeTask === null) {
    data.leftStateKey = 'idle';
    data.leftTaskId = '';
    data.leftStateText = '空闲';
    data.leftTitle = tasks.length === 0 ? '还没有同步任务' : '空闲';
    data.leftPercent = '0';
    if (tasks.length === 0) {
      data.leftResultText = '到 App 新建同步任务';
      data.leftHintText = compactCard ? '点按打开 App' : '点按打开 App · 只读';
      return data;
    }
    let latest: WidgetTaskInput | null = null;
    for (const t of tasks) {
      if (latest === null || t.lastRunAt > latest.lastRunAt) latest = t;
    }
    if (latest !== null && latest.lastRunAt > 0) {
      data.leftResultText = `上次 ${widgetResultLabel(latest.lastRunResult)} · ${formatCardTime(latest.lastRunAt)}`;
    } else {
      data.leftResultText = '还没有运行记录';
    }
    data.leftHintText = compactCard ? '点按查看·只读' : '点按查看任务 · 只读';
    return data;
  }

  const activeProgress = progressFor(progress, activeTask.taskId);
  const activeLive = liveFor(live, activeTask.taskId, activeProgress);
  const paused = activeLive !== null && (activeLive.phase === 'paused' || activeLive.paused === true);
  let percent = 0;
  let synced = 0;
  let total = 0;
  let currentFile = '';
  let etaAt = 0;
  let etaSeconds = -1;
  if (activeLive !== null) {
    percent = clampPercent(activeLive.percent);
    synced = Number.isFinite(activeLive.synced) ? (activeLive.synced as number) : 0;
    total = Number.isFinite(activeLive.total) ? (activeLive.total as number) : 0;
    currentFile = activeLive.currentFile;
    etaAt = Number.isFinite(activeLive.etaAt) ? (activeLive.etaAt as number) : 0;
    etaSeconds = (typeof activeLive.etaSeconds === 'number' && Number.isFinite(activeLive.etaSeconds))
      ? activeLive.etaSeconds : -1;
  } else if (activeProgress !== null) {
    percent = clampPercent(activeProgress.percent);
    synced = activeProgress.synced;
    total = activeProgress.total;
    currentFile = activeProgress.currentFile;
    etaAt = activeProgress.etaAt;
    etaSeconds = (typeof activeProgress.etaSeconds === 'number' && Number.isFinite(activeProgress.etaSeconds))
      ? activeProgress.etaSeconds : -1;
  }
  data.leftTaskId = activeTask.taskId;
  data.leftTitle = activeTask.name.length > 0 ? activeTask.name : '未命名任务';
  data.leftStateKey = paused ? 'paused' : 'live';
  data.leftStateText = paused ? '已暂停'
    : (activeLive !== null ? liveStateShort(activeLive.phase) : '服务器端同步中');
  data.leftPercent = `${percent}`;
  data.leftCountText = `${synced}/${total}`;
  data.leftFileText = currentFile.length > 0 ? currentFile : '—';
  data.leftEtaText = paused ? '已暂停 · 点按查看详情' : cardEtaText(etaAt, etaSeconds);
  data.leftEtaShortText = paused ? '已暂停' : cardEtaShortText(etaAt, etaSeconds);
  data.leftHintText = compactCard ? '点按查看·只读' : '点按查看进度 · 只读';
  return data;
}

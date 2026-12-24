// 第七轮：监控型架构 —— 从 OpenList 的 undone / done 复制任务列表重建作业进度。
//
// 本软件本质是监控/遥控器：真正复制数据的是 OpenList 服务器。
// 所以再次打开 App、进入作业详情、下拉刷新时，都主动向服务器查询任务并重建详情：
//   - 先按本地保存的服务器任务 ID（ServerTaskBinding.tid）匹配；
//   - 本地记录被删 / 重装数据没了时，凭同步任务的源/目标路径在服务器任务列表里找回；
//   - 都找不到时如实标记 serverMissing（「服务器无此任务」），不假装从未运行、不归零。
// 纯逻辑（不依赖 ArkUI / 网络），可在 Node 单元测试里直接跑。

import { TaskInfo, describeTaskStatus } from '../api/OpenListTypes';
import { SyncTask, RunItem, RunSnapshot, ServerTaskBinding, ServerTaskView, ActiveRunState, RunScope, emptySnapshot, cloneSnapshot } from '../model/Models';
import { normalizeDirPath, baseName } from './SyncPlanner';
import { SpeedEstimator, ETA_UNKNOWN, remainingBytesOf } from './SpeedEstimator';

export interface ParsedCopyName {
  srcPath: string;
  dstPath: string;
}

// OpenList 复制任务名（AList/OpenList 源码 copy_move.go）：
//   copy [Local](/src/a.mp4) to [Local](/dst)
// 也容忍旧版/简化形态： "copy /src/a.mp4 to /dst"。
export function parseCopyTaskName(name: string): ParsedCopyName | null {
  const text = name.trim();
  if (text.length === 0) return null;
  const bracket = /^copy\s+\[[^\]]*\]\s*\((.+?)\)\s+to\s+\[[^\]]*\]\s*\((.+?)\)\s*$/i.exec(text);
  if (bracket !== null && bracket.length >= 3) {
    const parsed: ParsedCopyName = {
      srcPath: normalizeDirPath(bracket[1]), dstPath: normalizeDirPath(bracket[2])
    };
    return parsed;
  }
  const plain = /^copy\s+(.+?)\s+to\s+(.+)$/i.exec(text);
  if (plain !== null && plain.length >= 3) {
    const parsed: ParsedCopyName = {
      srcPath: normalizeDirPath(plain[1]), dstPath: normalizeDirPath(plain[2])
    };
    return parsed;
  }
  return null;
}

// 任务名里的源文件路径相对本同步任务的源根：必须落在 sourcePath 下，目标目录必须落在 targetPath 下。
// 返回相对路径；不匹配返回 ''。
export function relPathForTask(task: SyncTask, srcPath: string, dstPath: string): string {
  const src = normalizeDirPath(srcPath);
  const dst = normalizeDirPath(dstPath);
  const sroot = normalizeDirPath(task.sourcePath);
  const troot = normalizeDirPath(task.targetPath);
  if (src === sroot) return '';
  const sPrefix = sroot === '/' ? '/' : sroot + '/';
  if (src.indexOf(sPrefix) !== 0) return '';
  const tPrefix = troot === '/' ? '/' : troot + '/';
  if (dst !== troot && dst.indexOf(tPrefix) !== 0) return '';
  let rel = src.substring(sPrefix.length);
  if (sroot === '/' && rel.length > 0 && rel.charAt(0) === '/') rel = rel.substring(1);
  return rel;
}

export interface ServerTaskMatch {
  info: TaskInfo;
  relPath: string;
  size: number;
  by: string; // 'id' | 'path'
  srcPath: string;
  dstPath: string;
}

function dedupeTasks(undone: TaskInfo[], done: TaskInfo[]): TaskInfo[] {
  const map = new Map<string, TaskInfo>();
  for (const t of undone) if (t.id.length > 0) map.set(t.id, t);
  for (const t of done) if (t.id.length > 0) map.set(t.id, t);
  const out: TaskInfo[] = [];
  for (const t of Array.from(map.values())) out.push(t);
  return out;
}

// 先按本地保存的服务器任务 ID 匹配；剩下的再按任务名里的源/目标路径找回。
export function matchServerTasks(task: SyncTask, refs: ServerTaskBinding[],
  undone: TaskInfo[], done: TaskInfo[]): ServerTaskMatch[] {
  const all = dedupeTasks(undone, done);
  const byId = new Map<string, TaskInfo>();
  for (const t of all) byId.set(t.id, t);
  const used = new Set<string>();
  const out: ServerTaskMatch[] = [];
  for (const ref of refs) {
    if (ref.taskId !== task.id) continue;
    const info = byId.get(ref.tid);
    if (info === undefined || used.has(info.id)) continue;
    used.add(info.id);
    out.push({ info: info, relPath: ref.relPath, size: ref.size, by: 'id',
      srcPath: ref.srcPath, dstPath: ref.dstPath });
  }
  for (const info of all) {
    if (used.has(info.id)) continue;
    const parsed = parseCopyTaskName(info.name);
    if (parsed === null) continue;
    const rel = relPathForTask(task, parsed.srcPath, parsed.dstPath);
    if (rel.length === 0) continue;
    used.add(info.id);
    out.push({ info: info, relPath: rel, size: info.totalBytes, by: 'path',
      srcPath: parsed.srcPath, dstPath: parsed.dstPath });
  }
  return out;
}

function clampProgress(value: number): number {
  if (!Number.isFinite(value)) return 0;
  if (value < 0) return 0;
  if (value > 100) return 100;
  return value;
}

function itemFromInfo(relPath: string, fallbackSize: number, info: TaskInfo): RunItem {
  const state = info.state;
  let status = 'waiting';
  let progress = 0;
  let reason = '等待服务器执行';
  if (state === 'succeeded') {
    status = 'synced'; progress = 100; reason = '';
  } else if (state === 'errored') {
    status = 'failed'; progress = clampProgress(info.progress);
    reason = info.error.length > 0 ? info.error : '服务器复制任务失败';
  } else if (state === 'canceled') {
    status = 'canceled'; progress = clampProgress(info.progress); reason = '服务器端任务已取消';
  } else if (state === 'canceling') {
    status = 'copying'; progress = clampProgress(info.progress); reason = '正在取消（服务器端处理中）';
  } else if (state === 'running') {
    status = 'copying'; progress = clampProgress(info.progress);
    reason = describeTaskStatus(info.status);
  } else {
    status = 'waiting'; progress = 0; reason = '等待服务器执行';
  }
  const item: RunItem = {
    relPath: relPath, size: info.totalBytes > 0 ? info.totalBytes : fallbackSize,
    status: status, reason: reason, progress: progress, overwrite: false
  };
  return item;
}

function recount(snap: RunSnapshot): void {
  let synced = 0; let skipped = 0; let failed = 0; let partial = 0;
  let totalBytes = 0; let doneBytes = 0; let current: RunItem | undefined = undefined;
  for (const item of snap.items) {
    if (item.status === 'synced') { synced++; doneBytes += item.size; }
    else if (item.status === 'skipped') { skipped++; }
    else if (item.status === 'failed' || item.status === 'canceled') { failed++; }
    else if (item.status === 'copying') {
      partial += clampProgress(item.progress) / 100;
      doneBytes += item.size * clampProgress(item.progress) / 100;
      if (current === undefined) current = item;
    }
    if (item.status !== 'skipped') totalBytes += item.size;
  }
  snap.synced = synced;
  snap.skipped = skipped;
  snap.failed = failed;
  snap.total = snap.items.length;
  snap.processed = synced + skipped + failed;
  snap.percent = snap.total > 0 ? Math.round(((synced + skipped + failed + partial) / snap.total) * 100) : 0;
  if (snap.percent > 100) snap.percent = 100;
  snap.totalBytes = totalBytes;
  snap.syncedBytes = Math.round(doneBytes);
  snap.remainingBytes = remainingBytesOf(snap.items);
  if (current !== undefined) {
    snap.currentFile = baseName(current.relPath);
    snap.currentPath = current.relPath;
    snap.currentSize = current.size;
    snap.currentProgress = clampProgress(current.progress);
  } else {
    snap.currentFile = ''; snap.currentPath = ''; snap.currentSize = 0; snap.currentProgress = 0;
  }
}

export interface ServerProgressResult {
  snapshot: RunSnapshot;
  found: boolean;
  byTid: number;
  byPath: number;
  missingTids: string[];
  discovered: ServerTaskBinding[];
}

function earliestStart(task: SyncTask, matches: ServerTaskMatch[], placeholder: RunSnapshot | null): number {
  let start = task.lastRunAt > 0 ? task.lastRunAt : 0;
  if (start <= 0 && placeholder !== null && placeholder.startedAt > 0) start = placeholder.startedAt;
  if (start <= 0) {
    for (const m of matches) {
      const t = Date.parse(m.info.startTime);
      if (!Number.isNaN(t) && t > 0 && (start <= 0 || t < start)) start = t;
    }
  }
  return start;
}

function missingSnapshotResult(task: SyncTask, missingTids: string[], placeholder: RunSnapshot | null,
  now: number): ServerProgressResult {
  const snap = placeholder !== null ? cloneSnapshot(placeholder) : emptySnapshot(task.id, task.name);
  snap.taskId = task.id;
  snap.taskName = task.name;
  snap.serverDriven = true;
  snap.serverMissing = true;
  snap.snapshotAt = now;
  snap.phase = 'server_missing';
  snap.active = false;
  snap.paused = false;
  snap.pauseState = '';
  snap.stopRequested = false;
  snap.error = '';
  snap.result = '';
  const note = '服务器无此任务：按本地保存的任务 ID 与源/目标路径，都没有在 OpenList 的 undone/done 任务列表里找到对应复制任务';
  snap.logs = [{ time: now, level: 'warn', text: note }];
  const result: ServerProgressResult = {
    snapshot: snap, found: false, byTid: 0, byPath: 0, missingTids: missingTids, discovered: []
  };
  return result;
}

// 核心构建：给定已匹配到的服务器任务，构建一份 RunSnapshot。
// totalOverride > 0（第十四轮：本次运行作用域）时 → 总数固定为本次下发数，百分比也按本次下发数算，
// 绝不被服务器上的历史复制任务撑大。
function buildSnapshotFromMatches(task: SyncTask, matches: ServerTaskMatch[],
  undone: TaskInfo[], done: TaskInfo[], placeholder: RunSnapshot | null, now: number,
  missingTids: string[], totalOverride: number): ServerProgressResult {
  const snap = emptySnapshot(task.id, task.name);
  snap.runId = 'server-' + now;
  snap.serverDriven = true;
  snap.serverMissing = false;
  snap.snapshotAt = now;
  snap.active = false;
  snap.deleted = 0;

  const items: RunItem[] = [];
  const discovered: ServerTaskBinding[] = [];
  let byTid = 0; let byPath = 0;
  for (const m of matches) {
    if (m.by === 'id') byTid++;
    else {
      byPath++;
      discovered.push({ tid: m.info.id, taskId: task.id, relPath: m.relPath, size: m.size,
        srcPath: m.srcPath, dstPath: m.dstPath, submittedAt: now });
    }
    items.push(itemFromInfo(m.relPath, m.size, m.info));
  }
  snap.items = items;
  recount(snap);
  if (totalOverride > 0) {
    let partial = 0;
    for (const item of snap.items) {
      if (item.status === 'copying') partial += clampProgress(item.progress) / 100;
    }
    snap.total = totalOverride;
    snap.processed = snap.synced + snap.skipped + snap.failed;
    snap.percent = Math.round(((snap.processed + partial) / totalOverride) * 100);
    if (snap.percent > 100) snap.percent = 100;
  }

  snap.startedAt = earliestStart(task, matches, placeholder);
  snap.endedAt = 0;
  let anyActive = false;
  let allTerminal = true;
  for (const item of snap.items) {
    if (item.status === 'copying' || item.status === 'waiting') { anyActive = true; allTerminal = false; }
  }
  if (allTerminal) {
    snap.phase = 'finished';
    snap.endedAt = now;
    snap.result = snap.failed > 0 ? 'failed' : (snap.synced > 0 ? 'success' : 'stopped');
  } else {
    snap.phase = snap.items.some((i: RunItem): boolean => i.status === 'copying') ? 'copying' : 'waiting';
  }

  // 速度 / 预计时间：重开时只有服务器给的累计进度，用「已完成字节 / 已用时间」估平均速度并明确标注「估算」。
  // 第八轮：总剩余量 = 所有等待文件 + 进行中未传部分；只用平均速度算 ETA（服务器没有瞬时速度）。
  snap.speedEstimated = true;
  snap.etaAt = now;
  const elapsedSec = snap.startedAt > 0 ? (now - snap.startedAt) / 1000 : 0;
  if (snap.syncedBytes > 0 && elapsedSec >= 1) {
    const avg = Math.round(snap.syncedBytes / elapsedSec);
    snap.speedAvg = avg;
    snap.speedNow = 0; // 服务器快照没有瞬时速度样本：只展示平均，瞬时显示「—」
    snap.etaSeconds = SpeedEstimator.etaSeconds(snap.remainingBytes, avg);
  } else {
    snap.speedAvg = 0;
    snap.speedNow = 0;
    snap.etaSeconds = ETA_UNKNOWN;
  }

  snap.logs = [];
  snap.logs.push({ time: now, level: 'info',
    text: `已向服务器查询复制任务进度：undone ${undone.length} 个 / done ${done.length} 个` });
  snap.logs.push({ time: now, level: 'info',
    text: `匹配到 ${matches.length} 个服务器任务（按本地任务 ID ${byTid} 个，按源/目标路径找回 ${byPath} 个）` });
  if (totalOverride > 0) {
    snap.logs.push({ time: now, level: 'info',
      text: `本次运行口径：总数固定为本次下发数 ${totalOverride} 个（命中本次运行的服务器任务 ${matches.length} 个，历史任务不算）` });
  }
  for (const m of matches) {
    snap.logs.push({ time: now, level: 'info',
      text: `服务器任务 ${m.info.id} state=${m.info.state} status=${m.info.status.length > 0 ? m.info.status : '-'} progress=${Math.round(m.info.progress)}% (${m.relPath})` });
  }
  if (missingTids.length > 0) {
    snap.logs.push({ time: now, level: 'warn',
      text: `本地保存的服务器任务 ID 已不在 undone/done 列表中：${missingTids.join(', ')}` });
  }

  const result: ServerProgressResult = {
    snapshot: snap, found: true, byTid: byTid, byPath: byPath,
    missingTids: missingTids, discovered: discovered
  };
  return result;
}

// 用服务器任务列表重建一份 RunSnapshot（无作用域：全量匹配，兼容旧行为）。
// placeholder 只在「找不到服务器任务」时保留为「上次本地快照」的底；找到时完全以服务器数据为准。
export function buildServerSnapshot(task: SyncTask, refs: ServerTaskBinding[], undone: TaskInfo[],
  done: TaskInfo[], placeholder: RunSnapshot | null, now: number): ServerProgressResult {
  const matches = matchServerTasks(task, refs, undone, done);
  const matchedIds = new Set<string>();
  for (const m of matches) matchedIds.add(m.info.id);
  const missingTids: string[] = [];
  for (const ref of refs) {
    if (ref.taskId === task.id && !matchedIds.has(ref.tid)) missingTids.push(ref.tid);
  }
  if (matches.length === 0) return missingSnapshotResult(task, missingTids, placeholder, now);
  return buildSnapshotFromMatches(task, matches, undone, done, placeholder, now, missingTids, 0);
}

// ---- 第十四轮：本次运行作用域对账（不把历史复制任务算进来） ----

// 服务器 start_time 与本机时钟的容差（服务器任务创建/开始可能比本机 startedAt 晚几秒）。
export const RUN_WINDOW_SLACK_MS: number = 300000;

// 服务器任务是否落在本次运行的时间窗内（只看服务器给的 startTime）。
export function inRunWindow(info: TaskInfo, scope: RunScope, now: number): boolean {
  const t = Date.parse(info.startTime);
  if (Number.isNaN(t) || t <= 0) return false;
  const lo = scope.startedAt - RUN_WINDOW_SLACK_MS;
  const hi = (scope.endedAt > 0 ? scope.endedAt : now) + RUN_WINDOW_SLACK_MS;
  if (lo > 0 && t < lo) return false;
  if (t > hi) return false;
  return true;
}

// 本次运行匹配：
//   1) 先按本次运行的服务器任务 ID 集合（scope.tids）匹配；
//   2) 命中数不足本次下发数（ID 丢失 / 服务器只保留了部分任务）时，才按 源/目标路径 + 本次运行时间窗 找回；
//      时间窗外的历史复制任务一律不算。
//   3) 匹配数不超过本次下发数。
export function matchRunScopedServerTasks(task: SyncTask, scope: RunScope, refs: ServerTaskBinding[],
  undone: TaskInfo[], done: TaskInfo[], now: number): ServerTaskMatch[] {
  const all = dedupeTasks(undone, done);
  const bound = new Map<string, ServerTaskBinding>();
  for (const b of refs) {
    if (b.taskId === task.id) bound.set(b.tid, b);
  }
  const used = new Set<string>();
  const out: ServerTaskMatch[] = [];
  const tidSet = new Set<string>();
  for (const tid of scope.tids) tidSet.add(tid);
  if (tidSet.size > 0) {
    for (const info of all) {
      if (!tidSet.has(info.id) || used.has(info.id)) continue;
      used.add(info.id);
      const b = bound.get(info.id);
      let rel = b !== undefined ? b.relPath : '';
      let src = b !== undefined ? b.srcPath : '';
      let dst = b !== undefined ? b.dstPath : '';
      let size = b !== undefined ? b.size : info.totalBytes;
      if (rel.length === 0) {
        const parsed = parseCopyTaskName(info.name);
        if (parsed !== null) {
          rel = relPathForTask(task, parsed.srcPath, parsed.dstPath);
          src = parsed.srcPath;
          dst = parsed.dstPath;
        }
      }
      if (rel.length === 0) rel = baseName(info.name.length > 0 ? info.name : info.id);
      out.push({ info: info, relPath: rel, size: size, by: 'id', srcPath: src, dstPath: dst });
    }
  }
  const limit = scope.dispatchTotal > 0 ? scope.dispatchTotal : out.length;
  if (out.length < limit) {
    for (const info of all) {
      if (out.length >= limit) break;
      if (used.has(info.id)) continue;
      const parsed = parseCopyTaskName(info.name);
      if (parsed === null) continue;
      const rel = relPathForTask(task, parsed.srcPath, parsed.dstPath);
      if (rel.length === 0) continue;
      if (!inRunWindow(info, scope, now)) continue; // 时间窗外的历史任务不算
      used.add(info.id);
      out.push({ info: info, relPath: rel, size: info.totalBytes, by: 'path',
        srcPath: parsed.srcPath, dstPath: parsed.dstPath });
    }
  }
  if (scope.dispatchTotal > 0 && out.length > scope.dispatchTotal) out.length = scope.dispatchTotal;
  return out;
}

// 没有 RunScope 时（升级前的老数据）从最近一次本机快照 + 任务 ID 映射反推一个「本次运行」范围：
// 只用来避免详情/卡片把历史任务全部重建进来。推不出来返回 null（退回旧口径）。
export function inferRunScope(task: SyncTask, placeholder: RunSnapshot | null,
  bindings: ServerTaskBinding[]): RunScope | null {
  let dispatchTotal = 0;
  let startedAt = task.lastRunAt;
  if (placeholder !== null) {
    if (placeholder.dispatchTotal > 0) dispatchTotal = placeholder.dispatchTotal;
    if (placeholder.startedAt > 0) startedAt = placeholder.startedAt;
  }
  if (dispatchTotal <= 0 || startedAt <= 0) return null;
  const tids: string[] = [];
  for (const b of bindings) {
    if (b.taskId !== task.id) continue;
    if (b.submittedAt >= startedAt - RUN_WINDOW_SLACK_MS) tids.push(b.tid);
  }
  const scope: RunScope = {
    taskId: task.id, runId: placeholder !== null ? placeholder.runId : '', serverId: task.serverId,
    startedAt: startedAt, endedAt: 0, dispatchTotal: dispatchTotal, tids: tids
  };
  return scope;
}

// 第十四轮：按「本次运行」对账。没有作用域时退回旧的全量重建（兼容）。
export function buildRunScopedSnapshot(task: SyncTask, scope: RunScope | null | undefined,
  refs: ServerTaskBinding[], undone: TaskInfo[], done: TaskInfo[],
  placeholder: RunSnapshot | null, now: number): ServerProgressResult {
  if (scope === null || scope === undefined || scope.dispatchTotal <= 0) {
    return buildServerSnapshot(task, refs, undone, done, placeholder, now);
  }
  const matches = matchRunScopedServerTasks(task, scope, refs, undone, done, now);
  const matchedIds = new Set<string>();
  for (const m of matches) matchedIds.add(m.info.id);
  const missingTids: string[] = [];
  for (const tid of scope.tids) {
    if (!matchedIds.has(tid)) missingTids.push(tid);
  }
  if (matches.length === 0) return missingSnapshotResult(task, missingTids, placeholder, now);
  return buildSnapshotFromMatches(task, matches, undone, done, placeholder, now, missingTids, scope.dispatchTotal);
}

// 打开详情时的显示顺序：最近本地快照只是占位；服务器结果一到就覆盖（即使旧快照的数字更高）。
export function pickVisibleSnapshot(placeholder: RunSnapshot | null, server: RunSnapshot | null): RunSnapshot {
  if (server !== null) return server;
  if (placeholder !== null) return placeholder;
  return emptySnapshot('', '');
}


// ---- 第九轮：只读摘要 / 运行前预检 / 未匹配到同步任务的服务器任务 ----

// 任务列表卡片 / 执行记录页用的只读摘要（由服务器重建的快照算出；不发起任何网络请求）。
export interface ServerProgressSummary {
  found: boolean;
  serverMissing: boolean;
  inProgress: boolean;
  unfinished: number;
  percent: number;
  currentFile: string;
  synced: number;
  total: number;
  snapshotAt: number;
}

export function summarizeServerSnapshot(snap: RunSnapshot | null): ServerProgressSummary | null {
  if (snap === null || snap.serverDriven !== true) return null;
  let unfinished = 0;
  for (const item of snap.items) {
    if (item.status === 'copying' || item.status === 'waiting') unfinished++;
  }
  const missing = snap.serverMissing === true;
  return {
    found: !missing, serverMissing: missing, inProgress: !missing && unfinished > 0,
    unfinished: unfinished, percent: snap.percent, currentFile: snap.currentFile,
    synced: snap.synced, total: snap.total, snapshotAt: snap.snapshotAt
  };
}

// 「运行 / 继续 / 只重试失败」之前的只读预检结果：inProgress=true 表示服务器上还有该任务未完成的复制任务。
export interface ServerInProgressProbe {
  checked: boolean;
  inProgress: boolean;
  unfinished: number;
  percent: number;
  currentFile: string;
  total: number;
  synced: number;
}

export function probeFromServerSnapshot(snap: RunSnapshot | null): ServerInProgressProbe {
  const summary = summarizeServerSnapshot(snap);
  if (summary === null) {
    return { checked: false, inProgress: false, unfinished: 0, percent: 0, currentFile: '', total: 0, synced: 0 };
  }
  return {
    checked: true, inProgress: summary.inProgress, unfinished: summary.unfinished,
    percent: summary.percent, currentFile: summary.currentFile,
    total: summary.total, synced: summary.synced
  };
}

// 服务器 undone/done 里没有任何同步任务（按 tid 或源/目标路径）能匹配上的那些任务。
export function unmatchedServerTasks(tasks: SyncTask[], bindings: ServerTaskBinding[],
  undone: TaskInfo[], done: TaskInfo[]): TaskInfo[] {
  const all = dedupeTasks(undone, done);
  const claimed = new Set<string>();
  for (const task of tasks) {
    const matches = matchServerTasks(task, bindings, undone, done);
    for (const m of matches) claimed.add(m.info.id);
  }
  const out: TaskInfo[] = [];
  for (const info of all) {
    if (!claimed.has(info.id)) out.push(info);
  }
  return out;
}

// 单独一条服务器复制任务的详情快照（执行记录页「服务器任务」点进去看）。
export function buildLooseServerSnapshot(info: TaskInfo, now: number): RunSnapshot {
  const parsed = parseCopyTaskName(info.name);
  let rel = info.id;
  if (parsed !== null && parsed.srcPath.length > 0) rel = baseName(parsed.srcPath);
  const title = info.name.length > 0 ? info.name : ('服务器任务 ' + info.id);
  const snap = emptySnapshot('', title);
  snap.runId = 'server-task-' + info.id;
  snap.serverDriven = true;
  snap.serverMissing = false;
  snap.snapshotAt = now;
  snap.active = false;
  snap.deleted = 0;
  snap.items = [itemFromInfo(rel, info.totalBytes, info)];
  recount(snap);
  let anyActive = false;
  for (const item of snap.items) {
    if (item.status === 'copying' || item.status === 'waiting') anyActive = true;
  }
  if (anyActive) {
    snap.phase = snap.items.some((i: RunItem): boolean => i.status === 'copying') ? 'copying' : 'waiting';
  } else {
    snap.phase = 'finished';
    snap.endedAt = now;
    snap.result = snap.failed > 0 ? 'failed' : (snap.synced > 0 ? 'success' : 'stopped');
  }
  const started = Date.parse(info.startTime);
  snap.startedAt = Number.isNaN(started) ? 0 : started;
  snap.logs = [{ time: now, level: 'info',
    text: `OpenList 服务器复制任务 ${info.id}（未匹配到本机同步任务）state=${info.state} progress=${clampProgress(info.progress)}%` }];
  return snap;
}

export function serverTaskViewFromInfo(info: TaskInfo, serverId: string, now: number): ServerTaskView {
  const parsed = parseCopyTaskName(info.name);
  let srcPath = '';
  let dstPath = '';
  if (parsed !== null) { srcPath = parsed.srcPath; dstPath = parsed.dstPath; }
  const view: ServerTaskView = {
    tid: info.id, serverId: serverId, name: info.name, srcPath: srcPath, dstPath: dstPath,
    state: info.state, progress: clampProgress(info.progress), totalBytes: info.totalBytes,
    snapshotAt: now, snapshot: buildLooseServerSnapshot(info, now)
  };
  return view;
}

// ---- 第十一轮：本地「上次运行未完成」记录 ↔ 服务器状态对账 ----
//
// 状态以服务器为准：
//   - 服务器上该任务还有进行中的复制任务（inProgress）→ 本地旧的未完成记录直接消除，绝不显示横幅；
//   - 服务器上的任务已经全部结束（found && unfinished === 0）→ 本地记录同样消除，不提示续跑；
//   - 服务器上找不到任何该任务的复制任务（serverMissing）→ 本地未完成记录才是真未完成，提示恢复续跑；
//   - 还没向服务器查询过（summary === null）→ 先不弹，避免用旧快照误导；
//   - 本机引擎正在跑这个任务 / 这条记录已被「忽略」→ 不弹。
// 返回值：'none' 不处理也不显示；'clear' 用服务器状态消除本地旧记录；'show' 真未完成，显示横幅。
export function decideResume(run: ActiveRunState | null, ignoredRunIds: string[],
  summary: ServerProgressSummary | null, runningTaskId: string): string {
  if (run === null) return 'none';
  if (runningTaskId.length > 0 && runningTaskId === run.taskId) return 'none';
  if (summary === null) return 'none';
  if (summary.inProgress) return 'clear';
  if (summary.found && summary.unfinished === 0) return 'clear';
  if (ignoredRunIds.indexOf(run.runId) >= 0) return 'none';
  return 'show';
}

// 横幅里的已完成数 / 停在文件以服务器对账结果为准刷新（服务器没给出可用数字时沿用本地记录）。
export function reconciledResumeRun(run: ActiveRunState | null, summary: ServerProgressSummary | null): ActiveRunState | null {
  if (run === null) return null;
  const out: ActiveRunState = {
    runId: run.runId, taskId: run.taskId, taskName: run.taskName, serverId: run.serverId,
    startedAt: run.startedAt, updatedAt: run.updatedAt, phase: run.phase,
    lastFile: run.lastFile, total: run.total, synced: run.synced,
    skipped: run.skipped, failed: run.failed
  };
  if (summary !== null && summary.total > 0) {
    out.total = summary.total;
    out.synced = summary.synced;
    out.updatedAt = summary.snapshotAt;
    if (summary.currentFile.length > 0) out.lastFile = summary.currentFile;
  }
  return out;
}

// 首页横幅的最终出口：只有 decideResume === 'show' 才返回（并已用服务器数字刷新）。
export function resumeBannerFor(run: ActiveRunState | null, ignoredRunIds: string[],
  summary: ServerProgressSummary | null, runningTaskId: string): ActiveRunState | null {
  if (decideResume(run, ignoredRunIds, summary, runningTaskId) !== 'show') return null;
  return reconciledResumeRun(run, summary);
}

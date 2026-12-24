// 第十三/十四轮：桌面卡片右下角「手动刷新」的纯逻辑（不依赖 ArkUI / FormKit，Node 单测直接跑）。
//
// 只在用户点卡片上的刷新按钮时由 FormExtensionAbility.onFormEvent 调起：
//   - 读应用已保存的服务器地址（preferences）+ Token（AssetStore，安全存储）；
//   - 只调用 OpenList 的只读接口 listTasks('undone'|'done')；
//   - 把查询结果折成 WidgetProgressInput[] 写进 FormStore，再 updateForm 重绘卡片。
// 绝不会提交 /api/fs/copy、不会 enqueue 同步任务、也不会拉起 UIAbility / App。
//
// 第十四轮（用户更正，最高优先级）：不是重建。
//   只更新「本次运行」的进度：总数固定为本次下发数（dispatchTotal），按本次运行的服务器任务 ID 集合查状态；
//   ID 丢失时按 源/目标路径 + 本次运行时间窗 匹配，时间窗外的历史复制任务一律不算。
//   查询结果「服务器无此任务」(serverMissing) 不算成功：不写回进度，避免只把 snapshotAt 改成 now（只改时间不改数据）。

import { SyncTask, ServerConfig, ServerTaskBinding, RunSnapshot, RunScope } from '../model/Models';
import { TaskInfo, OpenListFailure } from '../api/OpenListTypes';
import { ServerProgressResult, buildRunScopedSnapshot, inferRunScope, summarizeServerSnapshot } from '../sync/ServerProgress';
import { WidgetProgressInput, upsertProgressEntry } from './WidgetModel';

export interface CardRefreshSource {
  tasks: SyncTask[];
  servers: ServerConfig[];
  bindings: ServerTaskBinding[];
  snapshots: Map<string, RunSnapshot>;
  // 第十四轮：每个任务「本次运行」的作用域（本次下发数 + 本次运行的服务器任务 ID 集合）。
  scopes?: Map<string, RunScope>;
}

// I/O is injected so the orchestration is testable against the local mock OpenList.
export interface CardRefreshDeps {
  tokenFor(credentialId: string): Promise<string>;
  listTasks(address: string, token: string, action: string): Promise<TaskInfo[]>;
}

// Rebuild one WidgetProgressInput per task from an undone/done server answer.
// Pure: same inputs → same entries (the App's recordCardProgress uses identical fields).
// 第十四轮：按本次运行作用域对账（总数固定为本次下发数，历史任务不算）；
// 「服务器无此任务」不算成功，直接跳过（不产生只改时间戳的条目）。
export function buildCardRefreshProgress(tasks: SyncTask[], bindings: ServerTaskBinding[],
  snapshots: Map<string, RunSnapshot>, undone: TaskInfo[], done: TaskInfo[], now: number,
  scopes?: Map<string, RunScope>): WidgetProgressInput[] {
  const out: WidgetProgressInput[] = [];
  for (const task of tasks) {
    const refs: ServerTaskBinding[] = [];
    for (const b of bindings) {
      if (b.taskId === task.id) refs.push(b);
    }
    let placeholder: RunSnapshot | null = null;
    const snap = snapshots.get(task.id);
    if (snap !== undefined) placeholder = snap;
    let scope: RunScope | null = null;
    if (scopes !== undefined) {
      const found = scopes.get(task.id);
      if (found !== undefined) scope = found;
    }
    if (scope === null) scope = inferRunScope(task, placeholder, refs);
    const result: ServerProgressResult = buildRunScopedSnapshot(task, scope, refs, undone, done, placeholder, now);
    if (result.snapshot.serverMissing === true) continue; // 无任务不是成功：不写回、不更新 snapshotAt
    const summary = summarizeServerSnapshot(result.snapshot);
    if (summary === null) continue;
    out.push({
      taskId: task.id, inProgress: summary.inProgress, percent: summary.percent,
      synced: summary.synced, total: summary.total, currentFile: summary.currentFile,
      etaAt: result.snapshot.etaAt, etaSeconds: result.snapshot.etaSeconds, snapshotAt: summary.snapshotAt
    });
  }
  return out;
}

// Merge freshly queried entries over the existing progress list (by taskId).
export function mergeCardRefreshProgress(existing: WidgetProgressInput[],
  fresh: WidgetProgressInput[]): WidgetProgressInput[] {
  let list: WidgetProgressInput[] = existing.slice();
  for (const entry of fresh) list = upsertProgressEntry(list, entry);
  return list;
}

// Query every server that has at least one sync task (same task set the card shows),
// ONCE per request: listTasks('undone') and listTasks('done') run concurrently because
// a FormExtensionAbility lifecycle only lives ~10s after its callback returns.
// All-or-nothing: any failure rejects and the caller keeps the previous data.
export async function performCardRefresh(source: CardRefreshSource, deps: CardRefreshDeps,
  now: number): Promise<WidgetProgressInput[]> {
  const grouped: Map<string, SyncTask[]> = new Map<string, SyncTask[]>();
  for (const task of source.tasks) {
    const group = grouped.get(task.serverId);
    if (group === undefined) grouped.set(task.serverId, [task]);
    else group.push(task);
  }
  const fresh: WidgetProgressInput[] = [];
  const serverIds = Array.from(grouped.keys());
  for (const serverId of serverIds) {
    const group = grouped.get(serverId);
    if (group === undefined || group.length === 0) continue;
    let server: ServerConfig | undefined = undefined;
    for (const s of source.servers) {
      if (s.id === serverId) { server = s; break; }
    }
    if (server === undefined) continue;
    const token = await deps.tokenFor(server.credentialId);
    const answers = await Promise.all([
      deps.listTasks(server.address, token, 'undone'),
      deps.listTasks(server.address, token, 'done')
    ]);
    const entries = buildCardRefreshProgress(group, source.bindings, source.snapshots,
      answers[0], answers[1], now, source.scopes);
    for (const e of entries) fresh.push(e);
  }
  return fresh;
}

// 第十四轮：把刷新失败归类成卡片/设置里能显示的「连不上 / 登录失效 / 未知」。
//   no_task（无任务）不是异常，由调用方在 entries.length === 0 时判定。
export function classifyCardRefreshError(err: Object): string {
  try {
    if (err === null || err === undefined) return 'unknown';
    const failure = err as OpenListFailure;
    const kind: string = typeof failure.kind === 'string' ? failure.kind : '';
    if (kind === 'auth') return 'auth';
    if (kind === 'network' || kind === 'timeout') return 'network';
    const code: number = typeof failure.code === 'number' ? failure.code : 0;
    if (code === 401) return 'auth';
    let message = '';
    try { message = (err as Error).message !== undefined ? (err as Error).message : ''; } catch (_) {}
    const lower = message.toLowerCase();
    if (lower.indexOf('401') >= 0 || lower.indexOf('unauthorized') >= 0 || lower.indexOf('token') >= 0
      || message.indexOf('凭证') >= 0 || message.indexOf('登录') >= 0) return 'auth';
    if (lower.indexOf('timeout') >= 0 || lower.indexOf('network') >= 0 || lower.indexOf('connect') >= 0
      || message.indexOf('网络') >= 0 || message.indexOf('超时') >= 0) return 'network';
  } catch (_) {}
  return 'unknown';
}

// Small helper used by the App-side tests: does the fresh list actually update the
// displayed numbers (percent / synced / total / currentFile / eta)?
export function progressChanged(before: WidgetProgressInput | null,
  after: WidgetProgressInput | null): boolean {
  if (after === null) return false;
  if (before === null) return true;
  return before.percent !== after.percent || before.synced !== after.synced ||
    before.total !== after.total || before.currentFile !== after.currentFile ||
    before.inProgress !== after.inProgress || before.etaAt !== after.etaAt ||
    before.etaSeconds !== after.etaSeconds;
}

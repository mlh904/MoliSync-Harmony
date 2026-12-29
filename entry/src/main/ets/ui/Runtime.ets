// Runtime singleton: owns the app store, the single active SyncEngine, the
// pending task queue, progress notifications and the persisted resume hint.
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError, systemDateTime } from '@kit.BasicServicesKit';
import { AppStore } from '../data/AppStore';
import { OpenListClient } from '../api/OpenListClient';
import { SyncEngine } from '../sync/SyncEngine';
import { TaskQueue } from '../sync/TaskQueue';
import { SyncTask, RunSnapshot, RunRecord, ServerConfig, ActiveRunState, ServerTaskBinding, ServerTaskView, RunScope, GlobalSettings, emptySnapshot } from '../model/Models';
import { PROGRESS_NOTIFICATION_ID, DONE_NOTIFICATION_ID, PROGRESS_NOTIFY_MIN_INTERVAL_MS,
  NOTIFY_ACTION_PAUSE, NOTIFY_ACTION_STOP,
  NOTIFY_REQUEST_CODE_OPEN_TASK, NOTIFY_REQUEST_CODE_PAUSE, NOTIFY_REQUEST_CODE_STOP,
  NOTIFY_REQUEST_CODE_FINISHED, NOTIFY_REQUEST_CODE_RETRY, NOTIFY_REQUEST_CODE_REOPEN_RESULT,
  ProgressNotifyMemory, ProgressNotificationSpec, FinishedNotificationSpec, buildProgressNotification, progressNotificationKey,
  shouldPublishProgress, buildFinishedNotification, summaryFromRecord, summaryFromSnapshot,
  shouldPublishFinished, decideNotificationPermission, isNotificationDeniedCode, afterPermissionRequest,
  NotifyPublishResult, describeNotifyError, permissionStateLabel, notifyResultText, permissionBlocksPublish,
  shouldRepublishProgressOnForeground, resolveNotificationPermissionState, shouldRequestNotificationOnLaunch
  } from '../model/NotificationModel';
import { SpeedSample } from '../model/ProgressRingModel';
import { SpeedSampler, SpeedSampleResult } from '../sync/SpeedSampler';
import { SpeedEstimator, ETA_UNKNOWN } from '../sync/SpeedEstimator';
import { APP_VERSION_NAME } from '../model/AppVersion';
import { ServerProgressResult, ServerInProgressProbe, ServerProgressSummary, buildServerSnapshot, buildRunScopedSnapshot,
  inferRunScope, matchServerTasks,
  summarizeServerSnapshot, probeFromServerSnapshot, unmatchedServerTasks, serverTaskViewFromInfo,
  decideResume, resumeBannerFor } from '../sync/ServerProgress';
import { TaskInfo } from '../api/OpenListTypes';
import { FormBridge } from './FormBridge';
import { WidgetProgressInput } from '../widget/WidgetModel';
import { needsPrivacyConsent } from '../model/PrivacyModel';

export type SnapshotListener = (snapshot: RunSnapshot) => void;

const PERSIST_INTERVAL_MS: number = 1500;

export function bumpRevision(): void {
  const current = AppStorage.get<number>('msRev');
  AppStorage.setOrCreate<number>('msRev', (current === undefined ? 0 : current) + 1);
}

export class RunManager {
  store: AppStore = new AppStore();
  context?: common.UIAbilityContext;
  snapshot: RunSnapshot = emptySnapshot('', '');
  activeTaskId: string = '';
  activeTaskName: string = '';
  queue: TaskQueue = new TaskQueue();
  lastMessage: string = '';
  storeReady: boolean = false;
  // 第二十轮：已同意的隐私说明版本（空/旧版本 = 未同意 → 禁止联网；见 hasPrivacyConsent）。
  privacyConsentVersion: string = '';
  listeners: SnapshotListener[] = [];
  // 第九轮：每个任务各自的服务器只读摘要（任务列表「进行中 · 服务器」徽标用）。
  serverSummaries: Map<string, ServerProgressSummary> = new Map<string, ServerProgressSummary>();
  // 第九轮：服务器上未匹配到任何同步任务的复制任务（执行记录页单列「服务器任务」）。
  serverTaskViews: ServerTaskView[] = [];

  private engine?: SyncEngine;
  private lastPersist: number = 0;
  private lastBump: number = 0;
  // 第十六轮：通知防刷屏（同一条通知，仅内容变化才更新）+ 速度曲线历史采样。
  private progressNotifyMemory: ProgressNotifyMemory | null = null;
  private lastNotifyPhase: string = '';
  private lastNotifyPaused: boolean = false;
  private progressTemplateSupported: boolean = false;
  private templateChecked: boolean = false;
  // 第十七轮：通知可观测 —— 权限状态 / 最近一次 publish 成功或失败（设置页可见）。
  private notifyPermissionState: string = 'unasked';
  private lastNotifyResult: NotifyPublishResult | null = null;
  private lastNotifyFailAt: number = 0;
  // 第十八轮：真实速度采样器（每次轮询记录 时间+已完成字节；瞬时=相邻采样字节差/时间差）。
  private speedSamplers: Map<string, SpeedSampler> = new Map<string, SpeedSampler>();
  private lastCardPush: number = 0;
  private lastCardPhase: string = '';
  private refreshingTasks: Set<string> = new Set<string>();
  // 第十四轮：当前这次运行的作用域（本次下发数 + 本次运行的服务器任务 ID 集合）。
  private runScope: RunScope | null = null;

  addListener(listener: SnapshotListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }

  removeListener(listener: SnapshotListener): void {
    const i = this.listeners.indexOf(listener);
    if (i >= 0) this.listeners.splice(i, 1);
  }

  private emit(): void {
    for (const listener of this.listeners) listener(this.snapshot);
  }

  // 第二十轮：隐私同意闸门 —— 同意当前版本隐私说明前，任何自动联网/权限询问都不执行。
  hasPrivacyConsent(): boolean { return !needsPrivacyConsent(this.privacyConsentVersion); }
  markPrivacyConsented(version: string): void { this.privacyConsentVersion = version; }

  isBusy(): boolean { return this.activeTaskId.length > 0; }
  isRunning(taskId: string): boolean { return this.activeTaskId === taskId; }
  isQueued(taskId: string): boolean { return this.queue.has(taskId); }

  // 第九轮：服务器只读摘要的读取口（没查过返回 null）。
  serverSummaryFor(taskId: string): ServerProgressSummary | null {
    const found = this.serverSummaries.get(taskId);
    return found !== undefined ? found : null;
  }

  serverTaskViewFor(tid: string): ServerTaskView | null {
    const found = this.serverTaskViews.find((v: ServerTaskView): boolean => v.tid === tid);
    return found !== undefined ? found : null;
  }

  // 第十一轮：首页「上次运行未完成」横幅的唯一出口。
  // 只有「服务器无进行中任务 + 本地有未完成运行记录 + 未被忽略 + 本机没在跑」才返回；
  // 数字/停在文件以服务器对账结果为准刷新（不显示旧的 0/152 快照）。
  resumeHint(): ActiveRunState | null {
    const run = this.store.activeRun;
    if (run === null) return null;
    return resumeBannerFor(run, this.store.ignoredRunIds, this.serverSummaryFor(run.taskId), this.activeTaskId);
  }

  // 第十一轮：用服务器只读摘要对账本地「上次运行未完成」记录。
  // 服务器还有该任务的进行中复制任务，或服务器任务都已结束 → 本地旧记录自动消除（不再两套状态打架）。
  private async reconcileResumeHint(taskId: string, snapshot: RunSnapshot): Promise<void> {
    const run = this.store.activeRun;
    if (run === null || run.taskId !== taskId) return;
    if (this.activeTaskId === taskId) return; // 本机引擎正在跑：实时快照为准（横幅由 runningTaskId 抑制）
    const summary = summarizeServerSnapshot(snapshot);
    if (summary === null) return;
    const decision = decideResume(run, this.store.ignoredRunIds, summary, this.activeTaskId);
    if (decision === 'clear') {
      await this.store.clearActiveRun().catch(() => {});
      bumpRevision();
    }
  }

  // 「忽略」：按运行记录 ID 落盘忽略标记（同一条记录永不再弹），并清掉当前未完成记录。
  async dismissResumeHint(runId: string): Promise<void> {
    await this.store.ignoreRun(runId).catch(() => {});
    await this.store.clearActiveRun().catch(() => {});
  }

  // 「恢复续跑」：清掉旧记录，接着走既有流程（runTask → probeServerInProgress → 扫描比对 → 一次性补下发）。
  consumeResumeHint(): void {
    this.store.clearActiveRun().catch(() => {});
  }

  private rememberSummary(taskId: string, snapshot: RunSnapshot): void {
    const summary = summarizeServerSnapshot(snapshot);
    if (summary !== null) this.serverSummaries.set(taskId, summary);
  }

  // 第十二轮：把服务器对账后的进度（百分比 / 已完成 / 总数 / 当前文件 / 预计完成 / 查询时刻）
  // 落盘到 FormStore，桌面卡片的左侧进度区就随 App 查询服务器而更新（卡片自己不轮询）。
  private recordCardProgress(taskId: string, snapshot: RunSnapshot): void {
    if (this.context === undefined) return;
    const summary = summarizeServerSnapshot(snapshot);
    if (summary === null) return;
    const entry: WidgetProgressInput = {
      taskId: taskId, inProgress: summary.inProgress, percent: summary.percent,
      synced: summary.synced, total: summary.total, currentFile: summary.currentFile,
      etaAt: snapshot.etaAt, etaSeconds: snapshot.etaSeconds, snapshotAt: summary.snapshotAt
    };
    FormBridge.recordProgress(this.context, entry);
  }

  // 第十四轮：本次运行作用域。优先用落盘的 RunScope；升级前的老数据从最近快照 + 任务 ID 映射反推。
  private runScopeForTask(task: SyncTask, refs: ServerTaskBinding[], placeholder: RunSnapshot | null): RunScope | null {
    const stored = this.store.runScopeFor(task.id);
    if (stored !== null) return stored;
    return inferRunScope(task, placeholder, refs);
  }

  /** Adds a task to the queue and starts it immediately when nothing runs. */
  enqueue(taskId: string): boolean {
    if (this.activeTaskId === taskId) return false;
    if (this.queue.has(taskId)) return false;
    if (this.queue.add(taskId)) {
      bumpRevision();
      this.pump();
      return true;
    }
    return false;
  }

  cancelQueued(taskId: string): void {
    if (this.queue.remove(taskId)) bumpRevision();
  }

  moveQueuedUp(taskId: string): void {
    if (this.queue.moveUp(taskId)) bumpRevision();
  }

  moveQueuedDown(taskId: string): void {
    if (this.queue.moveDown(taskId)) bumpRevision();
  }

  pauseActive(): void { if (this.engine !== undefined) this.engine.requestPause(); }
  resumeActive(): void { if (this.engine !== undefined) this.engine.requestResume(); }
  stopActive(): void { if (this.engine !== undefined) this.engine.requestStop(); }

  private pump(): void {
    if (this.activeTaskId.length > 0) return;
    const nextId = this.queue.shift();
    if (nextId.length === 0) return;
    const task = this.store.tasks.find((t: SyncTask): boolean => t.id === nextId);
    if (task === undefined) { this.pump(); return; }
    if (!task.enabled) {
      this.lastMessage = `「${task.name}」已停用，已跳过排队`;
      bumpRevision();
      this.pump();
      return;
    }
    this.launch(task).catch(() => { this.activeTaskId = ''; this.emit(); bumpRevision(); this.pump(); });
  }

  private async launch(task: SyncTask): Promise<void> {
    const server = this.store.servers.find((s: ServerConfig): boolean => s.id === task.serverId);
    if (server === undefined) {
      this.lastMessage = `任务「${task.name}」所属服务器已不存在`;
      bumpRevision();
      this.pump();
      return;
    }
    let token = '';
    try {
      token = await this.store.tokenFor(server);
    } catch (err) {
      this.lastMessage = `无法读取「${server.name}」的 Token：${(err as Error).message}`;
      bumpRevision();
      this.pump();
      return;
    }

    this.activeTaskId = task.id;
    this.activeTaskName = task.name;
    // 第十八轮：新一次运行 → 速度曲线从新采样开始。
    this.resetSpeedSampling(task.id);
    this.progressNotifyMemory = null;
    this.lastNotifyPhase = '';
    this.lastNotifyPaused = false;
    this.snapshot = emptySnapshot(task.id, task.name);
    this.snapshot.active = true;
    this.snapshot.phase = 'refreshing';
    this.snapshot.startedAt = Date.now();
    // 第十七轮：先确认通知权限，授权成功后才发第一条进度通知（0% 也发）。
    // 0.3.0 是 permission 与 publish 并发：弹窗还没点「允许」就 publish → 1600004 被吞，
    // 而且 memory 在 publish 前就写成「已发」→ 同内容再也不补发 → 通知栏什么都没有。
    this.requestNotificationThenPublish().catch(() => {});
    // 第十四轮：每次运行新建一个「本次运行」作用域（总数=本次下发数，ID 集合=本次下发的服务器任务）。
    const scope: RunScope = {
      taskId: task.id, runId: '', serverId: task.serverId, startedAt: this.snapshot.startedAt,
      endedAt: 0, dispatchTotal: 0, tids: []
    };
    this.runScope = scope;
    this.store.saveRunScope(scope).catch(() => {});
    try {
      await this.store.markTaskRunStarted(task.id, this.snapshot.startedAt);
    } catch (_) {}
    this.emit();
    bumpRevision();
    this.lastCardPhase = 'scanning';
    this.lastCardPush = Date.now();
    this.pushCardState(this.snapshot);

    const client = new OpenListClient(server.address, token);
    // 第七轮：不再起 dataTransfer 长时任务保活 —— App 只是监控/遥控器，服务器端复制不依赖 App 存活。
    // 拿到服务器任务 ID 的瞬间就落盘（持久化任务 ID 映射），App 随即被杀也能找回。
    const bindingsSink = async (bindings: ServerTaskBinding[]): Promise<void> => {
      await this.store.addServerBindings(bindings);
      if (this.runScope !== null) {
        for (const b of bindings) {
          if (this.runScope.tids.indexOf(b.tid) < 0) this.runScope.tids.push(b.tid);
        }
        await this.store.saveRunScope(this.runScope).catch(() => {});
      }
    };
    const engine = new SyncEngine(client, task, (snapshot: RunSnapshot): void => this.handleSnapshot(snapshot), undefined, 600,
      undefined, bindingsSink);
    this.engine = engine;

    let record: RunRecord | undefined = undefined;
    try {
      record = await engine.run();
    } catch (err) {
      this.lastMessage = `运行异常：${(err as Error).message}`;
    }
    this.engine = undefined;

    if (record !== undefined) {
      try {
        await this.store.updateTaskRun(task.id, record.startedAt, record.result);
        await this.store.appendRecord(record);
      } catch (_) {}
      await this.store.clearActiveRun().catch(() => {});
      this.notifyFinished(record);
    }
    if (this.runScope !== null) {
      this.runScope.endedAt = Date.now();
      this.store.saveRunScope(this.runScope).catch(() => {});
      this.runScope = null;
    }
    this.activeTaskId = '';
    this.activeTaskName = '';
    this.snapshot.active = false;
    this.emit();
    bumpRevision();
    this.lastCardPhase = '';
    this.lastCardPush = 0;
    if (this.context !== undefined) {
      FormBridge.finishTask(this.context, task.id).catch(() => {});
    }
    this.pump();
  }

  /** Desktop card refresh: start / phase change / pause / resume / finish. */
  private pushCardState(snapshot: RunSnapshot): void {
    if (this.context === undefined || !snapshot.active) return;
    const file = snapshot.currentPath.length > 0 ? snapshot.currentPath : snapshot.currentFile;
    FormBridge.publishLive(this.context, snapshot.taskId, snapshot.phase, snapshot.percent, file,
      snapshot.paused, snapshot.synced, snapshot.total, snapshot.etaAt, snapshot.etaSeconds)
      .catch(() => {});
  }

  /** Called from the UI when a task's name/enabled state changes outside a run. */
  refreshTaskCard(taskId: string): void {
    if (this.context === undefined) return;
    FormBridge.refreshTask(this.context, taskId).catch(() => {});
  }

  refreshAllCards(): void {
    if (this.context === undefined) return;
    FormBridge.refreshAll(this.context).catch(() => {});
  }

  private handleSnapshot(snapshot: RunSnapshot): void {
    this.snapshot = snapshot;
    this.recordSpeedSample(snapshot);
    if (this.runScope !== null && snapshot.taskId === this.runScope.taskId) {
      let dirty = false;
      if (this.runScope.runId.length === 0 && snapshot.runId.length > 0) {
        this.runScope.runId = snapshot.runId;
        dirty = true;
      }
      if (snapshot.dispatchTotal > this.runScope.dispatchTotal) {
        this.runScope.dispatchTotal = snapshot.dispatchTotal;
        dirty = true;
      }
      if (dirty) this.store.saveRunScope(this.runScope).catch(() => {});
    }
    this.emit();
    const now = Date.now();
    if (!snapshot.active || now - this.lastBump > 400) {
      this.lastBump = now;
      bumpRevision();
    }
    if (now - this.lastPersist > PERSIST_INTERVAL_MS || !snapshot.active) {
      this.lastPersist = now;
      this.persistActive(snapshot);
      // 最近进度快照（打开 App 时的占位；随后会被服务器查询结果覆盖）
      this.store.saveProgressSnap(snapshot.taskId, snapshot).catch(() => {});
    }
    // 第十六轮：内容没变不发、同一条通知更新（id 不变），关键状态可绕过节流。
    this.notifyProgress(snapshot).catch(() => {});
    // Cards: refresh on phase transitions (start / scanning→copying / pause / resume)
    // and at most once every 8 s while running — never on every snapshot.
    if (snapshot.active && (snapshot.phase !== this.lastCardPhase || now - this.lastCardPush > 8000)) {
      this.lastCardPhase = snapshot.phase;
      this.lastCardPush = now;
      this.pushCardState(snapshot);
    }
  }

  private persistActive(snapshot: RunSnapshot): void {
    const state: ActiveRunState = {
      runId: snapshot.runId, taskId: snapshot.taskId, taskName: snapshot.taskName, serverId: '',
      startedAt: snapshot.startedAt, updatedAt: Date.now(), phase: snapshot.phase,
      lastFile: snapshot.currentPath.length > 0 ? snapshot.currentPath : snapshot.scanningPath,
      total: snapshot.total, synced: snapshot.synced, skipped: snapshot.skipped, failed: snapshot.failed
    };
    this.store.saveActiveRun(state).catch(() => {});
  }

  // ---- 第七轮：监控型架构 —— 主动向 OpenList 查询复制任务进度 ----
  // 打开 App / 进入作业详情 / 下拉刷新 都会调用：查到 undone + done 列表，
  // 先按本地保存的服务器任务 ID、再按源/目标路径匹配，重建详情。
  async refreshTaskProgress(taskId: string): Promise<RunSnapshot | null> {
    if (taskId.length === 0) return null;
    if (this.activeTaskId === taskId) return this.snapshot; // 本机引擎正在跑，实时快照为准
    if (this.refreshingTasks.has(taskId)) return null;
    const task = this.store.tasks.find((t: SyncTask): boolean => t.id === taskId);
    if (task === undefined) return null;
    const server = this.store.servers.find((s: ServerConfig): boolean => s.id === task.serverId);
    if (server === undefined) return null;
    let token = '';
    try { token = await this.store.tokenFor(server); } catch (_) { return null; }
    this.refreshingTasks.add(taskId);
    try {
      const client = new OpenListClient(server.address, token);
      const undone = await client.listTasks('undone');
      const done = await client.listTasks('done');
      const refs = this.store.bindingsForTask(taskId);
      const placeholder = this.store.snapshotForTask(taskId);
      const scope = this.runScopeForTask(task, refs, placeholder);
      const result: ServerProgressResult = buildRunScopedSnapshot(task, scope, refs, undone, done, placeholder, Date.now());
      if (result.discovered.length > 0) {
        await this.store.addServerBindings(result.discovered).catch(() => {});
      }
      const wasActive = (placeholder !== null && placeholder.active === true)
        || (this.store.activeRun !== null && this.store.activeRun.taskId === taskId);
      this.recordSpeedSample(result.snapshot);
      await this.store.saveProgressSnap(taskId, result.snapshot).catch(() => {});
      this.maybeNotifyReopenedResult(wasActive, result.snapshot);
      if (result.snapshot.active) this.ensureProgressNotification(result.snapshot).catch(() => {});
      this.rememberSummary(taskId, result.snapshot);
      this.recordCardProgress(taskId, result.snapshot);
      await this.reconcileResumeHint(taskId, result.snapshot);
      if (this.context !== undefined) FormBridge.refreshAllAfterQuery(this.context).catch(() => {});
      if (this.activeTaskId !== taskId) {
        if (this.activeTaskId.length === 0) {
          this.snapshot = result.snapshot;
          this.emit();
          bumpRevision();
        }
      }
      return result.snapshot;
    } catch (err) {
      this.lastMessage = `查询服务器任务进度失败：${(err as Error).message}`;
      bumpRevision();
      return null;
    } finally {
      this.refreshingTasks.delete(taskId);
    }
  }

  // 第十七轮：重开/回前台 —— 若发现有进行中任务而系统通知栏里没有这条进度通知，立刻补发（同 id）。
  // 有就跳过（不因每次切前台而无谓更新）。
  private async ensureProgressNotification(snapshot: RunSnapshot): Promise<void> {
    if (!snapshot.active) return;
    let exists: boolean = false;
    try {
      const list: notificationManager.NotificationRequest[] = await notificationManager.getActiveNotifications();
      for (const n of list) {
        if (n.id === PROGRESS_NOTIFICATION_ID) { exists = true; break; }
      }
    } catch (_) {}
    if (!shouldRepublishProgressOnForeground(exists, snapshot.active)) return;
    this.progressNotifyMemory = null;
    this.lastNotifyPhase = '';
    this.lastNotifyPaused = false;
    await this.notifyProgress(snapshot, true);
  }

  // 回到前台：先查权限（不弹窗），再向服务器对账；对账里发现进行中且通知不存在 → 立刻补发。
  async onAppForeground(): Promise<void> {
    if (!this.hasPrivacyConsent()) return;
    await this.syncNotificationPermissionState();
    this.progressNotifyMemory = null;
    this.lastNotifyPhase = '';
    this.lastNotifyPaused = false;
    await this.refreshAllTaskProgress();
    if (this.snapshot.active) await this.ensureProgressNotification(this.snapshot).catch(() => {});
  }

  // 打开 App / 回到前台：对所有任务各做一次只读的服务器进度查询。
  // 第九轮：不再要求「有服务器任务 ID 映射」或「运行过」——本地状态丢失 / 重装后，
  // 也能按源/目标路径把服务器上仍在跑的复制任务找回来（自动恢复「进行中 · 服务器」徽标与详情）。
  // 只调用 listTasks('undone'|'done')；绝不触发强制扫描 / 提交 / 取消。
  async refreshAllTaskProgress(): Promise<void> {
    if (!this.hasPrivacyConsent()) return;
    if (this.activeTaskId.length > 0) return;
    this.progressNotifyMemory = null;
    this.lastNotifyPhase = '';
    this.lastNotifyPaused = false;
    const list = this.store.tasks.slice();
    const serverIds: string[] = [];
    for (const t of list) {
      if (serverIds.indexOf(t.serverId) < 0) serverIds.push(t.serverId);
    }
    const views: ServerTaskView[] = [];
    for (const serverId of serverIds) {
      if (this.activeTaskId.length > 0) break;
      const server = this.store.servers.find((s: ServerConfig): boolean => s.id === serverId);
      if (server === undefined) continue;
      let token = '';
      try { token = await this.store.tokenFor(server); } catch (_) { continue; }
      let undone: TaskInfo[] = [];
      let done: TaskInfo[] = [];
      try {
        const client = new OpenListClient(server.address, token);
        undone = await client.listTasks('undone');
        done = await client.listTasks('done');
      } catch (err) {
        this.lastMessage = `查询服务器任务进度失败：${(err as Error).message}`;
        continue;
      }
      const now = Date.now();
      const group = list.filter((t: SyncTask): boolean => t.serverId === serverId);
      const bindings: ServerTaskBinding[] = [];
      for (const t of group) {
        for (const b of this.store.bindingsForTask(t.id)) bindings.push(b);
      }
      for (const task of group) {
        const refs = this.store.bindingsForTask(task.id);
        const placeholder = this.store.snapshotForTask(task.id);
        const scope = this.runScopeForTask(task, refs, placeholder);
        const result: ServerProgressResult = buildRunScopedSnapshot(task, scope, refs, undone, done, placeholder, now);
        if (result.discovered.length > 0) {
          await this.store.addServerBindings(result.discovered).catch(() => {});
        }
        const wasActive = (placeholder !== null && placeholder.active === true)
          || (this.store.activeRun !== null && this.store.activeRun.taskId === task.id);
        this.recordSpeedSample(result.snapshot);
        await this.store.saveProgressSnap(task.id, result.snapshot).catch(() => {});
        this.maybeNotifyReopenedResult(wasActive, result.snapshot);
        if (result.snapshot.active) this.ensureProgressNotification(result.snapshot).catch(() => {});
        this.rememberSummary(task.id, result.snapshot);
        this.recordCardProgress(task.id, result.snapshot);
        await this.reconcileResumeHint(task.id, result.snapshot);
        if (this.activeTaskId.length === 0) {
          this.snapshot = result.snapshot;
          this.emit();
        }
      }
      const leftovers = unmatchedServerTasks(group, bindings, undone, done);
      for (const info of leftovers) views.push(serverTaskViewFromInfo(info, serverId, now));
    }
    this.serverTaskViews = views;
    if (this.context !== undefined) FormBridge.refreshAllAfterQuery(this.context).catch(() => {});
    bumpRevision();
  }

  // 运行前只读预检：用户点了「运行 / 继续 / 只重试失败」之后、真正强制扫描之前调用。
  // 只查询 undone/done；服务器上还有该任务未完成的复制任务 → inProgress=true，
  // 由 UI 先提示「服务器已有进行中任务」：默认只看进度、不重复提交，用户确认才续跑补提交。
  async probeServerInProgress(taskId: string): Promise<ServerInProgressProbe> {
    const none: ServerInProgressProbe = { checked: false, inProgress: false, unfinished: 0, percent: 0,
      currentFile: '', total: 0, synced: 0 };
    const task = this.store.tasks.find((t: SyncTask): boolean => t.id === taskId);
    if (task === undefined) return none;
    const server = this.store.servers.find((s: ServerConfig): boolean => s.id === task.serverId);
    if (server === undefined) return none;
    let token = '';
    try { token = await this.store.tokenFor(server); } catch (_) { return none; }
    try {
      const client = new OpenListClient(server.address, token);
      const undone = await client.listTasks('undone');
      const done = await client.listTasks('done');
      const refs = this.store.bindingsForTask(taskId);
      const placeholder = this.store.snapshotForTask(taskId);
      const scope = this.runScopeForTask(task, refs, placeholder);
      const result: ServerProgressResult = buildRunScopedSnapshot(task, scope, refs, undone, done, placeholder, Date.now());
      if (result.discovered.length > 0) {
        await this.store.addServerBindings(result.discovered).catch(() => {});
      }
      const wasActive = (placeholder !== null && placeholder.active === true)
        || (this.store.activeRun !== null && this.store.activeRun.taskId === taskId);
      this.recordSpeedSample(result.snapshot);
      await this.store.saveProgressSnap(taskId, result.snapshot).catch(() => {});
      this.maybeNotifyReopenedResult(wasActive, result.snapshot);
      if (result.snapshot.active) this.ensureProgressNotification(result.snapshot).catch(() => {});
      this.rememberSummary(taskId, result.snapshot);
      this.recordCardProgress(taskId, result.snapshot);
      await this.reconcileResumeHint(taskId, result.snapshot);
      if (this.context !== undefined) FormBridge.refreshAllAfterQuery(this.context).catch(() => {});
      if (this.activeTaskId.length === 0) {
        this.snapshot = result.snapshot;
        this.emit();
      }
      bumpRevision();
      return probeFromServerSnapshot(result.snapshot);
    } catch (err) {
      this.lastMessage = `运行前查询服务器任务失败：${(err as Error).message}`;
      bumpRevision();
      return none;
    }
  }

  // 执行记录页「服务器任务」（未匹配到本机同步任务）点进去后的只读刷新。
  async refreshServerTaskView(tid: string): Promise<RunSnapshot | null> {
    const view = this.serverTaskViews.find((v: ServerTaskView): boolean => v.tid === tid);
    if (view === undefined) return null;
    const server = this.store.servers.find((s: ServerConfig): boolean => s.id === view.serverId);
    if (server === undefined) return null;
    let token = '';
    try { token = await this.store.tokenFor(server); } catch (_) { return null; }
    try {
      const client = new OpenListClient(server.address, token);
      const undone = await client.listTasks('undone');
      const done = await client.listTasks('done');
      const all: TaskInfo[] = undone.concat(done);
      const info = all.find((t: TaskInfo): boolean => t.id === tid);
      if (info === undefined) return null;
      const fresh = serverTaskViewFromInfo(info, view.serverId, Date.now());
      const next: ServerTaskView[] = [];
      for (const v of this.serverTaskViews) next.push(v.tid === tid ? fresh : v);
      this.serverTaskViews = next;
      bumpRevision();
      return fresh.snapshot;
    } catch (err) {
      this.lastMessage = `查询服务器任务失败：${(err as Error).message}`;
      bumpRevision();
      return null;
    }
  }

  // 只对「服务器任务」这一条做取消（用户明确点击「取消服务器未完成任务（停止）」后才调用）。
  async cancelServerTaskByTid(tid: string): Promise<boolean> {
    const view = this.serverTaskViews.find((v: ServerTaskView): boolean => v.tid === tid);
    if (view === undefined) return false;
    const server = this.store.servers.find((s: ServerConfig): boolean => s.id === view.serverId);
    if (server === undefined) return false;
    let token = '';
    try { token = await this.store.tokenFor(server); } catch (_) { return false; }
    try {
      const client = new OpenListClient(server.address, token);
      await client.cancelTask(tid);
      await this.refreshServerTaskView(tid);
      return true;
    } catch (_) {
      return false;
    }
  }

  // 「停止」的服务器语义：取消这个同步任务在服务器上仍未完成（undone）的复制任务。
  async cancelServerTasks(taskId: string): Promise<number> {
    const task = this.store.tasks.find((t: SyncTask): boolean => t.id === taskId);
    if (task === undefined) return 0;
    const server = this.store.servers.find((s: ServerConfig): boolean => s.id === task.serverId);
    if (server === undefined) return 0;
    let token = '';
    try { token = await this.store.tokenFor(server); } catch (_) { return 0; }
    let canceled = 0;
    try {
      const client = new OpenListClient(server.address, token);
      const undone = await client.listTasks('undone');
      const matches = matchServerTasks(task, this.store.bindingsForTask(taskId), undone, []);
      for (const m of matches) {
        try { await client.cancelTask(m.info.id); canceled++; } catch (_) {}
      }
    } catch (_) {}
    if (canceled > 0) await this.refreshTaskProgress(taskId).catch(() => null);
    bumpRevision();
    return canceled;
  }

  // ---- 第十六轮：通知栏进度（实况窗未接入 → 系统进度通知降级，如实标注） ----

  private samplerFor(taskId: string): SpeedSampler {
    let sampler = this.speedSamplers.get(taskId);
    if (sampler === undefined) {
      sampler = new SpeedSampler();
      this.speedSamplers.set(taskId, sampler);
    }
    return sampler;
  }

  // 第二十二轮：采样时间戳用单调时钟（开机以来毫秒）—— 不用墙钟 Date.now()（会被改系统时间影响），
  // 也绝不用「名义 1 秒间隔」。
  private monotonicNow(): number {
    try {
      return Math.round(systemDateTime.getUptime(systemDateTime.TimeType.STARTUP));
    } catch (_) {
      return Date.now();
    }
  }

  // 第十八轮：开始一次新运行 → 曲线从新采样开始（旧的采样与曲线都清掉，不接上一次）。
  resetSpeedSampling(taskId: string): void {
    this.speedSamplers.delete(taskId);
  }

  // 第二十二轮：重进详情 → 下一次观测只当基线（曲线在这里断线）：
  // 不把「离开这段时间」的累计字节差摊成速度。曲线历史仍保留（近 3 分钟窗口照画）。
  beginSpeedSession(taskId: string): void {
    const sampler = this.speedSamplers.get(taskId);
    if (sampler !== undefined) sampler.breakSegment();
  }

  // 第二十二轮：速度采样唯一入口（live 快照与 server-driven 快照共用同一个 SpeedSampler）。
  //   · at = 单调时钟；bytes = snapshot.syncedBytes（跳过不计 / 已完成只算一次 / 进行中按百分比折算）；
  //   · 首次观测只做基线，不产生速度点；间隔异常拉长 / 字节回退 / 不可能增量 → 重置基线并断线；
  //   · 瞬时（绿线）= 最近 3 个有效原始速度的中位数；平均（蓝线）= 近 3 分钟滚动平均；
  //   · ETA = 本次总剩余字节 ÷ 近 3 分钟滚动平均（样本足够时），否则 ETA_UNKNOWN（估算中）。
  private recordSpeedSample(snapshot: RunSnapshot): void {
    const id = snapshot.taskId;
    if (id.length === 0) return;
    const sampler = this.samplerFor(id);
    const at = this.monotonicNow();
    if (snapshot.paused || snapshot.stopRequested) {
      // 暂停 / 停止：停止采样，速度归零，ETA 交回「估算中」（页面在暂停态显示「已暂停」）。
      sampler.breakSegment();
      snapshot.speedAvg = 0;
      snapshot.speedNow = 0;
      snapshot.etaSeconds = ETA_UNKNOWN;
      snapshot.etaAt = at;
      return;
    }
    const sampling = snapshot.phase === 'copying' || snapshot.phase === 'waiting'
      || snapshot.phase === 'retrying';
    if (!sampling) return;
    const r: SpeedSampleResult = sampler.record(at, snapshot.syncedBytes, snapshot.remainingBytes);
    if (!r.accepted && r.reason.length > 0 && r.reason !== 'baseline') {
      // 只记原因码（baseline / same-time / too-close / gap / backward / jump），绝不记服务器地址 / Token。
      console.info(`[speed] sample not accepted: ${r.reason}`);
    }
    snapshot.speedAvg = r.avg;
    snapshot.speedNow = r.hasInstant ? r.instant : 0;
    if (snapshot.serverDriven) snapshot.speedEstimated = true;
    snapshot.etaAt = at;
    snapshot.etaSeconds = r.sufficient ? SpeedEstimator.etaSeconds(snapshot.remainingBytes, r.avg) : ETA_UNKNOWN;
  }

  // 详情页「速度曲线」的数据源（近 3 分钟，无数据返回空数组 → 不画假线）。
  // 点来自 SpeedSampler：at / now / avg / gap（gap=true → 断线）。
  speedSamplesFor(taskId: string): SpeedSample[] {
    const sampler = this.speedSamplers.get(taskId);
    if (sampler === undefined) return [];
    const pts = sampler.pointsCopy();
    const out: SpeedSample[] = [];
    for (const p of pts) out.push({ at: p.at, avg: p.avg, now: p.now, gap: p.gap });
    return out;
  }

  private ensureTemplateSupport(): void {
    if (this.templateChecked) return;
    this.templateChecked = true;
    notificationManager.isSupportTemplate('downloadTemplate').then((supported: boolean) => {
      this.progressTemplateSupported = supported;
    }).catch(() => {});
  }

  private buildNotificationWant(params: Record<string, Object>, requestCode: number): Promise<WantAgent | null> {
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: 'com.molisync.app',
          abilityName: 'EntryAbility',
          parameters: params
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: requestCode,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      return wantAgent.getWantAgent(info).then((agent: WantAgent): WantAgent | null => agent).catch((): WantAgent | null => null);
    } catch (_) {
      return Promise.resolve(null);
    }
  }

  private notificationAnyOn(): boolean {
    const s = this.store.settings;
    return s.notifyProgress || s.notifyComplete || s.notifyFail;
  }

  // 第十七轮：可观测 —— 权限状态写 AppStorage（设置页/详情页读），最近一次发布结果同样落 AppStorage。
  private setNotifyPermissionState(state: string): void {
    this.notifyPermissionState = state;
    AppStorage.setOrCreate<string>('msNotifyPermission', state);
    AppStorage.setOrCreate<string>('msNotifyPermissionLabel', permissionStateLabel(state));
  }

  private recordNotifyResult(ok: boolean, code: number, kind: string): void {
    const rec: NotifyPublishResult = {
      at: Date.now(), ok: ok, kind: kind, code: code,
      reason: ok ? '成功' : describeNotifyError(code)
    };
    this.lastNotifyResult = rec;
    AppStorage.setOrCreate<string>('msNotifyResultText', notifyResultText(rec));
    AppStorage.setOrCreate<boolean>('msNotifyLastOk', ok);
    // 第十八轮：发布记录真实落盘（重开后设置页仍能看到最近一次成功 / 失败原因 + 时间）。
    this.store.saveNotifyLastResult(rec).catch(() => {});
  }

  notifyPermissionLabel(): string {
    return permissionStateLabel(this.notifyPermissionState);
  }

  notifyResultSummary(): string {
    return notifyResultText(this.lastNotifyResult);
  }

  private async requestNotificationThenPublish(): Promise<void> {
    try { await this.ensureNotificationPermission(); } catch (_) {}
    await this.notifyProgress(this.snapshot);
  }

  // 第十七轮：查一次系统授权状态（不弹窗）—— 回前台 / 设置页刷新用。
  async syncNotificationPermissionState(): Promise<void> {
    try {
      const enabled: boolean = await notificationManager.isNotificationEnabled();
      if (enabled) {
        this.setNotifyPermissionState('granted');
      } else if (this.notifyPermissionState !== 'asking') {
        // 第十八轮：三态准确（已授权 / 未授权 / 已拒绝）；未知 = 还没问过 = 未授权，不再有「未授权（未知）」。
        this.setNotifyPermissionState(resolveNotificationPermissionState(false, this.store.settings.notifyPermissionAsked));
      }
    } catch (_) {}
  }

  // 首次运行请求通知权限。官方：requestEnableNotification 只能弹一次；被拒（1600004）后
  // 只能引导去设置（openNotificationSettingsWithResult），不能反复弹。
  private async ensureNotificationPermission(): Promise<void> {
    try {
      // 第十七轮：先置「等待授权」——结果出来前 notifyProgress 不会抢跑 publish（0.3.0 的并发缺陷）。
      if (this.notifyPermissionState !== 'granted') this.setNotifyPermissionState('asking');
      const enabled: boolean = await notificationManager.isNotificationEnabled();
      const decision = decideNotificationPermission(enabled, this.store.settings.notifyPermissionAsked, this.notificationAnyOn());
      if (decision === 'granted') { this.setNotifyPermissionState('granted'); return; }
      if (decision === 'skip') { this.setNotifyPermissionState('unasked'); return; }
      if (decision === 'hint') { AppStorage.setOrCreate<string>('msNotifyPermission', 'denied'); this.notifyPermissionState = 'denied'; return; }
      if (this.context === undefined) { this.setNotifyPermissionState('unasked'); return; }
      try {
        await notificationManager.requestEnableNotification(this.context);
        this.setNotifyPermissionState('granted');
        this.saveNotifyPermissionAsked();
      } catch (err) {
        const code = (err as BusinessError).code;
        if (isNotificationDeniedCode(code)) {
          // 用户点了拒绝：才落盘「问过了」→ 之后只在 App 内提示去设置，不再弹窗。
          AppStorage.setOrCreate<string>('msNotifyPermission', 'denied');
          this.notifyPermissionState = 'denied';
          this.saveNotifyPermissionAsked();
        } else {
          // 其它错误（context 未就绪 / 调用失败）：不落盘 asked，下次运行可再试；原因要可见。
          this.setNotifyPermissionState(afterPermissionRequest(false));
          this.recordNotifyResult(false, typeof code === 'number' ? code : 0, 'permission');
        }
      }
    } catch (_) {}
  }

  // 只有真正问过（允许 / 明确拒绝 1600004）才落盘；0.3.0 在请求前就写 asked=true 会让后续永远走 hint。
  private saveNotifyPermissionAsked(): void {
    const s = this.store.settings;
    const next: GlobalSettings = {
      whitelistExts: s.whitelistExts.slice(), blacklistExts: s.blacklistExts.slice(),
      notifyComplete: s.notifyComplete, notifyFail: s.notifyFail,
      notifyProgress: s.notifyProgress, notifySound: s.notifySound,
      notifyPermissionAsked: true, motionEnabled: s.motionEnabled, hapticEnabled: s.hapticEnabled
    };
    this.store.saveSettings(next).catch(() => {});
  }

  // 第十八轮：主动拉起系统通知授权（首开 / 升级后首次 / 设置页「开启通知授权」按钮 共用）。
  // 授权成功后，若当前有进行中任务 → 立刻补发进度通知。
  async requestNotificationAuthorization(): Promise<boolean> {
    if (this.context === undefined) return false;
    try {
      const enabled: boolean = await notificationManager.isNotificationEnabled();
      if (enabled) {
        this.setNotifyPermissionState('granted');
        await this.republishActiveProgress();
        return true;
      }
      this.setNotifyPermissionState('asking');
      await notificationManager.requestEnableNotification(this.context);
      this.setNotifyPermissionState('granted');
      this.saveNotifyPermissionAsked();
      await this.republishActiveProgress();
      return true;
    } catch (err) {
      const code: number = (err as BusinessError).code;
      if (isNotificationDeniedCode(code)) {
        this.setNotifyPermissionState('denied');
        this.saveNotifyPermissionAsked();
      } else {
        this.setNotifyPermissionState('unasked');
        this.recordNotifyResult(false, typeof code === 'number' ? code : 0, 'permission');
      }
      return false;
    }
  }

  // 第十八轮：第一次打开 App（及升级后首次、通知未授权时）→ 主动弹系统通知授权请求（像其他软件首开那样）。
  // 同一版本已主动请求过就不再每次启动都弹（设置页「开启通知授权」按钮仍可随时再次拉起）。
  async maybeRequestNotificationOnFirstOpen(): Promise<void> {
    try {
      const enabled: boolean = await notificationManager.isNotificationEnabled();
      this.setNotifyPermissionState(resolveNotificationPermissionState(enabled, this.store.settings.notifyPermissionAsked));
      if (!this.notificationAnyOn()) return;
      if (!shouldRequestNotificationOnLaunch(enabled, APP_VERSION_NAME, this.store.notifyLaunchPromptVersion)) return;
      await this.store.saveNotifyLaunchPromptVersion(APP_VERSION_NAME).catch(() => {});
      await this.requestNotificationAuthorization();
    } catch (_) {
      // 系统授权状态查询本身失败时，不要卡在「等待授权」— 回到未授权（仍可在设置页点「开启通知授权」再拉起）。
      if (this.notifyPermissionState === 'asking') this.setNotifyPermissionState('unasked');
    }
  }

  // 第十八轮：App 启动（store 就绪）→ 恢复落盘的通知发布记录 → 同步权限三态 → 首开主动请求授权。
  async onAppLaunch(): Promise<void> {
    if (!this.hasPrivacyConsent()) return;
    this.restoreNotifyLastResult();
    // 第十八轮：同步先占「等待授权」→ 并发的 refreshAllTaskProgress 不会把「未授权」当作可发布而抢跑打 1600004。
    if (this.notifyPermissionState !== 'granted') this.setNotifyPermissionState('asking');
    await this.syncNotificationPermissionState();
    await this.maybeRequestNotificationOnFirstOpen();
  }

  private restoreNotifyLastResult(): void {
    const rec = this.store.notifyLastResult;
    if (rec === null || rec === undefined) return;
    this.lastNotifyResult = rec;
    AppStorage.setOrCreate<string>('msNotifyResultText', notifyResultText(rec));
    AppStorage.setOrCreate<boolean>('msNotifyLastOk', rec.ok === true);
  }

  async openNotificationSettings(): Promise<void> {
    if (this.context === undefined) return;
    try {
      const result = await notificationManager.openNotificationSettingsWithResult(this.context);
      const state = result !== undefined && result.notificationEnabled === true ? 'granted' : 'denied';
      this.setNotifyPermissionState(state);
      if (state === 'granted') await this.republishActiveProgress();
    } catch (_) {}
  }

  // 用户去系统设置把通知打开后：立刻把当前进行中的进度通知补发出来（同一条 id 更新）。
  async republishActiveProgress(): Promise<void> {
    if (!this.snapshot.active) return;
    this.progressNotifyMemory = null;
    this.lastNotifyPhase = '';
    this.lastNotifyPaused = false;
    await this.notifyProgress(this.snapshot).catch(() => {});
  }

  // 常驻进度通知：同一条 id=1001；内容没变不发、变化也至少间隔 1.2s（防刷屏）；
  // 点通知进详情（wantAgent）；通知带暂停 / 停止按钮（点后进 App 内同样的二次确认）。
  private async notifyProgress(snapshot: RunSnapshot, force: boolean = false): Promise<void> {
    if (!this.store.settings.notifyProgress) return;
    // 第十七轮：权限被拒 / 等待授权时不白打 publish（0.3.0 每次都失败 1600004 又被 catch 吞掉）。
    if (permissionBlocksPublish(this.notifyPermissionState)) {
      if (this.lastNotifyResult === null || this.lastNotifyResult.kind !== 'blocked') {
        this.recordNotifyResult(false, 1600004, 'blocked');
      }
      return;
    }
    if (this.notifyPermissionState === 'asking') return;
    const now = Date.now();
    const changed = snapshot.phase !== this.lastNotifyPhase || snapshot.paused !== this.lastNotifyPaused;
    if (!shouldPublishProgress(this.progressNotifyMemory, snapshot, now, PROGRESS_NOTIFY_MIN_INTERVAL_MS, force || changed)) return;
    if (!force && !changed && now - this.lastNotifyFailAt < PROGRESS_NOTIFY_MIN_INTERVAL_MS) return;
    const key: string = progressNotificationKey(snapshot);
    const spec: ProgressNotificationSpec = buildProgressNotification(snapshot);
    const pauseParams: Record<string, Object> = {};
    pauseParams['molisyncNotifyAction'] = NOTIFY_ACTION_PAUSE;
    pauseParams['molisyncNotifyTaskId'] = spec.taskId;
    const pauseAgent = await this.buildNotificationWant(pauseParams, NOTIFY_REQUEST_CODE_PAUSE);
    const stopParams: Record<string, Object> = {};
    stopParams['molisyncNotifyAction'] = NOTIFY_ACTION_STOP;
    stopParams['molisyncNotifyTaskId'] = spec.taskId;
    const stopAgent = await this.buildNotificationWant(stopParams, NOTIFY_REQUEST_CODE_STOP);
    const openParams: Record<string, Object> = {};
    openParams['molisyncOpenTaskId'] = spec.taskId;
    const openAgent = await this.buildNotificationWant(openParams, NOTIFY_REQUEST_CODE_OPEN_TASK);
    const buttons: notificationManager.NotificationActionButton[] = [];
    if (pauseAgent !== null) buttons.push({ title: '暂停', wantAgent: pauseAgent });
    if (stopAgent !== null) buttons.push({ title: '停止', wantAgent: stopAgent });
    const request: notificationManager.NotificationRequest = {
      id: PROGRESS_NOTIFICATION_ID,
      notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
      isAlertOnce: true,
      updateOnly: false,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: spec.title, text: spec.text, additionalText: spec.additionalText }
      }
    };
    if (openAgent !== null) request.wantAgent = openAgent;
    if (buttons.length > 0) request.actionButtons = buttons;
    this.ensureTemplateSupport();
    if (this.progressTemplateSupported) {
      const data: Record<string, Object> = {};
      data['title'] = spec.title;
      data['fileName'] = spec.fileName;
      data['progressValue'] = spec.percent;
      request.template = { name: 'downloadTemplate', data: data };
    }
    try {
      await notificationManager.publish(request);
      this.progressNotifyMemory = { key: key, at: now };
      this.lastNotifyPhase = snapshot.phase;
      this.lastNotifyPaused = snapshot.paused;
      this.lastNotifyFailAt = 0;
      this.recordNotifyResult(true, 0, 'progress');
    } catch (err) {
      // 失败不写 memory（否则同一内容永远不会再试）；把失败原因时间写进设置页。
      this.lastNotifyFailAt = now;
      const code: number = (err as BusinessError).code;
      this.recordNotifyResult(false, typeof code === 'number' ? code : 0, 'progress');
    }
  }

  private async publishFinishedSpec(spec: FinishedNotificationSpec, wantParams: Record<string, Object>,
    requestCode: number): Promise<void> {
    const agent = await this.buildNotificationWant(wantParams, requestCode);
    const request: notificationManager.NotificationRequest = {
      id: DONE_NOTIFICATION_ID,
      notificationSlotType: notificationManager.SlotType.OTHER_TYPES,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: spec.title, text: spec.text, additionalText: spec.additionalText }
      }
    };
    if (agent !== null) request.wantAgent = agent;
    try {
      await notificationManager.publish(request);
      this.recordNotifyResult(true, 0, 'finished');
    } catch (err) {
      const code: number = (err as BusinessError).code;
      this.recordNotifyResult(false, typeof code === 'number' ? code : 0, 'finished');
    }
  }

  private notifyFinished(record: RunRecord): void {
    notificationManager.cancel(PROGRESS_NOTIFICATION_ID).catch(() => {});
    this.progressNotifyMemory = null;
    this.lastNotifyPhase = '';
    this.lastNotifyPaused = false;
    if (!shouldPublishFinished(this.store.settings, record.result)) return;
    const spec = buildFinishedNotification(summaryFromRecord(record));
    const wantParams: Record<string, Object> = {};
    wantParams['molisyncRecordId'] = spec.recordId;
    if (spec.retry) wantParams['molisyncRetryFailed'] = '1';
    const code = spec.retry ? NOTIFY_REQUEST_CODE_RETRY : NOTIFY_REQUEST_CODE_FINISHED;
    this.publishFinishedSpec(spec, wantParams, code).catch(() => {});
  }

  // 监控型边界：App 被杀后通知不再更新（服务器继续传）；重开 App 后对账发现已结束 → 补发结果通知。
  private maybeNotifyReopenedResult(wasActive: boolean, snapshot: RunSnapshot): void {
    if (!wasActive) return;
    if (snapshot.active || snapshot.phase !== 'finished' || snapshot.result.length === 0) return;
    if (!shouldPublishFinished(this.store.settings, snapshot.result)) return;
    notificationManager.cancel(PROGRESS_NOTIFICATION_ID).catch(() => {});
    const spec = buildFinishedNotification(summaryFromSnapshot(snapshot));
    spec.additionalText = spec.additionalText + '（重开 App 后补发）';
    const wantParams: Record<string, Object> = {};
    wantParams['molisyncOpenTaskId'] = snapshot.taskId;
    if (spec.retry) wantParams['molisyncRetryFailed'] = '1';
    this.publishFinishedSpec(spec, wantParams, NOTIFY_REQUEST_CODE_REOPEN_RESULT).catch(() => {});
  }
}

export const runtime: RunManager = new RunManager();

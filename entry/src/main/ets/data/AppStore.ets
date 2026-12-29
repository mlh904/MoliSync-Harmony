import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { ServerConfig, SyncTask, RunRecord, GlobalSettings, ActiveRunState, ServerTaskBinding, RunSnapshot,
  RunScope, defaultSettings, normalizeSettings, cloneTask, compactSnapshot } from '../model/Models';
import { SecretStore } from './SecretStore';
import { NotifyPublishResult } from '../model/NotificationModel';

export interface ServerDraft {
  id: string;
  name: string;
  address: string;
  token: string;
}

export interface ProgressSnapEntry {
  taskId: string;
  snapshot: RunSnapshot;
}

const MAX_RECORDS: number = 30;
const MAX_RECORD_ITEMS: number = 4000;
const MAX_RECORD_LOGS: number = 800;

export class AppStore {
  private prefs?: preferences.Preferences;
  servers: ServerConfig[] = [];
  activeServerId: string = '';
  tasks: SyncTask[] = [];
  records: RunRecord[] = [];
  settings: GlobalSettings = defaultSettings();
  activeRun: ActiveRunState | null = null;
  // 第十一轮：被「忽略」的未完成运行记录 ID（按 runId 落盘，同一条记录永不再弹横幅）。
  ignoredRunIds: string[] = [];
  // 第七轮（监控型架构）：本地只额外保存「服务器任务 ID 映射」与「最近进度快照」。
  serverTasks: ServerTaskBinding[] = [];
  progressSnaps: ProgressSnapEntry[] = [];
  // 第十四轮：每个任务「本次运行」的作用域（本次下发数 + 本次运行的服务器任务 ID 集合）。
  runScopes: RunScope[] = [];
  // 第十八轮：上次首开/升级后首次主动请求通知授权的版本号 + 最近一次通知发布结果（真实落盘）。
  notifyLaunchPromptVersion: string = '';
  notifyLastResult: NotifyPublishResult | null = null;
  // 第二十轮：已同意的隐私说明版本（空 = 从未同意 → 首次启动隐私弹窗，同意前不联网）。
  privacyConsentVersion: string = '';

  async init(context: common.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(context, { name: 'molisync_store' });
    const rawServers = await this.prefs.get('servers', '[]') as string;
    try { this.servers = JSON.parse(rawServers) as ServerConfig[]; } catch (_) { this.servers = []; }
    const rawTasks = await this.prefs.get('tasks', '[]') as string;
    try { this.tasks = JSON.parse(rawTasks) as SyncTask[]; } catch (_) { this.tasks = []; }
    const rawRecords = await this.prefs.get('records', '[]') as string;
    try { this.records = JSON.parse(rawRecords) as RunRecord[]; } catch (_) { this.records = []; }
    const rawSettings = await this.prefs.get('settings', '') as string;
    if (rawSettings.length > 0) {
      try { this.settings = normalizeSettings(JSON.parse(rawSettings) as GlobalSettings); } catch (_) { this.settings = defaultSettings(); }
    } else {
      this.settings = defaultSettings();
    }
    const rawActive = await this.prefs.get('activeRun', '') as string;
    if (rawActive.length > 0) {
      try { this.activeRun = JSON.parse(rawActive) as ActiveRunState; } catch (_) { this.activeRun = null; }
    }
    const rawIgnored = await this.prefs.get('ignoredRunIds', '[]') as string;
    try {
      const parsed = JSON.parse(rawIgnored) as string[];
      this.ignoredRunIds = Array.isArray(parsed) ? parsed : [];
    } catch (_) { this.ignoredRunIds = []; }
    const rawBindings = await this.prefs.get('serverTasks', '[]') as string;
    try { this.serverTasks = JSON.parse(rawBindings) as ServerTaskBinding[]; } catch (_) { this.serverTasks = []; }
    const rawSnaps = await this.prefs.get('progressSnaps', '[]') as string;
    try { this.progressSnaps = JSON.parse(rawSnaps) as ProgressSnapEntry[]; } catch (_) { this.progressSnaps = []; }
    const rawScopes = await this.prefs.get('runScopes', '[]') as string;
    try { this.runScopes = JSON.parse(rawScopes) as RunScope[]; } catch (_) { this.runScopes = []; }
    this.notifyLaunchPromptVersion = await this.prefs.get('notifyLaunchPromptVersion', '') as string;
    const rawLastNotify = await this.prefs.get('notifyLastResult', '') as string;
    if (rawLastNotify.length > 0) {
      try { this.notifyLastResult = JSON.parse(rawLastNotify) as NotifyPublishResult; } catch (_) { this.notifyLastResult = null; }
    }
    this.privacyConsentVersion = await this.prefs.get('privacyConsentVersion', '') as string;
    this.activeServerId = await this.prefs.get('activeServerId', '') as string;
    if (!this.servers.some((s: ServerConfig): boolean => s.id === this.activeServerId)) {
      this.activeServerId = this.servers.length > 0 ? this.servers[0].id : '';
    }
  }

  private async flush(): Promise<void> {
    if (this.prefs) await this.prefs.flush();
  }

  private async persistServers(): Promise<void> {
    if (!this.prefs) return;
    await this.prefs.put('servers', JSON.stringify(this.servers));
    await this.prefs.put('activeServerId', this.activeServerId);
    await this.flush();
  }

  private async persistTasks(): Promise<void> {
    if (!this.prefs) return;
    await this.prefs.put('tasks', JSON.stringify(this.tasks));
    await this.flush();
  }

  activeServer(): ServerConfig | undefined {
    return this.servers.find((s: ServerConfig): boolean => s.id === this.activeServerId);
  }

  serverName(id: string): string {
    const found = this.servers.find((s: ServerConfig): boolean => s.id === id);
    if (found !== undefined) return found.name;
    return '未选择服务器';
  }

  async tokenFor(server: ServerConfig): Promise<string> {
    return await SecretStore.get(server.credentialId);
  }

  async saveServer(draft: ServerDraft): Promise<ServerConfig> {
    const old = draft.id.length > 0 ? this.servers.find((s: ServerConfig): boolean => s.id === draft.id) : undefined;
    const id = old !== undefined ? old.id : util.generateRandomUUID(true);
    const credentialId = util.generateRandomUUID(true);
    await SecretStore.put(credentialId, draft.token);
    const name = draft.name.trim().length > 0 ? draft.name.trim() : 'OpenList 服务器';
    const server: ServerConfig = {
      id: id, name: name, address: draft.address, credentialId: credentialId,
      createdAt: old !== undefined ? old.createdAt : Date.now()
    };
    const next: ServerConfig[] = [];
    let replaced = false;
    for (const s of this.servers) {
      if (s.id === id) { next.push(server); replaced = true; } else { next.push(s); }
    }
    if (!replaced) next.push(server);
    const previous = this.servers;
    this.servers = next;
    this.activeServerId = id;
    try {
      await this.persistServers();
    } catch (_) {
      this.servers = previous;
      await SecretStore.remove(credentialId).catch(() => {});
      throw new Error('保存服务器失败，请重试');
    }
    if (old !== undefined) await SecretStore.remove(old.credentialId).catch(() => {});
    return server;
  }

  async deleteServer(id: string): Promise<void> {
    const target = this.servers.find((s: ServerConfig): boolean => s.id === id);
    if (target === undefined) return;
    const nextServers = this.servers.filter((s: ServerConfig): boolean => s.id !== id);
    const nextTasks = this.tasks.filter((t: SyncTask): boolean => t.serverId !== id);
    this.servers = nextServers;
    this.tasks = nextTasks;
    if (this.activeServerId === id) this.activeServerId = nextServers.length > 0 ? nextServers[0].id : '';
    await this.persistServers();
    await this.persistTasks();
    await SecretStore.remove(target.credentialId).catch(() => {});
  }

  async setActiveServer(id: string): Promise<void> {
    if (!this.servers.some((s: ServerConfig): boolean => s.id === id)) return;
    this.activeServerId = id;
    await this.persistServers();
  }

  async saveTask(task: SyncTask): Promise<void> {
    const copy = cloneTask(task);
    const next: SyncTask[] = [];
    let replaced = false;
    for (const t of this.tasks) {
      if (t.id === copy.id) { next.push(copy); replaced = true; } else { next.push(t); }
    }
    if (!replaced) next.push(copy);
    this.tasks = next;
    await this.persistTasks();
  }

  async deleteTask(id: string): Promise<void> {
    this.tasks = this.tasks.filter((t: SyncTask): boolean => t.id !== id);
    this.serverTasks = this.serverTasks.filter((b: ServerTaskBinding): boolean => b.taskId !== id);
    this.progressSnaps = this.progressSnaps.filter((e: ProgressSnapEntry): boolean => e.taskId !== id);
    this.runScopes = this.runScopes.filter((r: RunScope): boolean => r.taskId !== id);
    await this.persistTasks();
    await this.persistRunScopes();
    await this.persistServerTasks();
    await this.persistProgressSnaps();
  }

  // ---- 第七轮：服务器任务 ID 映射（提交新批次后立刻落盘，App 随即被杀也能找回） ----
  bindingsForTask(taskId: string): ServerTaskBinding[] {
    return this.serverTasks.filter((b: ServerTaskBinding): boolean => b.taskId === taskId);
  }

  async addServerBindings(bindings: ServerTaskBinding[]): Promise<void> {
    if (bindings.length === 0) return;
    const map = new Map<string, ServerTaskBinding>();
    for (const b of this.serverTasks) map.set(b.tid, b);
    for (const b of bindings) map.set(b.tid, b);
    const merged: ServerTaskBinding[] = [];
    for (const b of Array.from(map.values())) merged.push(b);
    this.serverTasks = merged.length > 2000 ? merged.slice(merged.length - 2000) : merged;
    await this.persistServerTasks();
  }

  async removeServerBindings(taskId: string): Promise<void> {
    this.serverTasks = this.serverTasks.filter((b: ServerTaskBinding): boolean => b.taskId !== taskId);
    await this.persistServerTasks();
  }

  private async persistServerTasks(): Promise<void> {
    if (!this.prefs) return;
    try {
      await this.prefs.put('serverTasks', JSON.stringify(this.serverTasks));
      await this.flush();
    } catch (_) {}
  }

  // ---- 第七轮：最近进度快照（只作打开瞬间的占位，随后被服务器查询结果覆盖） ----
  snapshotForTask(taskId: string): RunSnapshot | null {
    const found = this.progressSnaps.find((e: ProgressSnapEntry): boolean => e.taskId === taskId);
    return found !== undefined ? found.snapshot : null;
  }

  async saveProgressSnap(taskId: string, snapshot: RunSnapshot): Promise<void> {
    if (taskId.length === 0) return;
    const compact = compactSnapshot(snapshot);
    const next: ProgressSnapEntry[] = [];
    let replaced = false;
    for (const e of this.progressSnaps) {
      if (e.taskId === taskId) { next.push({ taskId: taskId, snapshot: compact }); replaced = true; }
      else next.push(e);
    }
    if (!replaced) next.push({ taskId: taskId, snapshot: compact });
    this.progressSnaps = next.length > 60 ? next.slice(next.length - 60) : next;
    await this.persistProgressSnaps();
  }

  private async persistProgressSnaps(): Promise<void> {
    if (!this.prefs) return;
    try {
      await this.prefs.put('progressSnaps', JSON.stringify(this.progressSnaps));
      await this.flush();
    } catch (_) {}
  }

  // ---- 第十四轮：本次运行作用域（本次下发数 + 本次运行的服务器任务 ID 集合） ----

  runScopeFor(taskId: string): RunScope | null {
    const found = this.runScopes.find((r: RunScope): boolean => r.taskId === taskId);
    return found !== undefined ? found : null;
  }

  async saveRunScope(scope: RunScope): Promise<void> {
    const next: RunScope[] = [];
    let replaced = false;
    for (const r of this.runScopes) {
      if (r.taskId === scope.taskId) { next.push(scope); replaced = true; } else next.push(r);
    }
    if (!replaced) next.push(scope);
    this.runScopes = next.length > 60 ? next.slice(next.length - 60) : next;
    await this.persistRunScopes();
  }

  private async persistRunScopes(): Promise<void> {
    if (!this.prefs) return;
    try {
      await this.prefs.put('runScopes', JSON.stringify(this.runScopes));
      await this.flush();
    } catch (_) {}
  }

  async setTaskEnabled(id: string, enabled: boolean): Promise<void> {
    const next: SyncTask[] = [];
    for (const t of this.tasks) {
      if (t.id === id) {
        const copy = cloneTask(t);
        copy.enabled = enabled;
        next.push(copy);
      } else {
        next.push(t);
      }
    }
    this.tasks = next;
    await this.persistTasks();
  }

  // Called when a run starts: the card must show "执行中" + the real start time right away
  // (instead of staying "空闲 / 最近运行 从未" until the run finishes or the app dies).
  async markTaskRunStarted(taskId: string, startedAt: number): Promise<void> {
    const next: SyncTask[] = [];
    for (const t of this.tasks) {
      if (t.id === taskId) {
        const copy = cloneTask(t);
        copy.lastRunAt = startedAt;
        copy.lastRunResult = '';
        next.push(copy);
      } else {
        next.push(t);
      }
    }
    this.tasks = next;
    await this.persistTasks();
  }

  async updateTaskRun(taskId: string, lastRunAt: number, lastRunResult: string): Promise<void> {
    const next: SyncTask[] = [];
    for (const t of this.tasks) {
      if (t.id === taskId) {
        const copy = cloneTask(t);
        copy.lastRunAt = lastRunAt;
        copy.lastRunResult = lastRunResult;
        next.push(copy);
      } else {
        next.push(t);
      }
    }
    this.tasks = next;
    await this.persistTasks();
  }

  async appendRecord(record: RunRecord): Promise<void> {
    const trimmed = AppStore.trimRecord(record);
    const next: RunRecord[] = [trimmed];
    for (const r of this.records) {
      if (next.length >= MAX_RECORDS) break;
      next.push(r);
    }
    this.records = next;
    if (!this.prefs) return;
    try {
      await this.prefs.put('records', JSON.stringify(this.records));
      await this.flush();
    } catch (_) {
      // History persistence failure must not hide the finished run from memory.
    }
  }

  private static trimRecord(record: RunRecord): RunRecord {
    const items = record.items.length > MAX_RECORD_ITEMS ? record.items.slice(0, MAX_RECORD_ITEMS) : record.items;
    const logs = record.logs.length > MAX_RECORD_LOGS ? record.logs.slice(0, MAX_RECORD_LOGS) : record.logs;
    const copy: RunRecord = {
      id: record.id, taskId: record.taskId, taskName: record.taskName, serverId: record.serverId,
      startedAt: record.startedAt, endedAt: record.endedAt, durationMs: record.durationMs,
      total: record.total, synced: record.synced, skipped: record.skipped, failed: record.failed,
      deleted: record.deleted, result: record.result, items: items, logs: logs
    };
    return copy;
  }

  // 第二十轮：记录隐私说明同意版本（只有同意后才允许联网）。
  async savePrivacyConsent(version: string): Promise<void> {
    this.privacyConsentVersion = version;
    if (!this.prefs) return;
    await this.prefs.put('privacyConsentVersion', version);
    await this.flush();
  }

  async saveSettings(settings: GlobalSettings): Promise<void> {
    const copy: GlobalSettings = {
      whitelistExts: settings.whitelistExts.slice(), blacklistExts: settings.blacklistExts.slice(),
      notifyComplete: settings.notifyComplete, notifyFail: settings.notifyFail,
      notifyProgress: settings.notifyProgress, notifySound: settings.notifySound,
      notifyPermissionAsked: settings.notifyPermissionAsked,
      motionEnabled: settings.motionEnabled, hapticEnabled: settings.hapticEnabled
    };
    this.settings = copy;
    if (!this.prefs) return;
    await this.prefs.put('settings', JSON.stringify(copy));
    await this.flush();
  }

  async clearRecords(): Promise<void> {
    this.records = [];
    if (!this.prefs) return;
    await this.prefs.put('records', '[]');
    await this.flush();
  }

  // Snapshot of the in-flight run, persisted so the next launch can offer 恢复续跑.
  async saveActiveRun(state: ActiveRunState): Promise<void> {
    this.activeRun = state;
    if (!this.prefs) return;
    try {
      await this.prefs.put('activeRun', JSON.stringify(state));
      await this.flush();
    } catch (_) {
      // Losing a resume hint must never break the running sync.
    }
  }

  async clearActiveRun(): Promise<void> {
    this.activeRun = null;
    if (!this.prefs) return;
    try {
      await this.prefs.put('activeRun', '');
      await this.flush();
    } catch (_) {}
  }

  // ---- 第十一轮：「上次运行未完成」横幅的「忽略」必须持久生效 ----
  // 按运行记录 ID（runId）落盘忽略标记：同一条记录刷新 / 重开 / 轮询都不会再弹。
  isRunIgnored(runId: string): boolean {
    if (runId.length === 0) return false;
    return this.ignoredRunIds.indexOf(runId) >= 0;
  }

  async ignoreRun(runId: string): Promise<void> {
    if (runId.length === 0 || this.ignoredRunIds.indexOf(runId) >= 0) return;
    const next: string[] = this.ignoredRunIds.slice();
    next.push(runId);
    this.ignoredRunIds = next.length > 100 ? next.slice(next.length - 100) : next;
    if (!this.prefs) return;
    try {
      await this.prefs.put('ignoredRunIds', JSON.stringify(this.ignoredRunIds));
      await this.flush();
    } catch (_) {}
  }

  // ---- 第十八轮：通知授权首开标记 / 最近一次通知发布结果，真实落盘（重开后设置页仍能看到） ----
  async saveNotifyLaunchPromptVersion(version: string): Promise<void> {
    this.notifyLaunchPromptVersion = version;
    if (!this.prefs) return;
    try {
      await this.prefs.put('notifyLaunchPromptVersion', version);
      await this.flush();
    } catch (_) {}
  }

  async saveNotifyLastResult(rec: NotifyPublishResult): Promise<void> {
    this.notifyLastResult = rec;
    if (!this.prefs) return;
    try {
      await this.prefs.put('notifyLastResult', JSON.stringify(rec));
      await this.flush();
    } catch (_) {}
  }
}

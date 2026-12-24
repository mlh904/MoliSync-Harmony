import { OpenListClient } from '../api/OpenListClient';
import { OpenListFailure, TaskInfo, FsEntry, FsListResult, isNetworkFailure, isNotFoundFailure, isExistsFailure,
  describeTaskStatus } from '../api/OpenListTypes';
import { SyncTask, RunItem, RunLog, RunSnapshot, RunRecord, ServerTaskBinding, emptySnapshot, cloneSnapshot, cloneItem } from '../model/Models';
import { formatSize } from '../model/Format';
import { SyncFileRef, SyncPlan, SyncPlanOptions, PlanEntry, DeleteEntry, CopyBatch, planSync, buildCopyBatches,
  joinRoot, parentRel, baseName, normalizeDirPath, COPY_CHUNK_SIZE, countBatchFiles } from './SyncPlanner';
import { SpeedEstimator, EtaTracker, remainingBytesOf } from './SpeedEstimator';

export type SnapshotSink = (snapshot: RunSnapshot) => void;

// 第七轮：拿到服务器复制任务 ID 的瞬间回调（Runtime 立刻写入 preferences：
// 任务 ID 映射 + 最近进度快照，App 随即被杀也能凭它找回）。
export type BindingSink = (bindings: ServerTaskBinding[]) => Promise<void> | void;

class EngineStopped extends Error {
  constructor() { super('已停止'); }
}

interface ScanResult {
  files: SyncFileRef[];
  dirs: string[];
  missing: boolean;
}

interface TaskBinding {
  tid: string;
  relPath: string;
}

function defaultWait(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => { setTimeout((): void => resolve(), ms); });
}

function clampProgress(value: number): number {
  if (!Number.isFinite(value)) return 0;
  if (value < 0) return 0;
  if (value > 100) return 100;
  return value;
}

const DEFAULT_LINK_TIMEOUT_MS: number = 60000;

export class SyncEngine {
  private client: OpenListClient;
  private task: SyncTask;
  private sink: SnapshotSink;
  private wait: (ms: number) => Promise<void>;
  private pollMs: number;
  private linkTimeoutMs: number;
  private snapshot: RunSnapshot;
  private stopped: boolean = false;
  private pausedFlag: boolean = false;
  private speed: SpeedEstimator = new SpeedEstimator();
  private eta: EtaTracker = new EtaTracker();
  private pausePhase: string = '';
  private itemIndex: Map<string, RunItem> = new Map();
  private onBindings?: BindingSink;

  constructor(client: OpenListClient, task: SyncTask, sink: SnapshotSink,
    wait?: (ms: number) => Promise<void>, pollMs: number = 600,
    linkTimeoutMs: number = DEFAULT_LINK_TIMEOUT_MS, onBindings?: BindingSink) {
    this.client = client;
    this.task = task;
    this.sink = sink;
    this.wait = wait !== undefined ? wait : defaultWait;
    this.pollMs = pollMs;
    this.linkTimeoutMs = linkTimeoutMs;
    this.onBindings = onBindings;
    this.snapshot = emptySnapshot(task.id, task.name);
    this.snapshot.runId = SyncEngine.newRunId();
  }

  // 第七轮：提交新批次拿到服务器任务 ID 后，立刻把这些 ID 交给 Runtime 落盘。
  private async persistBindings(bindings: TaskBinding[], dstDir: string): Promise<void> {
    if (this.onBindings === undefined || bindings.length === 0) return;
    const out: ServerTaskBinding[] = [];
    for (const b of bindings) {
      const item = this.findItem(b.relPath);
      out.push({
        tid: b.tid, taskId: this.task.id, relPath: b.relPath,
        size: item !== undefined ? item.size : 0,
        srcPath: joinRoot(this.task.sourcePath, b.relPath), dstPath: dstDir,
        submittedAt: Date.now()
      });
    }
    try {
      await this.onBindings(out);
    } catch (_) {}
  }

  private static newRunId(): string {
    return 'run-' + Date.now() + '-' + Math.floor(Math.random() * 1000000);
  }

  getSnapshot(): RunSnapshot { return this.snapshot; }

  requestStop(): void {
    if (this.stopped) return;
    this.eta.tick(Date.now(), false);
    this.stopped = true;
    this.pausedFlag = false;
    this.snapshot.paused = false;
    this.snapshot.pauseState = '';
    this.snapshot.stopRequested = true;
    this.log('已请求停止：取消全部未完成的服务器端复制任务并结束本次运行', 'warn');
    this.emit();
  }

  // 暂停：停止提交新批次；已提交到 OpenList 的复制任务逐个调 cancel。
  // 取消请求失败时，条目原因会如实写「服务器端仍在传输」，不假装已停。
  requestPause(): void {
    if (this.stopped || this.pausedFlag) return;
    this.eta.tick(Date.now(), false);
    this.pausedFlag = true;
    this.snapshot.paused = true;
    this.snapshot.pauseState = 'pausing';
    this.log('已请求暂停：取消服务器端未完成的复制任务（已完成保留），继续时重新扫描比对后补下发剩余文件', 'warn');
    this.emit();
  }

  // 继续：清掉暂停标记，run() 会重新刷新源/目标目录、重新比对后从剩余文件续跑。
  requestResume(): void {
    if (this.stopped || !this.pausedFlag) return;
    this.eta.tick(Date.now(), false);
    this.pausedFlag = false;
    this.snapshot.paused = false;
    this.snapshot.pauseState = '';
    this.snapshot.pausedAt = 0;
    this.log('已继续：将重新刷新目录并比对后续跑');
    this.emit();
  }

  private async waitWhilePaused(): Promise<void> {
    while (this.pausedFlag && !this.stopped) await this.wait(200);
  }

  private emit(): void {
    this.sink(cloneSnapshot(this.snapshot));
  }

  private log(text: string, level: string = 'info'): void {
    if (this.snapshot.logs.length >= 6000) return;
    const entry: RunLog = { time: Date.now(), level: level, text: text };
    this.snapshot.logs.push(entry);
  }

  private findItem(relPath: string): RunItem | undefined {
    return this.itemIndex.get(relPath);
  }

  private recount(): void {
    let synced = 0; let skipped = 0; let failed = 0; let partial = 0;
    let current: RunItem | undefined = undefined;
    let hasByteProgress = false;
    for (const item of this.snapshot.items) {
      if (item.status === 'synced') synced++;
      else if (item.status === 'skipped') skipped++;
      else if (item.status === 'failed' || item.status === 'canceled') failed++;
      else if (item.status === 'copying') {
        partial += clampProgress(item.progress) / 100;
        if (item.progress > 0) hasByteProgress = true;
        if (current === undefined) current = item;
      }
    }
    this.snapshot.synced = synced;
    this.snapshot.skipped = skipped;
    this.snapshot.failed = failed;
    this.snapshot.processed = synced + skipped + failed;
    this.snapshot.percent = this.snapshot.total > 0
      ? Math.round(((synced + skipped + failed + partial) / this.snapshot.total) * 100) : 0;
    if (this.snapshot.percent > 100) this.snapshot.percent = 100;

    // Bytes-based progress + speed / ETA (see sync/SpeedEstimator for the formulas).
    let totalBytes = 0;
    let doneBytes = 0;
    for (const item of this.snapshot.items) {
      if (item.status === 'skipped') continue;
      totalBytes += item.size;
      if (item.status === 'synced') doneBytes += item.size;
      else if (item.status === 'copying') doneBytes += item.size * clampProgress(item.progress) / 100;
    }
    this.snapshot.totalBytes = totalBytes;
    this.snapshot.syncedBytes = Math.round(doneBytes);
    const nowMs = Date.now();
    this.speed.add(doneBytes, nowMs);
    // 瞬时速度：只作展示，永不参与 ETA（第八轮）。
    this.snapshot.speedNow = this.speed.instantSpeed();
    // If the server never reports byte-level progress (progress stays 0 the whole time),
    // fall back to completed-file sizes over elapsed time and flag it as an estimate.
    this.snapshot.speedEstimated = doneBytes > 0 && !hasByteProgress;

    // 第八轮：本次总任务剩余字节 = 所有等待文件大小 + 进行中文件的未传部分（大小 × (1 - 进度)）。
    this.snapshot.remainingBytes = remainingBytesOf(this.snapshot.items);
    // 有效传输时长只在真正复制（copying / retrying 且未暂停/未停止）时累计，扫描/比对/等待不算。
    const transferring = (this.snapshot.phase === 'copying' || this.snapshot.phase === 'retrying')
      && !this.snapshot.paused && !this.snapshot.stopRequested;
    this.eta.tick(nowMs, transferring);
    // 有效速度 = 已传字节 / 有效传输时长（平滑后的平均速度）；样本不足 → 估算中。
    const etaResult = this.eta.update(this.snapshot.remainingBytes, doneBytes, nowMs);
    this.snapshot.speedAvg = etaResult.effectiveSpeed;
    this.snapshot.etaSeconds = etaResult.etaSeconds;
    this.snapshot.etaAt = nowMs;
    if (current !== undefined) {
      this.snapshot.currentFile = baseName(current.relPath);
      this.snapshot.currentPath = current.relPath;
      this.snapshot.currentSize = current.size;
      this.snapshot.currentProgress = clampProgress(current.progress);
    } else {
      this.snapshot.currentFile = '';
      this.snapshot.currentPath = '';
      this.snapshot.currentSize = 0;
      this.snapshot.currentProgress = 0;
    }
  }

  // Wraps a network operation with the "network lost → pause → auto continue" behaviour.
  private async net<T>(operation: () => Promise<T>): Promise<T> {
    while (true) {
      if (this.stopped) throw new EngineStopped();
      try {
        const value = await operation();
        if (this.snapshot.phase === 'paused') {
          this.snapshot.phase = this.pausePhase;
          this.snapshot.pausedMessage = '';
          this.log('网络已恢复，继续执行');
          this.emit();
        }
        return value;
      } catch (error) {
        const failure = error as OpenListFailure;
        if (failure instanceof OpenListFailure && isNetworkFailure(failure)) {
          if (this.snapshot.phase !== 'paused') this.pausePhase = this.snapshot.phase;
          this.snapshot.phase = 'paused';
          this.snapshot.pausedMessage = `网络异常：${failure.message}。等待网络恢复后自动继续…`;
          this.log(`网络异常：${failure.message}（2 秒后自动重试）`, 'warn');
          this.emit();
          await this.wait(2000);
          continue;
        }
        throw failure;
      }
    }
  }

  private applyPlan(plan: SyncPlan): void {
    const items: RunItem[] = [];
    for (const e of plan.copy) {
      items.push({ relPath: e.relPath, size: e.size, status: 'waiting', reason: e.reason, progress: 0, overwrite: e.overwrite });
    }
    for (const e of plan.skipped) {
      items.push({ relPath: e.relPath, size: e.size, status: 'skipped', reason: e.reason, progress: 0, overwrite: false });
    }
    items.sort((a: RunItem, b: RunItem): number => a.relPath < b.relPath ? -1 : (a.relPath > b.relPath ? 1 : 0));
    this.snapshot.items = items;
    this.snapshot.total = items.length;
    this.itemIndex = new Map<string, RunItem>();
    for (const item of items) this.itemIndex.set(item.relPath, item);
    this.recount();
  }

  private async listDirAll(path: string, allowMissing: boolean, refresh: boolean): Promise<FsEntry[] | null> {
    const all: FsEntry[] = [];
    let page = 1;
    while (true) {
      let pageData: FsListResult;
      try {
        pageData = await this.net<FsListResult>(() => this.client.listDir(path, page, 200, refresh));
      } catch (error) {
        const failure = error as OpenListFailure;
        if (allowMissing && failure instanceof OpenListFailure && isNotFoundFailure(failure)) return null;
        throw failure;
      }
      for (const entry of pageData.entries) all.push(entry);
      if (pageData.entries.length === 0) break;
      if (pageData.total > 0) {
        if (all.length >= pageData.total) break;
        page++;
      } else {
        if (pageData.entries.length < 200) break;
        page++;
      }
      if (page > 5000) break;
    }
    return all;
  }

  private async scanTree(root: string, side: string, allowMissing: boolean, refresh: boolean): Promise<ScanResult> {
    const result: ScanResult = { files: [], dirs: [], missing: false };
    const queue: string[] = [''];
    let head = 0;
    this.snapshot.scanSide = side;
    this.snapshot.scannedFiles = 0;
    this.snapshot.scannedDirs = 0;
    this.snapshot.scanningPath = joinRoot(root, '');
    this.emit();
    while (head < queue.length) {
      if (this.stopped) throw new EngineStopped();
      const relDir = queue[head];
      head++;
      const full = joinRoot(root, relDir);
      const entries = await this.listDirAll(full, allowMissing && relDir.length === 0, refresh);
      if (entries === null) {
        result.missing = true;
        return result;
      }
      for (const entry of entries) {
        const childRel = relDir.length === 0 ? entry.name : relDir + '/' + entry.name;
        if (entry.isDir) {
          result.dirs.push(childRel);
          queue.push(childRel);
        } else {
          result.files.push({ relPath: childRel, size: entry.size });
        }
      }
      this.snapshot.scanSide = side;
      this.snapshot.scannedFiles = result.files.length;
      this.snapshot.scannedDirs = result.dirs.length;
      this.snapshot.scanningPath = full;
      this.emit();
    }
    return result;
  }

  private async ensureDirChain(path: string): Promise<void> {
    const norm = normalizeDirPath(path);
    const segments = norm.split('/');
    let cur = '';
    for (const seg of segments) {
      if (seg.length === 0) continue;
      cur = cur + '/' + seg;
      try {
        await this.net<void>(() => this.client.mkdir(cur));
        this.log(`创建目录：${cur}`);
      } catch (error) {
        if (error instanceof EngineStopped) throw error;
        const failure = error as OpenListFailure;
        if (failure instanceof OpenListFailure && isExistsFailure(failure)) continue;
        this.log(`创建目录失败：${cur} — ${failure.message}`, 'warn');
      }
    }
    this.emit();
  }

  private async createMissingDirs(dirs: string[]): Promise<void> {
    for (const rel of dirs) {
      if (this.stopped) throw new EngineStopped();
      const abs = joinRoot(this.task.targetPath, rel);
      try {
        await this.net<void>(() => this.client.mkdir(abs));
        this.log(`创建目录：${abs}`);
      } catch (error) {
        if (error instanceof EngineStopped) throw error;
        const failure = error as OpenListFailure;
        if (failure instanceof OpenListFailure && isExistsFailure(failure)) continue;
        this.log(`创建目录失败：${abs} — ${failure.message}`, 'warn');
      }
    }
    this.emit();
  }

  private async deleteExtras(deletes: DeleteEntry[]): Promise<void> {
    const groups = new Map<string, DeleteEntry[]>();
    const order: string[] = [];
    for (const entry of deletes) {
      const dir = parentRel(entry.relPath);
      let list = groups.get(dir);
      if (list === undefined) { list = []; groups.set(dir, list); order.push(dir); }
      list.push(entry);
    }
    this.log(`删除多余文件：共 ${deletes.length} 个（只删除目标端存在、源端不存在且不在黑名单保护内的文件）`, 'warn');
    for (const entry of deletes) this.log(`  将删除：${entry.relPath}（${formatSize(entry.size)}）`, 'warn');
    this.emit();
    for (const dir of order) {
      if (this.stopped) throw new EngineStopped();
      const group = groups.get(dir) as DeleteEntry[];
      const names: string[] = [];
      for (const entry of group) names.push(baseName(entry.relPath));
      const absDir = joinRoot(this.task.targetPath, dir);
      try {
        await this.net<void>(() => this.client.remove(absDir, names));
        this.snapshot.deleted += names.length;
        this.log(`已删除 ${names.length} 个多余文件：${absDir}`);
      } catch (error) {
        if (error instanceof EngineStopped) throw error;
        const failure = error as OpenListFailure;
        this.log(`删除多余文件失败：${absDir} — ${failure.message}`, 'error');
      }
    }
    this.recount();
    this.emit();
  }

  private matchRelByTaskName(task: TaskInfo, relPaths: string[]): string {
    for (const rel of relPaths) {
      const name = task.name;
      if (name.includes('/' + rel) || name.endsWith(rel) || name.includes(baseName(rel))) return rel;
    }
    return '';
  }

  private async discoverBindings(batch: CopyBatch): Promise<TaskBinding[]> {
    const result: TaskBinding[] = [];
    try {
      const undone = await this.net<TaskInfo[]>(() => this.client.listTasks('undone'));
      for (const info of undone) {
        const rel = this.matchRelByTaskName(info, batch.relPaths);
        if (rel.length > 0) result.push({ tid: info.id, relPath: rel });
      }
    } catch (error) {
      if (error instanceof EngineStopped) throw error;
    }
    return result;
  }

  private async verifyBatch(batch: CopyBatch, names: string[], rels: string[]): Promise<void> {
    await this.wait(this.pollMs);
    let entries: FsEntry[] = [];
    try {
      const listed = await this.listDirAll(batch.dstDir, false, true);
      if (listed !== null) entries = listed;
    } catch (error) {
      if (error instanceof EngineStopped) throw error;
    }
    const sizes = new Map<string, number>();
    for (const entry of entries) {
      if (!entry.isDir) sizes.set(entry.name, entry.size);
    }
    let ok = 0;
    for (let i = 0; i < rels.length; i++) {
      const rel = rels[i];
      const item = this.findItem(rel);
      if (item === undefined) continue;
      const got = sizes.get(names[i]);
      if (got === undefined) {
        item.status = 'failed';
        item.reason = '提交后目标端未出现该文件（服务器未返回任务信息）';
      } else if (got === item.size) {
        item.status = 'synced'; item.progress = 100; item.reason = ''; ok++;
      } else {
        item.status = 'failed';
        item.reason = `目标文件大小 ${got} 与源 ${item.size} 不一致`;
      }
    }
    this.log(`服务器未返回任务信息，已直接校验目标：${ok}/${names.length} 个成功`);
    this.recount();
    this.emit();
  }

  private isTerminal(state: string): boolean {
    return state === 'succeeded' || state === 'errored' || state === 'canceled';
  }

  private isLinkStage(info: TaskInfo): boolean {
    const s = info.status.toLowerCase();
    return s.indexOf('getting src object') === 0;
  }

  private applyTaskState(relPath: string, info: TaskInfo): void {
    const item = this.findItem(relPath);
    if (item === undefined) return;
    if (info.state === 'succeeded') {
      item.status = 'synced'; item.progress = 100; item.reason = '';
    } else if (info.state === 'errored') {
      item.status = 'failed';
      item.reason = info.error.length > 0 ? info.error : '服务器复制任务失败';
    } else if (info.state === 'canceled') {
      item.status = 'canceled';
      item.reason = this.stopped ? '已手动停止' : (this.pausedFlag ? '已暂停：服务器端任务已取消' : '服务器任务已取消');
    } else if (info.state === 'pending') {
      // 第十轮：等待 = 服务器还没开始（OpenList 自己排队），不能显示成「进行中」。
      item.status = 'waiting';
      item.progress = 0;
      item.reason = info.status.length > 0 ? describeTaskStatus(info.status) : '等待服务器执行';
    } else {
      item.status = 'copying';
      item.progress = clampProgress(info.progress);
      // Never show the raw English status in the detail row; the raw text goes to the log.
      item.reason = describeTaskStatus(info.status);
    }
  }

  private findTask(list: TaskInfo[], tid: string): TaskInfo | undefined {
    return list.find((t: TaskInfo): boolean => t.id === tid);
  }

  private async resolveMissing(pending: Map<string, string>): Promise<void> {
    for (const tid of Array.from(pending.keys())) {
      if (this.stopped) break;
      const rel = pending.get(tid);
      if (rel === undefined) continue;
      try {
        const info = await this.net<TaskInfo | null>(() => this.client.taskInfo(tid));
        if (info !== null && this.isTerminal(info.state)) {
          this.applyTaskState(rel, info);
          pending.delete(tid);
        }
      } catch (_) {
        // fall through to target verification
      }
    }
    if (pending.size === 0) return;
    const dirs = new Map<string, string[]>();
    for (const tid of Array.from(pending.keys())) {
      const rel = pending.get(tid);
      if (rel === undefined) continue;
      const dir = parentRel(rel);
      let list = dirs.get(dir);
      if (list === undefined) { list = []; dirs.set(dir, list); }
      list.push(rel);
    }
    for (const dir of Array.from(dirs.keys())) {
      const rels = dirs.get(dir) as string[];
      let entries: FsEntry[] = [];
      try {
        const listed = await this.listDirAll(joinRoot(this.task.targetPath, dir), false, true);
        if (listed !== null) entries = listed;
      } catch (_) {}
      const sizes = new Map<string, number>();
      for (const entry of entries) if (!entry.isDir) sizes.set(entry.name, entry.size);
      for (const rel of rels) {
        const item = this.findItem(rel);
        if (item === undefined) continue;
        const got = sizes.get(baseName(rel));
        if (got !== undefined && got === item.size) { item.status = 'synced'; item.progress = 100; item.reason = ''; }
        else { item.status = 'failed'; item.reason = '无法查询复制任务状态，且目标端未找到匹配文件'; }
      }
    }
    pending.clear();
  }

  // Polls the server-side copy tasks until they settle. On pause/stop every still-pending
  // task is cancelled one by one via POST /api/task/copy/cancel?tid=... If the cancel
  // request fails the item reason says so plainly (server may still be transferring).
  private async pollBindings(bindings: TaskBinding[]): Promise<void> {
    const pending = new Map<string, string>();
    for (const b of bindings) pending.set(b.tid, b.relPath);
    const cancelIssued = new Set<string>();
    const linkSince = new Map<string, number>();
    const statusKeys = new Map<string, string>();
    let missingRounds = 0;
    let interruptRounds = 0;
    while (pending.size > 0) {
      const interrupted = this.pausedFlag || this.stopped;
      if (interrupted) {
        interruptRounds++;
        for (const tid of Array.from(pending.keys())) {
          if (cancelIssued.has(tid)) continue;
          cancelIssued.add(tid);
          try {
            await this.client.cancelTask(tid);
            this.log(`已请求取消服务器端复制任务：${tid}`, 'warn');
          } catch (error) {
            const failure = error as OpenListFailure;
            const message = failure instanceof OpenListFailure ? failure.message : `${error}`;
            const rel = pending.get(tid);
            if (rel !== undefined) {
              const item = this.findItem(rel);
              if (item !== undefined) item.reason = `服务器端仍在传输（取消请求失败：${message}）`;
            }
            this.log(`取消服务器端复制任务失败：${tid} — ${message}；服务器端仍在传输`, 'warn');
          }
        }
        this.recount();
        this.emit();
      }
      await this.wait(this.pollMs);
      let undone: TaskInfo[] = [];
      let done: TaskInfo[] = [];
      try {
        if (this.stopped) {
          // net() refuses new operations once stopped, so poll directly here in order
          // to confirm that the in-flight copy tasks really reached the canceled state.
          undone = await this.client.listTasks('undone');
          done = await this.client.listTasks('done');
        } else {
          undone = await this.net<TaskInfo[]>(() => this.client.listTasks('undone'));
          done = await this.net<TaskInfo[]>(() => this.client.listTasks('done'));
        }
      } catch (error) {
        if (error instanceof EngineStopped) throw error;
        const failure = error as OpenListFailure;
        this.log(`查询复制任务进度失败：${failure.message}`, 'warn');
        if (this.stopped) break;
        continue;
      }
      const now = Date.now();
      let found = 0;
      for (const tid of Array.from(pending.keys())) {
        const rel = pending.get(tid);
        if (rel === undefined) continue;
        const fromUndone = this.findTask(undone, tid);
        const info = fromUndone !== undefined ? fromUndone : this.findTask(done, tid);
        if (info === undefined) continue;
        found++;
        const key = info.state + '|' + info.status + '|' + Math.round(info.progress);
        if (statusKeys.get(tid) !== key) {
          statusKeys.set(tid, key);
          // Raw log keeps the server's original English status.
          this.log(`服务器任务 ${tid} state=${info.state} status=${info.status || '-'} progress=${Math.round(info.progress)}%`);
        }
        if (!interrupted && this.isLinkStage(info)) {
          const since = linkSince.get(tid);
          if (since === undefined) {
            linkSince.set(tid, now);
          } else if (now - since > this.linkTimeoutMs) {
            this.log(`服务器任务 ${tid} 在「${info.status}」停留超过 ${Math.round(this.linkTimeoutMs / 1000)} 秒，判定卡住，请求取消并记为失败`, 'warn');
            try { await this.client.cancelTask(tid); } catch (_) {}
            this.applyTaskState(rel, info);
            const item = this.findItem(rel);
            if (item !== undefined) {
              item.status = 'failed';
              item.progress = 0;
              item.reason = `获取源文件链接超时（服务器长时间停在「${describeTaskStatus(info.status)}」），已取消该任务`;
            }
            pending.delete(tid);
            continue;
          }
        } else {
          linkSince.delete(tid);
        }
        this.applyTaskState(rel, info);
        if (this.isTerminal(info.state)) pending.delete(tid);
      }
      if (found === 0) missingRounds++; else missingRounds = 0;
      this.recount();
      this.emit();
      if (missingRounds >= 3 && pending.size > 0) {
        await this.resolveMissing(pending);
        break;
      }
      if (interrupted && interruptRounds > 20 && pending.size > 0) {
        for (const tid of Array.from(pending.keys())) {
          const rel = pending.get(tid);
          if (rel === undefined) continue;
          const item = this.findItem(rel);
          if (item !== undefined && item.status === 'copying' && item.reason.indexOf('服务器端仍在传输') < 0) {
            item.reason = '已请求取消，但服务器端仍未确认停止（仍在传输）';
          }
        }
        break;
      }
    }
    for (const tid of Array.from(pending.keys())) {
      const rel = pending.get(tid);
      if (rel === undefined) continue;
      const item = this.findItem(rel);
      if (item !== undefined && (item.status === 'copying' || item.status === 'waiting')) {
        item.status = 'canceled';
        item.reason = this.stopped ? '已手动停止' : '已暂停（未能确认服务器端已停止）';
      }
    }
    this.recount();
    this.emit();
  }

  // 第十轮：把全部待复制文件一次性下发给 OpenList。
  // 按源/目标目录分组（buildCopyBatches），同一组的 names[] 一次 /api/fs/copy 批量提交；
  // 单批超过 COPY_CHUNK_SIZE 才分片。手机端不再按并发逐个提交、也不再等一个传完才提交下一个。
  // 每次提交拿到服务器任务 ID 就立刻经 persistBindings 落盘；
  // 某批下发失败只把这一批标为「下发失败」，其余批次照常下发（不整批回滚）。
  private async dispatchBatch(batch: CopyBatch): Promise<TaskBinding[]> {
    if (this.stopped) throw new EngineStopped();
    let names: string[] = batch.names.slice();
    let rels: string[] = batch.relPaths.slice();
    const allBindings: TaskBinding[] = [];
    let resolvedCount = 0;
    let round = 0;

    while (names.length > 0 && round < 5) {
      round++;
      for (const rel of rels) {
        const item = this.findItem(rel);
        if (item !== undefined) item.reason = '已下发给 OpenList，等待服务器执行';
      }
      this.log(`一次性下发：${batch.srcDir} → ${batch.dstDir}，${names.length} 个文件（names[] 批量${batch.overwrite ? '，允许覆盖' : ''}）`);
      this.recount();
      this.emit();

      let tasks: TaskInfo[] = [];
      try {
        tasks = await this.net<TaskInfo[]>(() => this.client.copy(batch.srcDir, batch.dstDir, names, batch.overwrite));
      } catch (error) {
        if (error instanceof EngineStopped) throw error;
        const failure = error as OpenListFailure;
        if (failure instanceof OpenListFailure && isExistsFailure(failure)) {
          // 服务器提示已存在：可能只是这一批里的一个文件冲突。查一次目标目录，把确实已存在且大小一致的文件记为跳过，
          // 其余未冲突的文件继续提交（不因为一个冲突把整批都丢掉）。
          let entries: FsEntry[] = [];
          try {
            const listed = await this.listDirAll(batch.dstDir, true, true);
            if (listed !== null) entries = listed;
          } catch (_) {}
          const sizes = new Map<string, number>();
          for (const e of entries) if (!e.isDir) sizes.set(e.name, e.size);
          // 服务器报错文本通常带冲突文件名（如 "file [a.mp4] exists"）；用它兜底识别。
          const culpritMatch = /\[([^\]]+)\]/.exec(failure.message);
          const culprit = culpritMatch !== null ? culpritMatch[1].trim() : '';
          const remainNames: string[] = [];
          const remainRels: string[] = [];
          let skipped = 0;
          for (let i = 0; i < names.length; i++) {
            const item = this.findItem(rels[i]);
            const got = sizes.get(names[i]);
            const existsByMessage = culprit.length > 0 && names[i] === culprit;
            if (item !== undefined && ((got !== undefined && got === item.size) || existsByMessage)) {
              item.status = 'skipped'; item.progress = 0;
              item.reason = `服务器提示目标已存在，已跳过（${failure.message}）`;
              skipped++;
            } else {
              remainNames.push(names[i]); remainRels.push(rels[i]);
            }
          }
          if (skipped === 0) {
            // 无法确认具体是哪个文件已存在 → 整批按跳过处理（与旧语义一致）
            for (const rel of rels) {
              const item = this.findItem(rel);
              if (item !== undefined) {
                item.status = 'skipped'; item.progress = 0;
                item.reason = `服务器提示目标已存在，已跳过（${failure.message}）`;
              }
            }
            resolvedCount += names.length;
            this.log(`服务器提示目标已存在，按跳过处理：${failure.message}`, 'warn');
            break;
          }
          resolvedCount += skipped;
          this.log(`服务器提示目标已存在：跳过已存在的 ${skipped} 个，其余 ${remainNames.length} 个继续下发`, 'warn');
          names = remainNames; rels = remainRels;
          this.recount();
          this.emit();
          continue;
        }
        const message = failure instanceof OpenListFailure ? failure.message : '下发复制批次失败';
        this.log(`下发批次失败：${message}（${names.length} 个文件未下发，可一键补下发）`, 'error');
        for (const rel of rels) {
          const item = this.findItem(rel);
          if (item !== undefined) {
            item.status = 'failed';
            item.progress = 0;
            item.reason = `下发失败：${message}`;
          }
        }
        this.snapshot.dispatchFailed += names.length;
        this.recount();
        this.emit();
        this.snapshot.dispatchDone += resolvedCount;
        return allBindings;
      }

      const bindings: TaskBinding[] = [];
      if (tasks.length === names.length) {
        for (let i = 0; i < tasks.length; i++) bindings.push({ tid: tasks[i].id, relPath: rels[i] });
      } else if (tasks.length > 0) {
        for (const info of tasks) {
          const rel = this.matchRelByTaskName(info, rels);
          if (rel.length > 0) bindings.push({ tid: info.id, relPath: rel });
        }
      }

      if (bindings.length === 0) {
        const discovered = await this.discoverBindings({ srcDir: batch.srcDir, dstDir: batch.dstDir,
          names: names, relPaths: rels, overwrite: batch.overwrite });
        for (const b of discovered) bindings.push(b);
      }

      if (bindings.length === 0) {
        await this.verifyBatch(batch, names, rels);
        resolvedCount += names.length;
        names = []; rels = [];
        break;
      }

      // 第七轮/第十轮：服务器任务 ID 一拿到就落盘（不等轮询结束）；App 随即被杀也能按 ID 或源/目标路径找回。
      await this.persistBindings(bindings, batch.dstDir);
      for (const b of bindings) allBindings.push(b);
      resolvedCount += names.length;
      names = []; rels = [];
    }

    if (names.length > 0) {
      // 反复提示「已存在」却始终没对上目标文件：剩下的记为失败。
      for (const rel of rels) {
        const item = this.findItem(rel);
        if (item !== undefined) { item.status = 'failed'; item.progress = 0; item.reason = '反复提示目标已存在，未能下发'; }
      }
      this.snapshot.dispatchFailed += names.length;
    }
    this.snapshot.dispatchDone += resolvedCount;
    this.recount();
    this.emit();
    return allBindings;
  }

  // 把「全部」批次在同一个运行动作内依次提交完（不是一个传完再传下一个）：
  // 提交阶段只管下发，不等任何服务器任务完成；提交完才进入只读监控。
  private async dispatchAll(batches: CopyBatch[]): Promise<TaskBinding[]> {
    const all: TaskBinding[] = [];
    for (const batch of batches) {
      if (this.stopped || this.pausedFlag) break;
      const got = await this.dispatchBatch(batch);
      for (const b of got) all.push(b);
    }
    return all;
  }

  private async retryFailed(): Promise<void> {
    const maxRetries = this.task.maxRetries < 0 ? 0 : this.task.maxRetries;
    let attempt = 0;
    while (attempt < maxRetries && !this.stopped && !this.pausedFlag) {
      const failed: RunItem[] = this.snapshot.items.filter((item: RunItem): boolean => item.status === 'failed');
      if (failed.length === 0) break;
      attempt++;
      this.snapshot.phase = 'retrying';
      this.log(`第 ${attempt}/${maxRetries} 次自动重试：${failed.length} 个失败项`, 'warn');
      const entries: PlanEntry[] = [];
      for (const item of failed) {
        item.status = 'waiting'; item.progress = 0; item.reason = `等待第 ${attempt} 次重试`;
        entries.push({ relPath: item.relPath, size: item.size, overwrite: true, reason: '自动重试' });
      }
      this.recount();
      this.emit();
      const batches = buildCopyBatches(entries, this.task.sourcePath, this.task.targetPath, COPY_CHUNK_SIZE);
      this.snapshot.dispatchTotal = countBatchFiles(batches);
      this.snapshot.dispatchDone = 0;
      this.snapshot.dispatchFailed = 0;
      this.snapshot.phase = 'dispatching';
      this.emit();
      const bindings = await this.dispatchAll(batches);
      if (bindings.length > 0) {
        this.snapshot.phase = 'copying';
        this.emit();
        await this.pollBindings(bindings);
      }
      this.recount();
      this.emit();
      if (this.stopped || this.pausedFlag) return;
    }
    if (this.snapshot.phase === 'retrying' || this.snapshot.phase === 'dispatching') {
      if (!this.stopped && !this.pausedFlag) this.snapshot.phase = 'copying';
    }
  }

  private finalize(fatalError: string): RunRecord {
    this.snapshot.active = false;
    this.snapshot.endedAt = Date.now();
    this.recount();
    if (this.stopped) this.snapshot.result = 'stopped';
    else if (fatalError.length > 0 || this.snapshot.failed > 0) this.snapshot.result = 'failed';
    else this.snapshot.result = 'success';
    if (this.snapshot.phase !== 'error') this.snapshot.phase = 'finished';
    if (this.snapshot.result === 'stopped') this.log('已手动停止：未提交的批次不再提交，已完成的文件保留。', 'warn');
    this.log(`运行结束：成功 ${this.snapshot.synced}，跳过 ${this.snapshot.skipped}，失败 ${this.snapshot.failed}，删除 ${this.snapshot.deleted}`);
    this.emit();
    const record: RunRecord = {
      id: this.snapshot.runId,
      taskId: this.snapshot.taskId,
      taskName: this.snapshot.taskName,
      serverId: this.task.serverId,
      startedAt: this.snapshot.startedAt,
      endedAt: this.snapshot.endedAt,
      durationMs: this.snapshot.endedAt - this.snapshot.startedAt,
      total: this.snapshot.total,
      synced: this.snapshot.synced,
      skipped: this.snapshot.skipped,
      failed: this.snapshot.failed,
      deleted: this.snapshot.deleted,
      result: this.snapshot.result,
      items: this.snapshot.items.map((item: RunItem): RunItem => cloneItem(item)),
      logs: this.snapshot.logs.slice()
    };
    return record;
  }

  // One pass = forced refresh of both directory trees → compare → submit.
  // 'paused' returns early so the caller can wait for resume and start a fresh pass.
  private async runPass(): Promise<string> {
    this.snapshot.phase = 'refreshing';
    this.snapshot.scanSide = '源';
    this.snapshot.scannedFiles = 0;
    this.snapshot.scannedDirs = 0;
    this.snapshot.scanningPath = this.task.sourcePath;
    this.emit();
    const source = await this.scanTree(this.task.sourcePath, '源', false, true);
    this.log(`源目录已强制刷新：${source.files.length} 个文件，${source.dirs.length} 个目录`);
    this.snapshot.scannedFiles = 0;
    this.snapshot.scannedDirs = 0;
    this.emit();

    this.snapshot.scanSide = '目标';
    this.emit();
    const target = await this.scanTree(this.task.targetPath, '目标', true, true);
    this.log(`目标目录已强制刷新：${target.files.length} 个文件，${target.dirs.length} 个目录` +
      (target.missing ? '（目标目录尚不存在）' : ''));

    if (this.pausedFlag) return 'paused';
    this.snapshot.phase = 'comparing';
    this.emit();

    const options: SyncPlanOptions = {
      whitelistMode: this.task.whitelistMode,
      whitelistExts: this.task.whitelistExts,
      blacklistExts: this.task.blacklistExts,
      sizeMismatch: this.task.sizeMismatch,
      deleteExtra: this.task.deleteExtra
    };
    const plan = planSync(source.files, target.files, options, source.dirs, target.dirs);
    this.applyPlan(plan);
    let overwriteCount = 0;
    for (const e of plan.copy) if (e.overwrite) overwriteCount++;
    this.log(`比对结果：源文件 ${plan.copy.length + plan.skipped.length} 个；待复制 ${plan.copy.length}（覆盖 ${overwriteCount}）；跳过 ${plan.skipped.length}；多余文件 ${plan.deletes.length}`);
    this.emit();

    if (this.task.deleteExtra && plan.deletes.length > 0) await this.deleteExtras(plan.deletes);

    if (target.missing) await this.ensureDirChain(this.task.targetPath);
    if (plan.missingDirs.length > 0) await this.createMissingDirs(plan.missingDirs);

    if (this.pausedFlag) return 'paused';

    // 第十轮：一次性把全部待复制文件下发给 OpenList（按目录分组 + names[] 批量；超过单批上限才分片）。
    // 提交完就进入只读监控：之后只查服务器任务进度，App 被杀 / 重启都不影响服务器排队传完全部。
    const batches = buildCopyBatches(plan.copy, this.task.sourcePath, this.task.targetPath, COPY_CHUNK_SIZE);
    if (batches.length > 0) {
      this.snapshot.dispatchTotal = countBatchFiles(batches);
      this.snapshot.dispatchDone = 0;
      this.snapshot.dispatchFailed = 0;
      this.snapshot.phase = 'dispatching';
      this.log(`开始一次性下发：${this.snapshot.dispatchTotal} 个文件，共 ${batches.length} 批（按源/目标目录分组，names[] 批量，单批上限 ${COPY_CHUNK_SIZE}）`);
      this.emit();

      const bindings = await this.dispatchAll(batches);
      if (bindings.length > 0) {
        this.snapshot.phase = 'copying';
        this.emit();
        await this.pollBindings(bindings);
      }
      if (this.stopped) return 'stopped';
      if (this.pausedFlag) return 'paused';
    }

    if (!this.stopped && !this.pausedFlag) await this.retryFailed();
    if (this.pausedFlag) return 'paused';
    return 'done';
  }

  async run(): Promise<RunRecord> {
    this.snapshot = emptySnapshot(this.task.id, this.task.name);
    this.snapshot.runId = SyncEngine.newRunId();
    this.snapshot.startedAt = Date.now();
    this.snapshot.active = true;
    this.snapshot.phase = 'refreshing';
    this.stopped = false;
    this.pausedFlag = false;
    this.speed.reset();
    this.eta.reset();
    this.snapshot.pausedAt = 0;
    this.itemIndex = new Map<string, RunItem>();
    this.log(`开始运行「${this.task.name}」`);
    this.log(`源：${this.task.sourcePath} → 目标：${this.task.targetPath}`);
    this.emit();

    let fatalError = '';
    try {
      while (true) {
        const outcome = await this.runPass();
        if (this.stopped) break;
        if (outcome === 'paused') {
          this.snapshot.pauseState = 'paused';
          this.snapshot.pausedAt = Date.now();
          this.eta.tick(Date.now(), false);
          this.log('已暂停：在途服务器任务已处理；点「继续」会重新刷新并比对目录后续跑', 'warn');
          this.emit();
          await this.waitWhilePaused();
          if (this.stopped) break;
          this.snapshot.pausedAt = 0;
          this.log('已继续：重新刷新源/目标目录并比对');
          this.emit();
          continue;
        }
        break;
      }
    } catch (error) {
      if (error instanceof EngineStopped) {
        // handled by finalize (stopped)
      } else if (error instanceof OpenListFailure) {
        fatalError = (error as OpenListFailure).message;
        this.snapshot.phase = 'error';
        this.snapshot.error = fatalError;
        this.log(`运行终止：${fatalError}`, 'error');
      } else if (error instanceof Error) {
        fatalError = (error as Error).message;
        this.snapshot.phase = 'error';
        this.snapshot.error = fatalError;
        this.log(`运行终止：${fatalError}`, 'error');
      } else {
        fatalError = '未知错误';
        this.snapshot.phase = 'error';
        this.snapshot.error = fatalError;
        this.log(`运行终止：${fatalError}`, 'error');
      }
    }
    return this.finalize(fatalError);
  }
}

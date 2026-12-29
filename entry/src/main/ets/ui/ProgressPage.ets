// 执行进度页：可实时查看运行，也可查看一条历史执行记录。
import { pasteboard } from '@kit.BasicServicesKit';
import { runtime, SnapshotListener } from './Runtime';
import { RunSnapshot, RunItem, RunLog, RunRecord, SyncTask, emptySnapshot, snapshotFromRecord, countStatusBuckets, bucketOfStatus, filterRunItems, countRunItems } from '../model/Models';
import { formatSize, formatClock, formatDuration, formatTime, formatLogTime } from '../model/Format';
import { formatEta, ETA_UNKNOWN, singleFileEtaSeconds } from '../sync/SpeedEstimator';
import { classifyFailure, FailureGuide } from '../model/FailureGuide';
import { DetailRowDataSource, StringDataSource } from './LazyItems';
import { itemStatusLabel, itemStatusColor, phaseLabel } from './UiUtil';
import { ServerInProgressProbe } from '../sync/ServerProgress';
import { progressRingData, speedChartPoints, formatSpeedMBps, speedAxisMax,
  speedAxisTicks, speedCurvePeak, hasEnoughSpeedData, speedSampleIntervalMs,
  SPEED_WINDOW_MS, SpeedSample } from '../model/ProgressRingModel';
import { paletteFor } from '../model/ThemeModel';
import { DetailRow, buildDetailRows, countVisibleItems, countFolderRows, toggleCollapsed } from '../model/DetailGroups';
import { PAUSE_CONFIRM_TITLE, PAUSE_CONFIRM_MESSAGE, PAUSE_CONFIRM_NEGATIVE, PAUSE_CONFIRM_POSITIVE,
  STOP_CONFIRM_TITLE, STOP_CONFIRM_MESSAGE, STOP_CONFIRM_NEGATIVE, STOP_CONFIRM_POSITIVE,
  NOTIFY_PERMISSION_HINT } from '../model/NotificationModel';
import { RADIUS_CARD, RADIUS_INNER, SPACE_CARD, SPACE_ROW, FONT_HERO } from '../model/DesignTokens';

interface FailGroup {
  key: string;
  label: string;
  advice: string;
  color: string;
  count: number;
}

const CHART_COLORS: string[] = ['#8A8F98', '#3E7BFA', '#2EA44F', '#E5484D', '#D98A2B'];
// Five exclusive buckets: every item belongs to exactly one (sum === total).
// 跳过 is its own bucket now — it used to be double-counted in 其他.
const CHART_LABELS: string[] = ['等待中', '进行中', '成功', '失败', '跳过'];
const CHART_FILTERS: string[] = ['waiting', 'copying', 'synced', 'failed', 'skipped'];

@Component
export struct ProgressPage {
  @Prop taskId: string = '';
  @Prop recordId: string = '';
  // 第九轮：执行记录页「服务器任务」→ 单独一条未匹配到本机同步任务的 OpenList 复制任务（只读查看）。
  @Prop serverTid: string = '';
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State snap: RunSnapshot = emptySnapshot('', '');
  @State filter: string = 'all';
  @State viewTab: number = 0;
  @State chartReady: boolean = false;
  @State bySize: boolean = false;
  @State failGroups: FailGroup[] = [];
  @State logCount: number = 0;
  @State swipeX: number = 0;
  @State refreshing: boolean = false;
  // 第八轮：筛选后的条数用 @State 记录（ArkUI 的 if 条件只跟踪被读到的状态变量；
  // 之前直接读非状态的 ds.totalCount()，导致「没有符合筛选条件的文件」永远不消失）。
  @State shownCount: number = 0;
  // 第十六轮：文件夹折叠 + 搜索 + 进度环 / 速度曲线 + 深色模式 + 通知权限提示。
  @State collapsedFolders: string[] = [];
  @State searchText: string = '';
  @State groupCount: number = 0;
  @State speedSamples: SpeedSample[] = [];
  @State ringReady: boolean = false;
  @State speedReady: boolean = false;
  @StorageProp('msDarkMode') @Watch('onDarkModeChanged') darkMode: boolean = false;
  @StorageProp('msNotifyPermission') notifyPermission: string = '';
  @StorageLink('msRetryFailedRecord') @Watch('onRetryFailedRecord') retryFailedRecord: string = '';
  @StorageLink('msRetryFailedTaskId') @Watch('onRetryFailedTaskId') retryFailedTaskId: string = '';
  onClose: () => void = () => {};
  private isRecord: boolean = false;
  private swipeArmed: boolean = false;
  private rowsDs: DetailRowDataSource = new DetailRowDataSource();
  private logDs: StringDataSource = new StringDataSource();
  private ringSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private ringCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.ringSettings);
  private speedSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private speedCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.speedSettings);
  private listener: SnapshotListener = (snapshot: RunSnapshot): void => { this.handleSnapshot(snapshot); };
  private chartSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private chartCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.chartSettings);
  private lastPaint: number = 0;

  aboutToAppear(): void {
    if (this.serverTid.length > 0) {
      // 第九轮：只看这一条服务器复制任务（只读查询，不扫描 / 不提交 / 不取消）。
      const view = runtime.serverTaskViewFor(this.serverTid);
      if (view !== null) this.snap = view.snapshot;
      this.refreshServerTaskView();
    } else if (this.recordId.length > 0) {
      this.isRecord = true;
      const record = runtime.store.records.find((r: RunRecord): boolean => r.id === this.recordId);
      if (record !== undefined) this.snap = snapshotFromRecord(record);
    } else {
      if (runtime.snapshot.taskId === this.taskId && !runtime.snapshot.serverDriven) {
        this.snap = runtime.snapshot;
      } else {
        // 第七轮：先用「最近进度快照」占位（打开瞬间不空白、不归零），随后被服务器查询结果覆盖。
        const task = runtime.store.tasks.find((t: SyncTask): boolean => t.id === this.taskId);
        const cached = runtime.store.snapshotForTask(this.taskId);
        if (cached !== null) this.snap = cached;
        else if (runtime.snapshot.taskId === this.taskId) this.snap = runtime.snapshot;
        else this.snap = emptySnapshot(this.taskId, task !== undefined ? task.name : '');
      }
      runtime.addListener(this.listener);
      // 进入作业详情：主动向 OpenList 查询复制任务进度（undone/done）。
      this.refreshFromServer();
    }
    if (this.recordId.length === 0 && this.serverTid.length === 0) {
      // 第二十二轮：重进详情 → 下一次观测只当基线（曲线在该处断线），不把离开这段的空档摊成速度。
      const sid = this.snap.taskId.length > 0 ? this.snap.taskId : this.taskId;
      if (sid.length > 0) runtime.beginSpeedSession(sid);
    }
    this.speedSamples = runtime.speedSamplesFor(this.snap.taskId.length > 0 ? this.snap.taskId : this.taskId).slice();
    this.pushSpeedSample(this.snap);
    this.refreshItems();
    this.refreshLogs();
    this.refreshFailGroups();
    this.drawChart();
    this.drawRing();
    this.drawSpeedChart();
    this.maybeAutoRetry();
  }

  // 第九轮：「服务器任务」详情只读刷新（仍然只查 undone/done）。
  private refreshServerTaskView(): void {
    if (this.serverTid.length === 0) return;
    this.refreshing = true;
    runtime.refreshServerTaskView(this.serverTid).then((fresh: RunSnapshot | null): void => {
      if (fresh !== null) {
        this.snap = fresh;
        this.pushSpeedSample(fresh);
        this.refreshItems();
        this.refreshLogs();
        this.refreshFailGroups();
        this.drawChart();
        this.drawRing();
        this.drawSpeedChart();
      }
      this.refreshing = false;
    }).catch((): void => { this.refreshing = false; });
  }

  // 第七轮：下拉刷新 / 右上角刷新按钮 / 进入详情 → 主动向服务器查询。
  // 第九轮：刷新按钮「只刷新进度查询」——只调 runtime.refreshTaskProgress（listTasks undone/done），
  // 不扫描目录、不重新提交、不取消服务器任务。
  private refreshFromServer(): void {
    if (this.recordId.length > 0) return;
    if (this.serverTid.length > 0) { this.refreshServerTaskView(); return; }
    if (runtime.isRunning(this.taskId)) return;
    this.refreshing = true;
    runtime.refreshTaskProgress(this.taskId).then((fresh: RunSnapshot | null): void => {
      if (fresh !== null && fresh.taskId === this.taskId) {
        this.snap = fresh;
        this.pushSpeedSample(fresh);
        this.refreshItems();
        this.refreshLogs();
        this.refreshFailGroups();
        this.drawChart();
        this.drawRing();
        this.drawSpeedChart();
      }
      this.refreshing = false;
    }).catch((): void => { this.refreshing = false; });
  }

  private hasServerUnfinished(): boolean {
    for (const item of this.snap.items) {
      if (item.status === 'copying' || item.status === 'waiting') return true;
    }
    return false;
  }

  // 停止 = 取消服务器端未完成任务（与第六轮状态机一致：停止后写记录/状态，可再次运行续上）。
  private confirmCancelServer(): void {
    AlertDialog.show({
      title: '取消服务器端未完成任务？',
      message: '停止 = 取消 OpenList 服务器上所有未完成（等待中/进行中）的复制任务（已完成文件保留）；暂停 = 取消未完成的服务器端复制任务（已完成保留），之后可点「继续」重新扫描比对并补下发剩余文件。',
      autoCancel: true,
      primaryButton: { value: '不取消', action: () => {} },
      secondaryButton: { value: '取消服务器任务', fontColor: '#E5484D', action: () => {
        runtime.cancelServerTasks(this.taskId).then((n: number): void => {
          try { this.getUIContext().getPromptAction().showToast({ message: `已请求取消 ${n} 个服务器端未完成任务` }); } catch (_) {}
        }).catch(() => {});
      } }
    });
  }

  aboutToDisappear(): void {
    runtime.removeListener(this.listener);
  }

  private handleSnapshot(snapshot: RunSnapshot): void {
    if (snapshot.taskId !== this.taskId) return;
    const now = Date.now();
    // Never drop a state transition (pause/stop/phase change) just because a paint
    // happened <200ms ago: the pause/stop snapshot is the one the user is waiting for.
    const critical = snapshot.paused !== this.snap.paused
      || snapshot.pauseState !== this.snap.pauseState
      || snapshot.stopRequested !== this.snap.stopRequested
      || snapshot.phase !== this.snap.phase
      || snapshot.active !== this.snap.active;
    if (!critical && snapshot.active && now - this.lastPaint < 200) return; // throttle re-render to ~5 fps
    this.lastPaint = now;
    this.snap = snapshot;
    this.pushSpeedSample(snapshot);
    this.refreshItems();
    this.refreshLogs();
    this.refreshFailGroups();
    this.drawChart();
    this.drawRing();
    this.drawSpeedChart();
  }

  private filtered(): RunItem[] {
    return filterRunItems(this.snap.items, this.filter);
  }

  private refreshItems(): void {
    const rows: DetailRow[] = buildDetailRows(this.snap.items, this.filter, this.searchText, this.collapsedFolders);
    this.rowsDs.setItems(rows);
    this.shownCount = countVisibleItems(rows);
    this.groupCount = countFolderRows(rows);
  }

  private toggleFolder(folder: string): void {
    this.collapsedFolders = toggleCollapsed(this.collapsedFolders, folder);
    this.refreshItems();
  }

  private onSearchText(value: string): void {
    this.searchText = value;
    this.refreshItems();
  }

  // 第十八轮：速度曲线的唯一数据源 = runtime 的真实采样历史（每次轮询记录 时间 + 已完成字节）。
  // 重开 App 后采样历史从空开始 → 曲线从新采样开始（不把落盘的旧快照当作新曲线数据点）。
  private pushSpeedSample(snapshot: RunSnapshot): void {
    const id = snapshot.taskId.length > 0 ? snapshot.taskId : this.taskId;
    if (id.length === 0) { this.speedSamples = []; return; }
    this.speedSamples = runtime.speedSamplesFor(id).slice();
  }

  private onDarkModeChanged(): void {
    this.drawChart();
    this.drawRing();
    this.drawSpeedChart();
  }

  // 失败通知点开重试失败项 / 重开补发失败通知点击 → 自动触发一次「只重试失败项」的既有流程。
  private onRetryFailedRecord(): void {
    if (this.retryFailedRecord.length === 0 || this.retryFailedRecord !== this.recordId) return;
    AppStorage.setOrCreate<string>('msRetryFailedRecord', '');
    this.retryFailed();
  }

  private onRetryFailedTaskId(): void {
    if (this.retryFailedTaskId.length === 0 || this.retryFailedTaskId !== this.snap.taskId) return;
    AppStorage.setOrCreate<string>('msRetryFailedTaskId', '');
    this.retryFailed();
  }

  private maybeAutoRetry(): void {
    const rec = AppStorage.get<string>('msRetryFailedRecord');
    if (rec !== undefined && rec.length > 0 && rec === this.recordId) {
      AppStorage.setOrCreate<string>('msRetryFailedRecord', '');
      this.retryFailed();
      return;
    }
    const tid = AppStorage.get<string>('msRetryFailedTaskId');
    if (tid !== undefined && tid.length > 0 && tid === this.snap.taskId) {
      AppStorage.setOrCreate<string>('msRetryFailedTaskId', '');
      this.retryFailed();
    }
  }

  private refreshLogs(): void {
    const lines: string[] = [];
    for (const log of this.snap.logs) {
      lines.push(`[${formatLogTime(log.time)}] ${log.text}`);
    }
    this.logCount = lines.length;
    this.logDs.setItems(lines);
  }

  private refreshFailGroups(): void {
    const found: FailGroup[] = [];
    for (const item of this.snap.items) {
      if (item.status !== 'failed') continue;
      const guide = classifyFailure(item.reason);
      let hit = false;
      for (const group of found) {
        if (group.key === guide.key) { group.count++; hit = true; break; }
      }
      if (!hit) {
        found.push({ key: guide.key, label: guide.label, advice: guide.advice, color: guide.color, count: 1 });
      }
    }
    this.failGroups = found;
  }

  private setFilter(next: string): void {
    this.filter = next;
    this.refreshItems();
  }

  private distributionCounts(): number[] {
    const b = countStatusBuckets(this.snap.items);
    return [b.waiting, b.copying, b.synced, b.failed, b.skipped];
  }

  private distributionBytes(): number[] {
    const out: number[] = [0, 0, 0, 0, 0];
    for (const item of this.snap.items) {
      const bucket = bucketOfStatus(item.status);
      out[bucket] += item.size;
    }
    return out;
  }

  private drawChart(): void {
    if (!this.chartReady) return;
    const ctx = this.chartCtx;
    const size = 108;
    ctx.clearRect(0, 0, size, size);
    const data = this.bySize ? this.distributionBytes() : this.distributionCounts();
    let total = 0;
    for (let i = 0; i < 5; i++) total += data[i];
    const cx = size / 2; const cy = size / 2; const r = 42;
    if (total <= 0) {
      ctx.beginPath(); ctx.lineWidth = 12; ctx.strokeStyle = '#338A8F98';
      ctx.arc(cx, cy, r, 0, Math.PI * 2); ctx.stroke();
      return;
    }
    let start = -Math.PI / 2;
    for (let i = 0; i < 5; i++) {
      if (data[i] <= 0) continue;
      const sweep = (data[i] / total) * Math.PI * 2;
      ctx.beginPath(); ctx.lineWidth = 12; ctx.strokeStyle = CHART_COLORS[i];
      ctx.arc(cx, cy, r, start, start + sweep); ctx.stroke();
      start += sweep;
    }
  }

  // 第十六轮：顶部进度环（百分比居中由 Stack 里的 Text 显示）。
  private drawRing(): void {
    if (!this.ringReady) return;
    const ctx = this.ringCtx;
    const size = 124;
    ctx.clearRect(0, 0, size, size);
    const pal = paletteFor(this.darkMode);
    const cx = size / 2;
    const cy = size / 2;
    const r = 50;
    ctx.lineWidth = 12;
    ctx.strokeStyle = pal.ringTrack;
    ctx.beginPath();
    ctx.arc(cx, cy, r, 0, Math.PI * 2);
    ctx.stroke();
    const data = progressRingData(this.snap);
    if (data.sweepRadians > 0) {
      ctx.strokeStyle = pal.ringColor;
      ctx.lineCap = 'round';
      ctx.beginPath();
      ctx.arc(cx, cy, r, -Math.PI / 2, -Math.PI / 2 + data.sweepRadians);
      ctx.stroke();
    }
  }

  // 第二十二轮：速度曲线（近 3 分钟）——
  //   · 绿线「瞬时」= 最近 3 个有效原始速度的中位数（SpeedSampler 的点）
  //   · 蓝线「平均」= 近 3 分钟滚动平均（窗口内增量字节 ÷ 窗口实际时长）
  //   · 横轴固定为最近 3 分钟（按真实时间戳映射）；gap=true 的点前断线（moveTo），不伪造连续数据
  //   · 纵轴上限 = max(平滑瞬时, 滚动平均) × 1.2 取整（初期异常尖峰不得撑爆纵轴）
  //   · 顶部刻度 / 峰值标注都留出上边距（不裁切）；峰值只标一次 = 平滑瞬时峰值（绿线最大值）
  private drawSpeedChart(): void {
    if (!this.speedReady) return;
    const ctx = this.speedCtx;
    const w = ctx.width > 0 ? ctx.width : 300;
    const h = ctx.height > 0 ? ctx.height : 84;
    ctx.clearRect(0, 0, w, h);
    if (!hasEnoughSpeedData(this.speedSamples)) return;
    const peak = speedCurvePeak(this.speedSamples);
    const axisMax = speedAxisMax(this.speedSamples);
    if (axisMax <= 0) return;
    const pal = paletteFor(this.darkMode);
    const gutter = 50;        // 左侧留给纵轴刻度文案（MB/s）
    const top = 14;           // 顶部留白：顶部刻度文字 + 峰值标注完整可见（不裁切）
    const bottom = h - 6;     // 底部留白：0 刻度文字不裁切
    const plotW = w - gutter;
    const plotH = bottom - top;
    if (plotW <= 10 || plotH <= 10) return;
    const avgPts = speedChartPoints(this.speedSamples, plotW, plotH, 'avg', axisMax, SPEED_WINDOW_MS);
    const nowPts = speedChartPoints(this.speedSamples, plotW, plotH, 'now', axisMax, SPEED_WINDOW_MS);
    if (avgPts.length < 2) return;

    // 纵轴刻度：0 / 一半 / 上界（单位 MB/s）+ 横向参考线
    ctx.font = '9vp sans-serif';
    ctx.textAlign = 'left';
    ctx.textBaseline = 'middle';
    ctx.fillStyle = pal.textSecondary;
    ctx.strokeStyle = pal.ringTrack;
    ctx.lineWidth = 1;
    const ticks: number[] = speedAxisTicks(axisMax);
    for (let i = 0; i < ticks.length; i++) {
      const ty = bottom - (ticks[i] / axisMax) * plotH;
      ctx.beginPath();
      ctx.moveTo(gutter, ty);
      ctx.lineTo(w, ty);
      ctx.stroke();
      ctx.fillText(formatSpeedMBps(ticks[i]), 0, ty);
    }
    // 峰值标注（右上，只此一处；= 平滑瞬时峰值）
    ctx.textAlign = 'right';
    ctx.fillText(`峰值 ${formatSpeedMBps(peak)}`, w, top / 2);

    // 平均（蓝）/ 瞬时（绿）两条折线；gap=true → 断线（moveTo），不连成假连续曲线
    ctx.lineWidth = 2;
    ctx.strokeStyle = pal.speedAvg;
    ctx.beginPath();
    for (let i = 0; i < avgPts.length; i++) {
      const x = gutter + avgPts[i].x;
      const y = top + avgPts[i].y;
      if (i === 0 || avgPts[i].gap === true) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.stroke();
    ctx.strokeStyle = pal.speedNow;
    ctx.beginPath();
    for (let i = 0; i < nowPts.length; i++) {
      const x = gutter + nowPts[i].x;
      const y = top + nowPts[i].y;
      if (i === 0 || nowPts[i].gap === true) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.stroke();
  }

  // 采样间隔文案：按真实时间戳算出来的中位间隔（不再是固定的「每 1 秒」）。
  private speedIntervalText(): string {
    const ms = speedSampleIntervalMs(this.speedSamples);
    if (ms <= 0) return '—';
    if (ms < 1000) return `${Math.round(ms)} 毫秒`;
    const sec = ms / 1000;
    return sec >= 10 ? `${Math.round(sec)} 秒` : `${sec.toFixed(1)} 秒`;
  }

  private nowMs(): number { return Date.now(); }

  private elapsedText(): string {
    let ended = Date.now();
    if (this.snap.endedAt > 0) ended = this.snap.endedAt;
    else if (this.isPausedShown() && this.snap.pausedAt > 0) ended = this.snap.pausedAt;
    if (this.snap.startedAt <= 0) return '--';
    return formatDuration(Math.max(0, ended - this.snap.startedAt));
  }

  // 第八轮：完成 / 停止（endedAt 已写）后 → 显示实际用时与完成时刻。
  private isTerminal(): boolean {
    return this.snap.endedAt > 0 && !this.snap.active;
  }

  private isPausedShown(): boolean {
    return this.snap.paused && this.snap.pauseState === 'paused';
  }

  private todoText(): string {
    if (!this.snap.active && !this.snap.serverDriven) return '--';
    if (this.snap.etaSeconds === ETA_UNKNOWN) return '估算中';
    return formatEta(this.snap.etaSeconds);
  }

  private etaClock(): string {
    if ((!this.snap.active && !this.snap.serverDriven) || this.snap.etaSeconds === ETA_UNKNOWN || this.snap.etaSeconds <= 0) return '估算中';
    // 用 ETA 计算时刻（etaAt）加预计还需 → 同一个 ETA 不随渲染时刻漂移；ETA 本身已平滑。
    const base = this.snap.etaAt > 0 ? this.snap.etaAt : Date.now();
    return formatClock(base + this.snap.etaSeconds * 1000);
  }

  // 本次总任务 ETA 文案（口径：本次预计还需 X / 本次预计完成 HH:MM:SS）。
  private etaRemainingLine(): string {
    if (this.isTerminal()) return `实际用时 ${this.elapsedText()}`;
    if (this.isPausedShown()) return `已暂停 · 实际用时 ${this.elapsedText()}`;
    return `本次预计还需 ${this.todoText()}`;
  }

  private etaCompletionLine(): string {
    if (this.isTerminal()) return `完成时刻 ${formatClock(this.snap.endedAt)}`;
    if (this.isPausedShown()) return `暂停时刻 ${formatClock(this.snap.pausedAt)}`;
    return `本次预计完成 ${this.etaClock()}`;
  }

  // 当前文件的单文件预计：只放在当前文件卡片里，标注「单文件」，不与本次总预计混。
  private singleFileEtaText(): string {
    if (this.snap.etaSeconds === ETA_UNKNOWN) return '估算中';
    const eta = singleFileEtaSeconds(this.snap.currentSize, this.snap.currentProgress, this.snap.speedAvg);
    if (eta === ETA_UNKNOWN) return '估算中';
    return formatEta(eta);
  }

  private speedText(bytesPerSec: number): string {
    if (!Number.isFinite(bytesPerSec) || bytesPerSec <= 0) return '—';
    return `${formatSize(bytesPerSec)}/s`;
  }

  private speedTextEst(bytesPerSec: number): string {
    const text = this.speedText(bytesPerSec);
    if (text === '—') return text;
    return this.snap.speedEstimated ? `${text}（估算）` : text;
  }

  // 第十八轮：瞬时速度不再长期显示「—」——有两次采样就出数（平滑防尖峰），停滞明确显示 0。
  private speedNowText(): string {
    if (!hasEnoughSpeedData(this.speedSamples)) return '—';
    const v = Number.isFinite(this.snap.speedNow) && this.snap.speedNow > 0 ? this.snap.speedNow : 0;
    if (v <= 0) return '0 MB/s';
    const text = this.speedText(v);
    return this.snap.speedEstimated ? `${text}（估算）` : text;
  }

  private showSpeedHelp(): void {
    AlertDialog.show({
      title: '速度与预计时间怎么算？',
      message: '口径（第二十二轮）：\n' +
        '· 已传输字节 = 已同步文件大小（每个只计一次）+ 进行中文件 × 进度%；跳过文件不计。\n' +
        '· 基线：进入详情 / 重开 App 的第一次观测只当基线，不产生速度点。\n' +
        '· 瞬时（绿线）= 相邻两次观测的字节差 ÷ 实际经过时间（单调时钟），再取最近 3 个有效原始值的中位数。\n' +
        '· 平均（蓝线与下方「近3分钟平均」数字）= 近 3 分钟滚动平均 = 窗口内字节增量 ÷ 窗口实际时长。\n' +
        '· 轮询间隔异常拉长（> max(10 秒, 3×最近间隔中位数)）、字节回退或跳变超过剩余总量 → 丢弃该采样、重置基线、曲线断线。\n' +
        '· 纵轴上限 = max(平滑瞬时, 滚动平均) × 1.2 取整；峰值 = 平滑瞬时峰值（绿线最大值，只标一次）。\n' +
        '· 本次预计还需 = 本次总剩余字节 ÷ 近 3 分钟滚动平均（样本足够时）；剩余 = 所有等待文件大小 + 进行中文件未传部分。\n' +
        '· 单文件预计用同一滚动平均速度；样本不足或速度为 0 → 「估算中」。\n' +
        '· 暂停时停止采样、速度归零，ETA 显示已暂停 / 估算中。\n' +
        '· 重开 App 后曲线从新采样开始。',
      confirm: { value: '知道了', action: () => {} }
    });
  }

  private confirmStop(): void {
    AlertDialog.show({
      title: STOP_CONFIRM_TITLE,
      message: STOP_CONFIRM_MESSAGE,
      autoCancel: true,
      primaryButton: { value: STOP_CONFIRM_NEGATIVE, action: () => {} },
      secondaryButton: { value: STOP_CONFIRM_POSITIVE, fontColor: '#E5484D', action: () => { runtime.stopActive(); } }
    });
  }

  // 第十轮：暂停语义 = 取消服务器上未完成的复制任务（已完成保留）。
  // 暂停 / 停止 都必须二次确认，并在确认框里写明会取消服务器任务。
  private confirmPause(): void {
    AlertDialog.show({
      title: PAUSE_CONFIRM_TITLE,
      message: PAUSE_CONFIRM_MESSAGE,
      autoCancel: true,
      primaryButton: { value: PAUSE_CONFIRM_NEGATIVE, action: () => {} },
      secondaryButton: { value: PAUSE_CONFIRM_POSITIVE, fontColor: '#E5484D', action: () => { runtime.pauseActive(); } }
    });
  }

  // 第九轮：「只重试失败项 / 再次运行」是用户明确点了才会强制扫描；
  // 扫描前先只读查询服务器上是否已有该任务未完成的复制任务：有 → 先提示「服务器已有进行中任务」，
  // 默认只看进度、不重复提交，用户确认「仍要续跑补提交」才入队。
  private retryFailed(): void {
    const targetTaskId = this.taskId.length > 0 ? this.taskId : this.snap.taskId;
    if (targetTaskId.length === 0) return;
    runtime.probeServerInProgress(targetTaskId).then((probe: ServerInProgressProbe): void => {
      if (probe.inProgress) {
        this.confirmServerInProgress(targetTaskId, probe);
        return;
      }
      this.startRun(targetTaskId);
    }).catch((): void => { this.startRun(targetTaskId); });
  }

  private startRun(taskId: string): void {
    runtime.enqueue(taskId);
    if (this.isRecord) this.onClose();
  }

  private confirmServerInProgress(taskId: string, probe: ServerInProgressProbe): void {
    AlertDialog.show({
      title: '服务器已有进行中任务',
      message: `OpenList 服务器上该任务还有 ${probe.unfinished} 个未完成的复制任务（${probe.percent}%${probe.currentFile.length > 0 ? ' · ' + probe.currentFile : ''}）。\n\n查看进度是只读的，不会打断服务器复制。默认只看进度，不重复提交；重复提交可能造成重复或冲突。`,
      autoCancel: true,
      primaryButton: { value: '只看进度', action: () => { this.refreshFromServer(); } },
      secondaryButton: { value: '仍要续跑补提交', action: () => { this.startRun(taskId); } }
    });
  }

  // 暂停后的「继续」也会重新强制扫描 → 同样先做只读预检。
  private resumeWithServerCheck(): void {
    if (this.taskId.length === 0) { runtime.resumeActive(); return; }
    runtime.probeServerInProgress(this.taskId).then((probe: ServerInProgressProbe): void => {
      if (probe.inProgress) {
        this.confirmServerInProgress(this.taskId, probe);
        return;
      }
      runtime.resumeActive();
    }).catch((): void => { runtime.resumeActive(); });
  }

  private copyLogs(): void {
    const lines: string[] = [];
    for (const log of this.snap.logs) lines.push(`[${formatLogTime(log.time)}] ${log.text}`);
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, lines.join('\n'));
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.getUIContext().getPromptAction().showToast({ message: `已复制 ${lines.length} 行日志` });
    }).catch(() => {});
  }

  // 参数只传常量；数值在 builder 内部直接读 this.snap（按值传状态变量不会刷新）。
  @Builder
  statCard(label: string, which: string, color: ResourceColor, icon: Resource) {
    Column({ space: 2 }) {
      Row({ space: 4 }) {
        SymbolGlyph(icon).fontSize(14).fontColor([color])
        Text(which === 'total' ? `${this.snap.total}` : which === 'synced' ? `${this.snap.synced}` : which === 'skipped' ? `${this.snap.skipped}` : `${this.snap.failed}`)
          .fontSize(19).fontWeight(700).fontColor(color)
      }
      Text(label).fontSize(11).fontColor($r('sys.color.font_secondary'))
    }.layoutWeight(1).padding({ top: 8, bottom: 8 }).borderRadius(14)
      .backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  legendRow(index: number) {
    Row({ space: 6 }) {
      Column().width(8).height(8).borderRadius(4).backgroundColor(CHART_COLORS[index])
      Text(CHART_LABELS[index]).fontSize(12).fontColor($r('sys.color.font_secondary')).width(44)
      Text(`${this.bySize ? this.distributionBytes()[index] : this.distributionCounts()[index]}`)
        .fontSize(12).fontColor($r('sys.color.font_primary')).fontWeight(600)
    }.height(20).width('100%')
      .onClick(() => this.setFilter(CHART_FILTERS[index]))
  }

  @Builder
  filterChip(label: string, key: string) {
    // 第八轮：每个筛选的计数 = 该筛选下列表长度（同一个 filterRunItems 纯函数），计数与列表一致。
    Button(`${label} ${countRunItems(this.snap.items, key)}`).height(28).fontSize(12).borderRadius(14)
      .backgroundColor(this.filter === key ? $r('sys.color.brand') : $r('sys.color.comp_background_secondary'))
      .fontColor(this.filter === key ? $r('sys.color.font_on_primary') : $r('sys.color.font_secondary'))
      .onClick(() => this.setFilter(key))
      .margin({ right: 6, bottom: 4 })
  }

  // 第十六轮：文件夹分组行（显示文件数 / 完成数，点一下折叠或展开该组）。
  @Builder
  folderRow(row: DetailRow) {
    Row({ space: 6 }) {
      SymbolGlyph(row.collapsed ? $r('sys.symbol.chevron_right') : $r('sys.symbol.chevron_down'))
        .fontSize(24).fontColor([$r('sys.color.font_secondary')])
      SymbolGlyph($r('sys.symbol.folder')).fontSize(16).fontColor([$r('sys.color.brand')])
      Text(row.label).fontSize(13).fontWeight(700).fontColor($r('sys.color.font_primary')).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(`完成 ${row.done} / 共 ${row.total}`).fontSize(11).fontColor($r('sys.color.font_secondary'))
    }.width('100%').padding({ top: 8, bottom: 8 })
      .onClick(() => { this.toggleFolder(row.folder); })
  }

  @Builder
  fileRow(item: RunItem) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(itemStatusLabel(item.status)).fontSize(11).fontColor(itemStatusColor(item.status))
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .backgroundColor('#148A8F98').borderRadius(8)
        if (item.overwrite) {
          Text('覆盖').fontSize(11).fontColor('#D98A2B').padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor('#22D98A2B').borderRadius(8)
        }
        Blank()
        Text(formatSize(item.size)).fontSize(12).fontColor($r('sys.color.font_secondary'))
      }.width('100%')
      Text(item.relPath).fontSize(13).fontColor($r('sys.color.font_primary')).width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
      if (item.reason.length > 0) {
        Text(item.reason).fontSize(12)
          .fontColor(item.status === 'failed' ? '#E5484D' : $r('sys.color.font_tertiary')).width('100%')
      }
      if (item.status === 'copying') {
        Progress({ value: item.progress, total: 100, type: ProgressType.Linear }).width('100%').height(4)
      }
    }.width('100%').padding({ top: 8, bottom: 8 })
  }

  build() {
    // 第十七轮：整页只有一个纵向滚动容器（List）——
    // 顶部状态卡 / 进度环 / 数字卡 / 状态分布 / 速度曲线 / 速度·时间 / 当前文件 /
    // 明细筛选 / 明细列表 / 语义说明 全部在同一条滚动流里，可以一路滑到最底；
    // 底部操作栏放在 List 外面（固定可见），不随滚动走，也不盖住最后一行。
    // 0.3.0 的根因：Column(height '100%') 里塞满了固定高度的子项 + 一个 layoutWeight(1) 的 List，
    // 固定内容总高超过屏幕后 List 被压成 0 高，越界内容被裁掉，而整页没有 Scroll/List 滚动容器
    // → 只能看到速度曲线/平均速度，下面全部看不到也滑不动。
    Column() {
      Refresh({ refreshing: $$this.refreshing }) {
        List() {
          ListItem() {
            Column() {
      // ---- header
      Row({ space: 4 }) {
        Button() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.icon_primary')]) }
          .width(40).height(40).backgroundColor(Color.Transparent).onClick(() => this.onClose())
        Column({ space: 1 }) {
          Text(this.snap.taskName.length > 0 ? this.snap.taskName : '执行详情')
            .fontSize(17).fontWeight(700).fontColor($r('sys.color.font_primary')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(phaseLabel(this.snap)).fontSize(11).fontColor($r('sys.color.font_secondary')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.recordId.length === 0) {
          Button() { SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(20).fontColor([$r('sys.color.icon_primary')]) }
            .width(40).height(40).backgroundColor(Color.Transparent)
            .accessibilityText('向服务器刷新任务进度')
            .enabled(!this.refreshing)
            .onClick(() => { this.refreshFromServer(); })
        }
      }.width('100%').height(52)

      // 顶部标题栏下沿的细高光分隔线（与首页/Dock 同一套光感语言）
      Row().width('100%').height(1).margin({ bottom: 6 })
        .linearGradient({ angle: 90, colors: [['#00000000', 0.0], [$r('app.color.app_glass_highlight'), 0.5], ['#00000000', 1.0]] })

      // ---- 第十六轮：通知权限被拒 → App 内提示去设置开启（不反复弹系统授权框）
      if (this.notifyPermission === 'denied' || this.notifyPermission === 'hint') {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.bell')).fontSize(16).fontColor(['#D98A2B'])
          Text(NOTIFY_PERMISSION_HINT).fontSize(11).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
          Button('去设置开启通知').height(30).fontSize(11).borderRadius(15)
            .backgroundColor($r('sys.color.brand')).fontColor($r('sys.color.font_on_primary'))
            .onClick(() => { runtime.openNotificationSettings(); })
        }.width('100%').padding(10).borderRadius(12).backgroundColor('#1FD98A2B').margin({ bottom: 6 })
      }

      // ---- 第七轮：服务器任务进度来源 / 服务器无此任务
      if (this.snap.serverDriven) {
        Column({ space: 4 }) {
          if (this.snap.serverMissing) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(18).fontColor(['#D98A2B'])
              Text('服务器无此任务').fontSize(15).fontWeight(700).fontColor('#D98A2B').layoutWeight(1)
            }.width('100%')
            Text('按本地保存的服务器任务 ID 与源/目标路径，都没有在 OpenList 的 undone/done 任务列表里找到对应复制任务。下方数字（如有）仅来自上次本地快照，不是服务器数据。')
              .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          } else {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.cloud')).fontSize(18).fontColor([$r('sys.color.brand')])
              Text('已从 OpenList 服务器任务重建进度').fontSize(13).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
            }.width('100%')
            Text(`进度来自 OpenList 服务器 · 更新于 ${formatClock(this.snap.snapshotAt)}`)
              .fontSize(12).fontWeight(600).fontColor($r('sys.color.font_primary')).width('100%')
            Text('服务器在复制，App 只负责监控/遥控：关掉 App、划掉、手机重启都不影响服务器端任务。')
              .fontSize(11).fontColor($r('sys.color.font_secondary')).width('100%')
            if (this.hasServerUnfinished() && this.taskId.length > 0) {
              Button() {
                Row({ space: 4 }) {
                  SymbolGlyph($r('sys.symbol.stop_circle_fill')).fontSize(16).fontColor([Color.White])
                  Text('取消服务器未完成任务（停止）').fontSize(12).fontWeight(600).fontColor(Color.White)
                }
              }.height(34).borderRadius(17).backgroundColor('#E5484D')
                .onClick(() => this.confirmCancelServer())
            }
          }
        }.width('100%').padding(10).borderRadius(14)
          .backgroundColor(this.snap.serverMissing ? '#1FD98A2B' : '#143E7BFA').margin({ bottom: 6 })
      }

      // ---- 第十六轮：顶部 hero —— 进度环（百分比居中）+ 当前文件（层级最高）
      Row({ space: 14 }) {
        Stack({ alignContent: Alignment.Center }) {
          Canvas(this.ringCtx).width(124).height(124)
            .onReady(() => { this.ringReady = true; this.drawRing(); })
          Column({ space: 0 }) {
            Text(`${progressRingData(this.snap).percent}%`).fontSize(FONT_HERO).fontWeight(800).fontColor($r('sys.color.font_primary'))
            Text('总进度').fontSize(11).fontColor($r('sys.color.font_tertiary'))
          }
        }.width(124).height(124)

        Column({ space: 4 }) {
          Row() {
            Text('当前正在复制').fontSize(11).fontColor($r('sys.color.font_tertiary')).layoutWeight(1)
            if (this.snap.currentSize > 0) {
              Text(formatSize(this.snap.currentSize)).fontSize(11).fontColor($r('sys.color.font_secondary'))
            }
          }.width('100%')
          if (this.snap.currentFile.length > 0) {
            Text(this.snap.currentFile).fontSize(16).fontWeight(700).fontColor($r('sys.color.font_primary')).width('100%')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.snap.currentPath).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
              .wordBreak(WordBreak.BREAK_ALL)
            Progress({ value: this.snap.currentProgress, total: 100, type: ProgressType.Linear }).width('100%').height(5)
            Row() {
              Text(`${Math.round(this.snap.currentProgress)}%`).fontSize(11).fontColor($r('sys.color.font_secondary'))
              Blank()
              Text(`单文件预计还需 ${this.singleFileEtaText()}`).fontSize(11).fontColor($r('sys.color.font_tertiary'))
            }.width('100%')
          } else if (this.snap.serverDriven) {
            Text(this.snap.serverMissing
              ? '服务器任务列表里没有此任务，暂时没有可显示的服务器进度。'
              : (this.snap.phase === 'waiting' ? '服务器端任务在排队等待执行。' : '服务器端当前没有正在复制的文件（可能已完成、失败或已取消）。'))
              .fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
          } else if (this.snap.phase === 'dispatching') {
            Text(`正在把 ${this.snap.dispatchTotal} 个待复制文件一次性下发给 OpenList…`)
              .fontSize(13).fontColor($r('sys.color.font_primary')).width('100%')
            Text(`下发进度 ${this.snap.dispatchDone + this.snap.dispatchFailed} / ${this.snap.dispatchTotal}${this.snap.dispatchFailed > 0 ? ' · 失败 ' + this.snap.dispatchFailed : ''}`)
              .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
            LoadingProgress().width(20).height(20)
          } else if (this.snap.phase === 'refreshing') {
            Text(`正在刷新${this.snap.scanSide}目录（强制绕过缓存）…`)
              .fontSize(13).fontColor($r('sys.color.font_primary')).width('100%')
            Text(this.snap.scanningPath).fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
              .wordBreak(WordBreak.BREAK_ALL)
            LoadingProgress().width(20).height(20)
          } else if (this.snap.phase === 'scanning') {
            Text(`正在扫描${this.snap.scanSide}目录：${this.snap.scannedFiles} 个文件 / ${this.snap.scannedDirs} 个目录`)
              .fontSize(13).fontColor($r('sys.color.font_primary')).width('100%')
            Text(this.snap.scanningPath).fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
              .wordBreak(WordBreak.BREAK_ALL)
            LoadingProgress().width(20).height(20)
          } else if (this.snap.phase === 'paused') {
            Text(this.snap.pausedMessage).fontSize(13).fontColor('#D98A2B').width('100%')
          } else if (this.snap.phase === 'error') {
            Text(this.snap.error).fontSize(13).fontColor('#E5484D').width('100%')
          } else if (this.snap.paused) {
            Text(this.snap.pauseState === 'pausing'
              ? '正在暂停：逐个取消未完成的服务器端复制任务…'
              : '已暂停：点「继续」重新刷新目录续跑。')
              .fontSize(13).fontColor('#D98A2B').width('100%')
          } else {
            Text('暂无正在复制的文件').fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%').padding(SPACE_CARD).borderRadius(RADIUS_CARD)
        .backgroundColor($r('sys.color.background_secondary')).margin({ top: 6 })

      // ---- 数字卡片（保留但减重）
      Row({ space: 6 }) {
        this.statCard('总文件', 'total', $r('sys.color.font_primary'), $r('sys.symbol.doc_text'))
        this.statCard('已同步', 'synced', '#2EA44F', $r('sys.symbol.checkmark_circle_fill'))
        this.statCard('已跳过', 'skipped', $r('sys.color.font_secondary'), $r('sys.symbol.arrow_right'))
        this.statCard('失败', 'failed', '#E5484D', $r('sys.symbol.exclamationmark_circle'))
      }.width('100%').margin({ top: 8 })

      // ---- overall progress
      Column({ space: 4 }) {
        Progress({ value: this.snap.percent, total: 100, type: ProgressType.Linear }).width('100%').height(6)
        Row() {
          Text(`已处理 ${this.snap.processed} / ${this.snap.total}`).fontSize(12).fontColor($r('sys.color.font_secondary'))
          Blank()
          Text(`剩余 ${Math.max(0, this.snap.total - this.snap.processed)}`).fontSize(12).fontColor($r('sys.color.font_tertiary'))
        }.width('100%')
      }.width('100%').margin({ top: 8 })

      // ---- 第十轮：一次性下发进度 x / 总数（下发给 OpenList 的 names[] 批量提交）
      if (this.snap.dispatchTotal > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.cloud')).fontSize(14).fontColor([$r('sys.color.brand')])
          Text(`一次性下发 ${this.snap.dispatchDone + this.snap.dispatchFailed} / ${this.snap.dispatchTotal}`)
            .fontSize(12).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
          if (this.snap.dispatchFailed > 0) {
            Text(`未下发失败 ${this.snap.dispatchFailed}`).fontSize(12).fontColor('#E5484D')
          }
        }.width('100%').padding(10).borderRadius(12).backgroundColor($r('sys.color.background_secondary')).margin({ top: 6 })
      }

      // ---- distribution chart + legend
      Row({ space: 12 }) {
        Stack({ alignContent: Alignment.Center }) {
          Canvas(this.chartCtx).width(108).height(108)
            .onReady(() => { this.chartReady = true; this.drawChart(); })
          Column({ space: 0 }) {
            Text(`${this.snap.percent}%`).fontSize(15).fontWeight(700).fontColor($r('sys.color.font_primary'))
            Text(this.bySize ? '按大小' : '按文件数').fontSize(10).fontColor($r('sys.color.font_tertiary'))
          }
        }.width(108).height(108)

        Column({ space: 2 }) {
          Row() {
            Text('状态分布').fontSize(12).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
            Button(this.bySize ? '按文件数' : '按大小').height(24).fontSize(11).borderRadius(12)
              .backgroundColor($r('sys.color.comp_background_secondary')).fontColor($r('sys.color.font_secondary'))
              .onClick(() => { this.bySize = !this.bySize; this.drawChart(); })
          }.width('100%')
          this.legendRow(0)
          this.legendRow(1)
          this.legendRow(2)
          this.legendRow(3)
          this.legendRow(4)
        }.layoutWeight(1)
      }.width('100%').margin({ top: 8 })

      // ---- 第十六轮：速度曲线（近 3 分钟平均 / 瞬时折线；无数据不画假线）
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text('速度曲线（近 3 分钟）').fontSize(12).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
          Row().width(10).height(2).backgroundColor(paletteFor(this.darkMode).speedAvg)
          Text('近3分平均').fontSize(10).fontColor($r('sys.color.font_tertiary'))
          Row().width(10).height(2).backgroundColor(paletteFor(this.darkMode).speedNow)
          Text('瞬时').fontSize(10).fontColor($r('sys.color.font_tertiary'))
        }.width('100%')
        Text(this.speedSamples.length > 0
          ? `真实采样 ${this.speedSamples.length} 个点 · 约每 ${this.speedIntervalText()} 1 次 · 近 3 分钟 · 重开 App 后曲线从新采样开始`
          : '采样中…重开 App 后曲线从新采样开始：每次轮询服务器进度记录一次 时间 + 已完成字节')
          .fontSize(10).fontColor($r('sys.color.font_tertiary')).width('100%')
        if (hasEnoughSpeedData(this.speedSamples)) {
          Canvas(this.speedCtx).width('100%').height(84)
            .onReady(() => { this.speedReady = true; this.drawSpeedChart(); })
        } else {
          Text('正在采集速度数据…（暂无速度曲线，至少 2 次有效采样后画）').fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
        }
      }.width('100%').padding(SPACE_CARD).borderRadius(RADIUS_INNER).backgroundColor($r('sys.color.background_secondary')).margin({ top: 8 })

      // ---- speed / eta row
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.stopwatch_1')).fontSize(14).fontColor([$r('sys.color.font_secondary')])
            Text(`近3分钟平均 ${this.speedTextEst(this.snap.speedAvg)}`).fontSize(12).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
          }.layoutWeight(1)
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.stopwatch_1')).fontSize(14).fontColor([$r('sys.color.font_secondary')])
            Text(`瞬时 ${this.speedNowText()}`).fontSize(12).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
          }.layoutWeight(1)
          Button('?').width(28).height(28).fontSize(12).borderRadius(14)
            .backgroundColor($r('sys.color.comp_background_secondary')).fontColor($r('sys.color.font_secondary'))
            .onClick(() => this.showSpeedHelp())
        }.width('100%')
        Row({ space: 10 }) {
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.timer_circle_fill')).fontSize(14).fontColor([$r('sys.color.font_secondary')])
            Text(`已用 ${this.elapsedText()}`).fontSize(12).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
          }.layoutWeight(1)
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.timer_circle_fill')).fontSize(14).fontColor([$r('sys.color.font_secondary')])
            Text(this.etaRemainingLine()).fontSize(12).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
          }.layoutWeight(1)
        }.width('100%')
        Row({ space: 10 }) {
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.clock')).fontSize(14).fontColor([$r('sys.color.font_tertiary')])
            Text(`开始 ${formatTime(this.snap.startedAt)}`).fontSize(12).fontColor($r('sys.color.font_tertiary')).layoutWeight(1)
          }.layoutWeight(1)
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.clock')).fontSize(14).fontColor([$r('sys.color.font_tertiary')])
            Text(this.etaCompletionLine()).fontSize(12).fontColor($r('sys.color.font_tertiary')).layoutWeight(1)
          }.layoutWeight(1)
        }.width('100%')
      }.width('100%').margin({ top: 6 })

      // ---- failure classification
      if (this.failGroups.length > 0) {
        Column({ space: 4 }) {
          Text('失败原因分类').fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          ForEach(this.failGroups, (group: FailGroup) => {
            Row({ space: 6 }) {
              Column().width(8).height(8).borderRadius(4).backgroundColor(group.color)
              Text(`${group.label} ×${group.count}`).fontSize(12).fontColor(group.color)
              Text(group.advice).fontSize(11).fontColor($r('sys.color.font_tertiary')).layoutWeight(1).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%')
          }, (group: FailGroup) => group.key)
        }.width('100%').padding(10).borderRadius(14).backgroundColor($r('sys.color.background_secondary'))
      }

      // ---- tabs: files / logs
      Row({ space: 8 }) {
        Button() {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.list_bullet')).fontSize(16).fontColor([this.viewTab === 0 ? $r('sys.color.font_on_primary') : $r('sys.color.font_primary')])
            Text(`文件明细 ${this.snap.items.length}`).fontSize(13).fontColor(this.viewTab === 0 ? $r('sys.color.font_on_primary') : $r('sys.color.font_primary'))
          }
        }.height(32).borderRadius(16)
          .backgroundColor(this.viewTab === 0 ? $r('sys.color.brand') : $r('sys.color.comp_background_secondary'))
          .onClick(() => { this.viewTab = 0; })
        Button() {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.doc_text')).fontSize(16).fontColor([this.viewTab === 1 ? $r('sys.color.font_on_primary') : $r('sys.color.font_primary')])
            Text(`原始日志 ${this.logCount}`).fontSize(13).fontColor(this.viewTab === 1 ? $r('sys.color.font_on_primary') : $r('sys.color.font_primary'))
          }
        }.height(32).borderRadius(16)
          .backgroundColor(this.viewTab === 1 ? $r('sys.color.brand') : $r('sys.color.comp_background_secondary'))
          .onClick(() => { this.viewTab = 1; })
        Blank()
        if (this.viewTab === 1) {
          Button() { Row({ space: 4 }) { SymbolGlyph($r('sys.symbol.doc_text')).fontSize(14).fontColor([$r('sys.color.brand')]); Text('复制').fontSize(12).fontColor($r('sys.color.brand')) } }
            .height(30).backgroundColor(Color.Transparent).onClick(() => this.copyLogs())
        }
      }.width('100%').margin({ top: 8 })

              if (this.viewTab === 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          this.filterChip('全部', 'all')
          this.filterChip('等待', 'waiting')
          this.filterChip('同步中', 'copying')
          this.filterChip('完成', 'synced')
          this.filterChip('跳过', 'skipped')
          this.filterChip('失败', 'failed')
          this.filterChip('已取消', 'canceled')
        }.width('100%').margin({ top: 4 })

        TextInput({ placeholder: '搜索文件名', text: this.searchText })
          .height(36).fontSize(13).borderRadius(18).padding({ left: 14, right: 14 })
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .fontColor($r('sys.color.font_primary'))
          .placeholderColor($r('sys.color.font_tertiary'))
          .onChange((value: string) => { this.onSearchText(value); })
          .margin({ top: 2, bottom: 4 })

        if (this.groupCount > 0) {
          Text(`共 ${this.groupCount} 个文件夹 · ${this.shownCount} 个文件 · 点文件夹行可折叠/展开`)
            .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%').margin({ bottom: 2 })
        }
              }
            }.width('100%')
          }

          if (this.viewTab === 0) {
            LazyForEach(this.rowsDs, (row: DetailRow) => {
              ListItem() {
                if (row.kind === 'folder') {
                  this.folderRow(row)
                } else if (row.item !== null) {
                  this.fileRow(row.item)
                }
              }
            }, (row: DetailRow) => row.key)
            if (this.shownCount === 0) {
              ListItem() {
                Text(this.snap.items.length === 0 ? '还没有文件明细（扫描/比对完成后出现）'
                  : (this.searchText.trim().length > 0 ? '没有符合搜索条件的文件' : '没有符合筛选条件的文件'))
                  .fontSize(12).fontColor($r('sys.color.font_tertiary')).padding(12)
              }
            }
          } else {
            LazyForEach(this.logDs, (line: string) => {
              ListItem() {
                Text(line).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
                  .wordBreak(WordBreak.BREAK_ALL).padding({ top: 3, bottom: 3 })
              }
            }, (line: string, index: number) => `${index}`)
          }

          if (!this.isRecord && this.snap.active) {
            ListItem() {
              Text('暂停 = 取消服务器上未完成的复制任务（已完成保留）；继续 = 重新扫描比对后把剩余文件再次一次性下发；停止 = 取消全部未完成服务器任务并结束本次运行')
                .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%').margin({ top: 4 })
            }
          }

          // 最后一行下面的呼吸间距（底部安全 padding 在 Column 上另留 navInset）。
          ListItem() { Row().width('100%').height(8) }
        }
        .width('100%').height('100%').scrollBar(BarState.Off).cachedCount(8)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
      }
      .layoutWeight(1).width('100%')
      .onRefreshing(() => { this.refreshFromServer(); })

      // ---- bottom action bar
      Row({ space: 8 }) {
        if (!this.isRecord && this.snap.active) {
          if (this.snap.paused && this.snap.pauseState === 'pausing') {
            // 暂停中：按钮禁用，防止重复点；显示进度圈表示正在取消服务器端任务
            Button() {
              Row({ space: 4 }) {
                LoadingProgress().width(16).height(16)
                Text('暂停中…').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary'))
              }
            }.height(44).layoutWeight(1).borderRadius(22)
              .backgroundColor($r('sys.color.comp_background_secondary'))
              .enabled(false)
              .onClick(() => {})
          } else if (this.snap.paused) {
            Button() {
              Row({ space: 4 }) {
                SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
                Text('继续').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_on_primary'))
              }
            }.height(44).layoutWeight(1).borderRadius(22)
              .backgroundColor($r('sys.color.brand'))
              .enabled(!this.snap.stopRequested)
              .onClick(() => { this.resumeWithServerCheck(); })
          } else {
            Button() {
              Row({ space: 4 }) {
                SymbolGlyph($r('sys.symbol.pause_fill')).fontSize(18).fontColor([$r('sys.color.font_primary')])
                Text('暂停').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary'))
              }
            }.height(44).layoutWeight(1).borderRadius(22)
              .backgroundColor($r('sys.color.comp_background_secondary'))
              .enabled(!this.snap.stopRequested)
              .onClick(() => { this.confirmPause(); })
          }
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.stop_circle_fill')).fontSize(18).fontColor([Color.White])
              Text(this.snap.stopRequested ? '停止中…' : '停止执行').fontSize(15).fontWeight(600).fontColor(Color.White)
            }
          }.height(44).layoutWeight(1).borderRadius(22)
            .backgroundColor(this.snap.stopRequested ? '#99E5484D' : '#E5484D')
            .enabled(!this.snap.stopRequested)
            .onClick(() => this.confirmStop())
        } else if (this.serverTid.length > 0) {
          // 「服务器任务」只读查看：没有本机同步任务可重试，只给返回。
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.font_primary')])
              Text('返回').fontSize(14).fontColor($r('sys.color.font_primary'))
            }
          }.height(44).layoutWeight(1).borderRadius(22)
            .backgroundColor($r('sys.color.background_secondary'))
            .onClick(() => this.onClose())
        } else {
          if (this.snap.dispatchFailed > 0) {
            Button() {
              Row({ space: 4 }) {
                SymbolGlyph($r('sys.symbol.cloud_and_arrow_down')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
                Text(`补下发未下发文件（${this.snap.dispatchFailed}）`).fontSize(13).fontWeight(600).fontColor($r('sys.color.font_on_primary'))
              }
            }.height(44).layoutWeight(1).borderRadius(22)
              .backgroundColor($r('sys.color.brand'))
              .onClick(() => this.retryFailed())
          } else if (this.snap.failed > 0) {
            Button() {
              Row({ space: 4 }) {
                SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
                Text('只重试失败项').fontSize(14).fontWeight(600).fontColor($r('sys.color.font_on_primary'))
              }
            }.height(44).layoutWeight(1).borderRadius(22)
              .backgroundColor($r('sys.color.brand'))
              .onClick(() => this.retryFailed())
          }
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.play_circle_fill')).fontSize(18).fontColor([$r('sys.color.font_primary')])
              Text(this.snap.active ? '运行中…' : '再次运行').fontSize(14).fontWeight(600).fontColor($r('sys.color.font_primary'))
            }
          }.height(44).layoutWeight(1).borderRadius(22)
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .enabled(!this.snap.active)
            .onClick(() => this.retryFailed())
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.font_primary')])
              Text('返回').fontSize(14).fontColor($r('sys.color.font_primary'))
            }
          }.height(44).layoutWeight(1).borderRadius(22)
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => this.onClose())
        }
      }
      .width('100%').padding(6).borderRadius(28)
      .backgroundColor($r('sys.color.background_secondary'))
      .border({ width: 1, color: $r('sys.color.comp_divider') })
      .shadow({ radius: 18, color: '#22000000', offsetY: 6 })
      .margin({ top: 8 })
    }
    .width('100%').height('100%')
    .padding({ top: this.statusInset + 4, bottom: this.navInset + 12, left: 14, right: 14 })
    .backgroundColor($r('sys.color.background_primary'))
    .translate({ x: this.swipeX })
    .priorityGesture(
      PanGesture({ direction: PanDirection.Right, distance: 16 })
        .onActionStart((event: GestureEvent) => {
          const fingers = event.fingerList;
          this.swipeArmed = fingers !== undefined && fingers.length > 0 && fingers[0].localX < 48;
        })
        .onActionUpdate((event: GestureEvent) => {
          if (this.swipeArmed) this.swipeX = event.offsetX > 0 ? event.offsetX : 0;
        })
        .onActionEnd(() => {
          const moved = this.swipeX;
          const armed = this.swipeArmed;
          this.swipeX = 0;
          this.swipeArmed = false;
          if (armed && moved > 72) this.onClose();
        })
        .onActionCancel(() => { this.swipeX = 0; this.swipeArmed = false; })
    )
  }
}

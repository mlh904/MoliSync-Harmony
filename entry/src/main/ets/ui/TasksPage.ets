// 首页 · 同步任务：当前服务器卡片、任务卡、队列、未完成运行提示、新建 FAB。
import { util } from '@kit.ArkTS';
import { curves } from '@kit.ArkUI';
import { runtime, bumpRevision } from './Runtime';
import { SyncTask, ServerConfig, ActiveRunState } from '../model/Models';
import { formatDateTime } from '../model/Format';
import { taskStatusLabel, taskStatusKey, taskStatusColor, taskPrimaryAction } from './UiUtil';
import { duplicateTaskCopy } from '../model/TaskDraft';
import { hapticEnabledNow, tapHaptic } from './Immersive';
import { ServerInProgressProbe } from '../sync/ServerProgress';
import { confirmServerInProgress } from './RunGuard';
import { taskCover } from '../model/TaskCover';

// 第九轮：任务卡上的服务器只读摘要（「进行中 · 服务器」徽标 + 百分比 + 当前文件）。
interface TaskServerBadge {
  taskId: string;
  inProgress: boolean;
  serverMissing: boolean;
  found: boolean;
  percent: number;
  currentFile: string;
  synced: number;
  total: number;
  snapshotAt: number;
}

@Component
export struct TasksPage {
  @StorageLink('msRev') @Watch('onRev') rev: number = 0;
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State tasks: SyncTask[] = [];
  @State servers: ServerConfig[] = [];
  @State activeName: string = '';
  @State activeAddress: string = '';
  @State runningId: string = '';
  @State queuedIds: string[] = [];
  @State resume: ActiveRunState | null = null;
  @State serverTaskId: string = '';
  @State serverLine: string = '';
  @State serverBadges: TaskServerBadge[] = [];
  @State fabDown: boolean = false;
  onNewTask: () => void = () => {};
  onEditTask: (id: string) => void = () => {};
  onOpenProgress: (taskId: string) => void = () => {};
  onOpenServers: () => void = () => {};

  aboutToAppear(): void { this.reload(); }
  onRev(): void { this.reload(); }

  private reload(): void {
    this.servers = runtime.store.servers.slice();
    const server = runtime.store.activeServer();
    this.activeName = server !== undefined ? server.name : '';
    this.activeAddress = server !== undefined ? server.address : '';
    const activeId = runtime.store.activeServerId;
    this.tasks = runtime.store.tasks.filter((t: SyncTask): boolean => t.serverId === activeId);
    this.runningId = runtime.activeTaskId;
    this.queuedIds = runtime.queue.list();
    // 第十一轮：横幅由 runtime.resumeHint() 统一裁决 —— 服务器有进行中任务 / 已结束 / 已忽略都不显示。
    this.resume = runtime.resumeHint();
    // 第七轮：打开 App 时从服务器重建的监控快照（只在当前显示的 snapshot 属于某个任务时生效）。
    const snap = runtime.snapshot;
    if (snap.serverDriven && snap.taskId.length > 0) {
      this.serverTaskId = snap.taskId;
      if (snap.serverMissing) this.serverLine = '服务器无此任务（按任务 ID 与源/目标路径都没找到）';
      else if (snap.phase === 'copying') this.serverLine = `服务器端同步中 ${snap.percent}%（${snap.synced}/${snap.total} 完成）· App 仅监控`;
      else if (snap.phase === 'waiting') this.serverLine = `服务器端排队等待（${snap.total} 个任务）· App 仅监控`;
      else if (snap.result === 'failed') this.serverLine = `服务器端已结束 · 有失败（${snap.failed}）`;
      else if (snap.result === 'stopped') this.serverLine = '服务器端任务已取消';
      else this.serverLine = `服务器端已完成 ${snap.synced}/${snap.total}（${snap.percent}%）`;
    } else {
      this.serverTaskId = '';
      this.serverLine = '';
    }
    // 第九轮：每个任务各自的服务器只读摘要（打开 App / 刷新后自动恢复「进行中 · 服务器」徽标）。
    const badges: TaskServerBadge[] = [];
    for (const task of this.tasks) {
      const summary = runtime.serverSummaryFor(task.id);
      if (summary === null) continue;
      badges.push({
        taskId: task.id, inProgress: summary.inProgress, serverMissing: summary.serverMissing,
        found: summary.found, percent: summary.percent, currentFile: summary.currentFile,
        synced: summary.synced, total: summary.total, snapshotAt: summary.snapshotAt
      });
    }
    this.serverBadges = badges;
  }

  private badgeFor(taskId: string): TaskServerBadge | null {
    for (const b of this.serverBadges) {
      if (b.taskId === taskId) return b;
    }
    return null;
  }

  private badgeActive(taskId: string): boolean {
    const b = this.badgeFor(taskId);
    return b !== null && b.inProgress === true;
  }

  private badgeSummary(taskId: string): string {
    const b = this.badgeFor(taskId);
    if (b === null) return '';
    if (b.currentFile.length > 0) return `${b.percent}% · ${b.currentFile}`;
    return `${b.percent}% · ${b.synced}/${b.total} 完成`;
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch (_) {}
  }

  private queuePosition(taskId: string): number {
    return this.queuedIds.indexOf(taskId) + 1;
  }

  // The live snapshot is the single source of truth for the tail of the state machine
  // (执行中 / 已暂停 / 停止中). Everything else is persisted on the task itself.
  private isPausedFor(task: SyncTask): boolean {
    return this.runningId === task.id && runtime.snapshot.paused;
  }

  private isStoppingFor(task: SyncTask): boolean {
    return this.runningId === task.id && runtime.snapshot.stopRequested;
  }

  private statusKeyFor(task: SyncTask): string {
    return taskStatusKey(task, this.runningId === task.id, this.queuePosition(task.id) > 0,
      this.isPausedFor(task), this.isStoppingFor(task), this.badgeActive(task.id));
  }

  // 第十二轮：本机在跑 / 服务器对账有进行中 → 主按钮是「查看进度」，否则才是「运行」。
  private primaryAction(task: SyncTask): string {
    return taskPrimaryAction(this.runningId === task.id, this.badgeActive(task.id));
  }

  private runTask(task: SyncTask): void {
    if (!task.enabled) { this.toast('任务已停用，请先启用'); return; }
    if (runtime.isRunning(task.id)) { this.onOpenProgress(task.id); return; }
    if (runtime.isQueued(task.id)) { this.onOpenProgress(task.id); return; }
    // 第九轮：真正「运行」前先只读查询服务器上是否已有该任务未完成的复制任务；
    // 有 → 先提示「服务器已有进行中任务」，默认只看进度、不重复提交；用户确认才续跑补提交。
    runtime.probeServerInProgress(task.id).then((probe: ServerInProgressProbe): void => {
      if (probe.inProgress) {
        this.confirmServerInProgress(task, probe);
        return;
      }
      this.enqueueTask(task.id);
    }).catch((): void => { this.enqueueTask(task.id); });
  }

  private enqueueTask(taskId: string): void {
    if (runtime.enqueue(taskId)) this.onOpenProgress(taskId);
    else this.toast('无法加入队列，请稍后再试');
  }

  private confirmServerInProgress(task: SyncTask, probe: ServerInProgressProbe): void {
    confirmServerInProgress(task.name, probe,
      () => { this.onOpenProgress(task.id); },
      () => { this.enqueueTask(task.id); });
  }

  private toggleTask(task: SyncTask): void {
    runtime.store.setTaskEnabled(task.id, !task.enabled).then(() => { bumpRevision(); runtime.refreshTaskCard(task.id); }).catch(() => {
      this.toast('修改启用状态失败');
    });
  }

  private duplicateTask(task: SyncTask): void {
    const copy = duplicateTaskCopy(task, util.generateRandomUUID(true), ' 副本', Date.now());
    runtime.store.saveTask(copy).then(() => {
      bumpRevision();
      this.toast(`已复制为「${copy.name}」`);
    }).catch(() => { this.toast('复制任务失败'); });
  }

  private confirmDelete(task: SyncTask): void {
    AlertDialog.show({
      title: '删除任务',
      message: `确定删除「${task.name}」吗？已产生的执行记录会保留。`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除', fontColor: '#E5484D',
        action: () => { runtime.store.deleteTask(task.id).then(() => { bumpRevision(); runtime.refreshTaskCard(task.id); }).catch(() => {}); }
      }
    });
  }

  private resumeRun(): void {
    if (this.resume === null) return;
    const task = runtime.store.tasks.find((t: SyncTask): boolean => t.id === this.resume!.taskId);
    if (task === undefined) { this.toast('原任务已不存在，无法恢复'); return; }
    this.toast(`从上次中断处继续：${this.resume.lastFile.length > 0 ? this.resume.lastFile : this.resume.phase}`);
    // 第十一轮：清掉旧记录后走既有流程 —— 先查服务器防重复，再扫描比对一次性补下发剩余。
    runtime.consumeResumeHint();
    this.runTask(task);
  }

  private dismissResume(): void {
    if (this.resume === null) return;
    const runId = this.resume.runId;
    // 第十一轮：按运行记录 ID 落盘忽略标记（同一条记录永不再弹），并清掉当前未完成记录。
    runtime.dismissResumeHint(runId).then(() => { bumpRevision(); }).catch(() => {});
  }

  @Builder
  serverCard() {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        SymbolGlyph($r('sys.symbol.cloud')).fontSize(26).fontColor([$r('sys.color.brand')])
        SymbolGlyph($r('sys.symbol.circle_fill')).fontSize(12)
          .fontColor([this.servers.length > 0 ? '#2EA44F' : $r('sys.color.icon_tertiary')])
      }.width(30).height(30)
      Column({ space: 2 }) {
        Row({ space: 5 }) {
          Text(this.activeName.length > 0 ? this.activeName : '还没有服务器').fontSize(15).fontWeight(600)
            .fontColor($r('sys.color.font_primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          SymbolGlyph($r('sys.symbol.circle_fill')).fontSize(12)
            .fontColor([this.servers.length > 0 ? '#2EA44F' : '#8A8F98'])
        }
        Text(this.activeAddress.length > 0 ? this.activeAddress : '点击添加 OpenList 服务器').fontSize(12)
          .fontColor($r('sys.color.font_secondary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(this.servers.length > 1 ? `切换 (${this.servers.length})` : '管理').fontSize(12).fontColor($r('sys.color.brand'))
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
    }
    .width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => this.onOpenServers())
  }

  @Builder
  taskCard(task: SyncTask) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        // 第十六轮：每个任务自动配色首字母封面块（同名稳定同色）。
        Stack({ alignContent: Alignment.Center }) {
          Text(taskCover(task.name).letter).fontSize(18).fontWeight(800).fontColor('#FFFFFF')
        }.width(42).height(42).borderRadius(12).backgroundColor(taskCover(task.name).color)

        Column({ space: 5 }) {
          Row({ space: 6 }) {
            SymbolGlyph(task.enabled ? $r('sys.symbol.arrow_2_circlepath') : $r('sys.symbol.circle'))
              .fontSize(16).fontColor([taskStatusColor(this.statusKeyFor(task))])
            Text(task.name).fontSize(17).fontWeight(700).fontColor($r('sys.color.font_primary')).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(taskStatusLabel(task, this.runningId === task.id, this.queuePosition(task.id) > 0,
              this.isPausedFor(task), this.isStoppingFor(task), this.badgeActive(task.id)))
              .fontSize(11).fontColor(taskStatusColor(this.statusKeyFor(task)))
              .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(10).backgroundColor('#148A8F98')
          }.width('100%')

          // 源 → 目标 一行显示、超长省略
          Text(`源 ${task.sourcePath} → ${task.targetPath}`)
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')

      Text(`单向 · 并发由服务器决定 · 最近运行 ${task.lastRunAt > 0 ? formatDateTime(task.lastRunAt) : (this.serverTaskId === task.id ? '服务器端有任务' : '从未')}`)
        .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')

      if (this.serverTaskId === task.id && this.serverLine.length > 0) {
        Text(this.serverLine).fontSize(11).fontColor($r('sys.color.brand')).width('100%')
          .padding({ left: 8, right: 8, top: 4, bottom: 4 }).borderRadius(8).backgroundColor($r('sys.color.background_secondary'))
      }

      if (this.badgeActive(task.id)) {
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.cloud')).fontSize(14).fontColor(['#3E7BFA'])
            Text('进行中 · 服务器').fontSize(11).fontWeight(700).fontColor('#3E7BFA')
            Text(this.badgeSummary(task.id)).fontSize(11).fontColor($r('sys.color.font_secondary')).layoutWeight(1)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
          }.width('100%')
          Progress({ value: this.badgeFor(task.id) !== null ? this.badgeFor(task.id)!.percent : 0, total: 100, type: ProgressType.Linear })
            .width('100%').height(4)
        }.width('100%').padding({ left: 8, right: 8, top: 5, bottom: 5 }).borderRadius(10)
          .backgroundColor('#143E7BFA')
          .onClick(() => this.onOpenProgress(task.id))
      } else if (this.runningId === task.id) {
        // 本机正在跑：进度条（百分比来自 runtime.snapshot）
        Progress({ value: runtime.snapshot.percent, total: 100, type: ProgressType.Linear })
          .width('100%').height(4)
      }

      if (this.queuePosition(task.id) > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.clock')).fontSize(16).fontColor(['#7A5AF8'])
          Text(`排队中 · 第 ${this.queuePosition(task.id)} 位`).fontSize(12).fontColor('#7A5AF8').layoutWeight(1)
          Button() { SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(18).fontColor([$r('sys.color.font_secondary')]) }
            .width(40).height(40).borderRadius(20).backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => { runtime.moveQueuedUp(task.id); bumpRevision(); })
          Button() { SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(18).fontColor([$r('sys.color.font_secondary')]) }
            .width(40).height(40).borderRadius(20).backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => { runtime.moveQueuedDown(task.id); bumpRevision(); })
          Button() { SymbolGlyph($r('sys.symbol.xmark_circle')).fontSize(18).fontColor(['#E5484D']) }
            .width(40).height(40).borderRadius(20).backgroundColor(Color.Transparent)
            .onClick(() => { runtime.cancelQueued(task.id); bumpRevision(); })
        }.width('100%')
      }

      Row({ space: 4 }) {
        if (this.primaryAction(task) === 'progress') {
          // 第十二轮：服务器有进行中任务（或本机正在跑）→ 主按钮「查看进度」直达详情（只读）。
          Button() {
            Row({ space: 4 }) {
              if (this.runningId === task.id) {
                SymbolGlyph($r('sys.symbol.play_circle_fill')).fontSize(16).fontColor([$r('sys.color.font_on_primary')])
              }
              Text('查看进度').fontSize(13).fontColor($r('sys.color.font_on_primary'))
            }
          }.height(40).fontSize(13).borderRadius(20).layoutWeight(1)
            .padding({ left: 6, right: 6 })
            .backgroundColor($r('sys.color.brand'))
            .accessibilityText('查看进度')
            .onClick(() => this.onOpenProgress(task.id))
          if (this.runningId !== task.id && this.badgeActive(task.id)) {
            // 「运行」降为次要按钮：点它仍会先向服务器预检 → 弹「服务器已有进行中任务」确认，绝不误触重复下发。
            Button('运行').height(40).fontSize(12).borderRadius(20)
              .padding({ left: 8, right: 8 })
              .backgroundColor($r('sys.color.comp_background_secondary'))
              .fontColor($r('sys.color.font_secondary'))
              .accessibilityText('运行（服务器已有任务，点按会先确认）')
              .onClick(() => this.runTask(task))
          }
        } else {
          Button() {
            Row({ space: 5 }) {
              SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
              Text('运行').fontSize(13).fontColor($r('sys.color.font_on_primary'))
            }
          }.height(40).fontSize(13).borderRadius(20).layoutWeight(1)
            .backgroundColor($r('sys.color.brand'))
            .onClick(() => this.runTask(task))
        }
        Button() { SymbolGlyph($r('sys.symbol.square_and_pencil')).fontSize(18).fontColor([$r('sys.color.font_primary')]) }
          .width(40).height(40).borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .accessibilityText('编辑任务')
          .onClick(() => this.onEditTask(task.id))
        Button() { SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(18).fontColor([$r('sys.color.font_primary')]) }
          .width(40).height(40).borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .accessibilityText('复制任务')
          .onClick(() => this.duplicateTask(task))
        Button() { SymbolGlyph($r('sys.symbol.power')).fontSize(18).fontColor([task.enabled ? $r('sys.color.font_primary') : $r('sys.color.brand')]) }
          .width(40).height(40).borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .accessibilityText(task.enabled ? '停用任务' : '启用任务')
          .onClick(() => this.toggleTask(task))
        Button() { SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor(['#E5484D']) }
          .width(40).height(40).borderRadius(20)
          .backgroundColor(Color.Transparent)
          .accessibilityText('删除任务')
          .onClick(() => this.confirmDelete(task))
      }.width('100%')
    }
    .width('100%').padding(14).borderRadius(20).backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => { if (this.badgeFor(task.id) !== null) this.onOpenProgress(task.id); })
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        Row() {
          Text('同步任务').fontSize(26).fontWeight(700).fontColor($r('sys.color.font_primary'))
          Blank()
          if (this.runningId.length > 0) {
            Row({ space: 4 }) {
              LoadingProgress().width(14).height(14)
              Text('运行中').fontSize(12).fontColor($r('sys.color.brand'))
            }.onClick(() => this.onOpenProgress(this.runningId))
          }
        }.width('100%').height(48).padding({ left: 2, right: 2 })

        // 顶部标题栏下沿：一条极细的光感高光分隔线（官方材质不覆盖自定义标题栏，最接近做法）。
        Row().width('100%').height(1).margin({ bottom: 6 })
          .linearGradient({ angle: 90, colors: [['#00000000', 0.0], [$r('app.color.app_glass_highlight'), 0.5], ['#00000000', 1.0]] })

        this.serverCard()

        if (this.resume !== null) {
          Column({ space: 6 }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle')).fontSize(16).fontColor(['#D98A2B'])
              Text('上次运行未完成').fontSize(13).fontWeight(600).fontColor('#D98A2B')
              Blank()
              Text(formatDateTime(this.resume.startedAt)).fontSize(11).fontColor($r('sys.color.font_tertiary'))
            }.width('100%')
            Text(`「${this.resume.taskName}」停在 ${this.resume.lastFile.length > 0 ? this.resume.lastFile : this.resume.phase} · 已完成 ${this.resume.synced} / ${this.resume.total}`)
              .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
            Row({ space: 8 }) {
              Button('恢复续跑').height(40).fontSize(12).borderRadius(20)
                .backgroundColor($r('sys.color.brand')).fontColor($r('sys.color.font_on_primary'))
                .onClick(() => this.resumeRun())
              Button('忽略').height(40).fontSize(12).borderRadius(20)
                .backgroundColor($r('sys.color.comp_background_secondary')).fontColor($r('sys.color.font_secondary'))
                .onClick(() => this.dismissResume())
            }.width('100%').justifyContent(FlexAlign.End)
          }.width('100%').padding(12).borderRadius(16).backgroundColor('#1FD98A2B').margin({ top: 10 })
        }

        if (this.servers.length === 0) {
          Column({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.cloud_and_arrow_down')).fontSize(54).fontColor([$r('sys.color.icon_tertiary')])
            Text('还没有 OpenList 服务器').fontSize(17).fontWeight(600).fontColor($r('sys.color.font_primary'))
            Text('点击上面的卡片，填写地址和 Token 密钥即可连接').fontSize(13).fontColor($r('sys.color.font_secondary'))
            Button('添加服务器').height(40).fontSize(14).borderRadius(20)
              .backgroundColor($r('sys.color.brand')).fontColor($r('sys.color.font_on_primary'))
              .onClick(() => this.onOpenServers())
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else if (this.tasks.length === 0) {
          Column({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.arrow_2_circlepath')).fontSize(54).fontColor([$r('sys.color.icon_tertiary')])
            Text('还没有同步任务').fontSize(17).fontWeight(600).fontColor($r('sys.color.font_primary'))
            Text('点右下角「+」新建：选好源和目标目录，一键运行就会自动递归比对并批量复制').fontSize(13)
              .fontColor($r('sys.color.font_secondary')).textAlign(TextAlign.Center).padding({ left: 24, right: 24 })
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List({ space: 12 }) {
            ForEach(this.tasks, (task: SyncTask) => {
              ListItem() { this.taskCard(task) }
            }, (task: SyncTask) => `${task.id}:${task.enabled}:${task.lastRunAt}:${task.lastRunResult}:${this.runningId === task.id}:${this.queuePosition(task.id)}:${this.rev}`)
          }
          .layoutWeight(1).width('100%').margin({ top: 10 }).scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
          .padding({ bottom: this.navInset + 92 })
        }
      }
      .width('100%').height('100%')
      .padding({ top: this.statusInset + 8, left: 14, right: 14 })

      // FAB：官方「其他组件」不适用沉浸光感材质（见 PROGRESS R4-0 生效范围），
      // 用最接近的静态光感：品牌渐变 + 细高光描边 + 轻阴影 + 按压缩放回弹。
      Button() {
        SymbolGlyph($r('sys.symbol.plus')).fontSize(26).fontColor([$r('sys.color.font_on_primary')])
      }
      .width(54).height(54).borderRadius(27)
      .linearGradient({ angle: 135, colors: [['#5E97FF', 0.0], ['#2F6BFF', 1.0]] })
      .border({ width: 1, color: '#66FFFFFF' })
      .shadow({ radius: 16, color: '#333E7BFA', offsetY: 6 })
      .scale({ x: this.fabDown ? 0.92 : 1, y: this.fabDown ? 0.92 : 1 })
      .animation({ curve: curves.springMotion(0.3, 0.7) })
      .margin({ right: 18, bottom: this.navInset + 88 })
      .accessibilityText('新建同步任务')
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) this.fabDown = true;
        else if (event.type === TouchType.Up || event.type === TouchType.Cancel) this.fabDown = false;
      })
      .onClick(() => { if (hapticEnabledNow()) tapHaptic(); this.onNewTask(); })
    }.width('100%').height('100%')
  }
}

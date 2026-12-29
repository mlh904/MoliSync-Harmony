// 执行记录：历史运行列表。
// 第九轮：服务器上有进行中复制任务的记录置顶（「进行中 · 服务器」）；未匹配到本机同步任务的
// OpenList 服务器复制任务单列「服务器任务」可点看（只读查看进度）。
import { runtime, bumpRevision } from './Runtime';
import { RunRecord, ServerTaskView } from '../model/Models';
import { formatDuration, formatTime, formatClock } from '../model/Format';
import { resultLabel, resultColor } from './UiUtil';

function resultIcon(result: string): Resource {
  if (result === 'success') return $r('sys.symbol.checkmark_circle_fill');
  if (result === 'failed') return $r('sys.symbol.exclamationmark_circle');
  if (result === 'stopped') return $r('sys.symbol.stop_circle_fill');
  return $r('sys.symbol.clock');
}

interface ActiveServerCard {
  taskId: string;
  taskName: string;
  percent: number;
  currentFile: string;
  total: number;
  synced: number;
  snapshotAt: number;
}

@Component
export struct RecordsPage {
  @StorageLink('msRev') @Watch('onRev') rev: number = 0;
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State records: RunRecord[] = [];
  @State activeServers: ActiveServerCard[] = [];
  @State serverViews: ServerTaskView[] = [];
  onOpenRecord: (recordId: string) => void = () => {};
  onOpenTask: (taskId: string) => void = () => {};
  onOpenServerTask: (tid: string) => void = () => {};

  aboutToAppear(): void { this.reload(); }
  onRev(): void { this.reload(); }

  private reload(): void {
    this.records = runtime.store.records.slice();
    // 第九轮：服务器上仍在复制的任务 → 置顶的「进行中 · 服务器」记录卡（只读摘要在打开 App 时查回）。
    const active: ActiveServerCard[] = [];
    for (const task of runtime.store.tasks) {
      const summary = runtime.serverSummaryFor(task.id);
      if (summary === null || !summary.inProgress) continue;
      active.push({
        taskId: task.id, taskName: task.name, percent: summary.percent,
        currentFile: summary.currentFile, total: summary.total,
        synced: summary.synced, snapshotAt: summary.snapshotAt
      });
    }
    this.activeServers = active;
    this.serverViews = runtime.serverTaskViews.slice();
  }

  private confirmClear(): void {
    AlertDialog.show({
      title: '清空执行记录',
      message: '将清空本机保存的所有历史执行记录（不影响已同步的文件）。',
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '清空', fontColor: '#E5484D',
        action: () => { runtime.store.clearRecords().then(() => { bumpRevision(); }).catch(() => {}); }
      }
    });
  }

  @Builder
  activeServerCard(card: ActiveServerCard) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(card.taskName).fontSize(16).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('进行中 · 服务器').fontSize(11).fontColor('#3E7BFA')
          .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(10).backgroundColor('#143E7BFA')
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
      }.width('100%')
      Text(`${card.percent}% · ${card.currentFile.length > 0 ? card.currentFile : `${card.synced}/${card.total} 完成`}`)
        .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(`进度来自 OpenList 服务器 · 更新于 ${formatClock(card.snapshotAt)}`)
        .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
    }
    .width('100%').padding(14).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => this.onOpenTask(card.taskId))
  }

  @Builder
  serverTaskCard(view: ServerTaskView) {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text(view.name).fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${view.progress}%`).fontSize(12).fontColor($r('sys.color.font_secondary'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
      }.width('100%')
      Text(view.srcPath.length > 0 ? `${view.srcPath} → ${view.dstPath}` : 'OpenList 服务器复制任务')
        .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%').padding(14).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => this.onOpenServerTask(view.tid))
  }

  @Builder
  recordCard(record: RunRecord) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(record.taskName).fontSize(16).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        SymbolGlyph(resultIcon(record.result)).fontSize(16).fontColor([resultColor(record.result)])
        Text(resultLabel(record.result)).fontSize(11).fontColor(resultColor(record.result))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 }).borderRadius(10).backgroundColor('#148A8F98')
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
      }.width('100%')
      Text(`${formatTime(record.startedAt)} · 用时 ${formatDuration(record.durationMs)}`).fontSize(12)
        .fontColor($r('sys.color.font_secondary')).width('100%')
      Row({ space: 12 }) {
        Text(`总数 ${record.total}`).fontSize(12).fontColor($r('sys.color.font_secondary'))
        Row({ space: 2 }) {
          SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(13).fontColor(['#2EA44F'])
          Text(`成功 ${record.synced}`).fontSize(12).fontColor('#2EA44F')
        }
        Text(`跳过 ${record.skipped}`).fontSize(12).fontColor($r('sys.color.font_secondary'))
        Row({ space: 2 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(13).fontColor(['#E5484D'])
          Text(`失败 ${record.failed}`).fontSize(12).fontColor('#E5484D')
        }
      }.width('100%')
    }
    .width('100%').padding(14).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))
    .onClick(() => this.onOpenRecord(record.id))
  }

  build() {
    Column() {
      Row() {
        Text('执行记录').fontSize(26).fontWeight(700).fontColor($r('sys.color.font_primary'))
        Blank()
        if (this.records.length > 0) {
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.trash')).fontSize(16).fontColor([$r('sys.color.font_secondary')])
              Text('清空').fontSize(12).fontColor($r('sys.color.font_secondary'))
            }
          }.height(40).borderRadius(20)
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => this.confirmClear())
        }
      }.width('100%').height(48)

      if (this.activeServers.length === 0 && this.serverViews.length === 0 && this.records.length === 0) {
        Column({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.clock')).fontSize(50).fontColor([$r('sys.color.icon_tertiary')])
          Text('还没有执行记录').fontSize(16).fontWeight(600).fontColor($r('sys.color.font_primary'))
          Text('运行一次同步任务后，这里会保存每次的结果、明细与日志').fontSize(13).fontColor($r('sys.color.font_secondary'))
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          if (this.activeServers.length > 0) {
            ListItem() {
              Text('进行中记录（服务器）').fontSize(12).fontWeight(600).fontColor($r('sys.color.font_secondary')).width('100%')
            }
            ForEach(this.activeServers, (card: ActiveServerCard) => {
              ListItem() { this.activeServerCard(card) }
            }, (card: ActiveServerCard) => `active:${card.taskId}:${card.percent}`)
          }
          if (this.serverViews.length > 0) {
            ListItem() {
              Text('服务器任务（未匹配到本机同步任务）').fontSize(12).fontWeight(600)
                .fontColor($r('sys.color.font_secondary')).width('100%')
            }
            ForEach(this.serverViews, (view: ServerTaskView) => {
              ListItem() { this.serverTaskCard(view) }
            }, (view: ServerTaskView) => `srv:${view.tid}:${view.state}:${view.progress}`)
          }
          ForEach(this.records, (record: RunRecord) => {
            ListItem() { this.recordCard(record) }
          }, (record: RunRecord) => record.id)
        }.layoutWeight(1).width('100%').margin({ top: 4 }).scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
      }
    }
    .width('100%').height('100%')
    .padding({ top: this.statusInset + 8, bottom: this.navInset + 92, left: 14, right: 14 })
  }
}

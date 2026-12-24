// 茉莉同步 · 桌面服务卡片（2x2 / 2x4 宽版）—— 第十三轮：右下角手动刷新按钮。
// 本轮不设任何定时刷新（form_config.json updateEnabled=false / updateDuration=0）：
// 只有用户点右下角「刷新」才由 postCardAction message 事件触发 FormExtensionAbility 的
// onFormEvent 去只读查一次 OpenList（不打开 App、不运行任务）；刷新中按钮禁用防连点。
// 数据由 EntryFormAbility / FormBridge 通过 FormBindingData 推送（App 查询服务器后写入），
// 卡片自己不长驻轮询，只在顶部标注「更新时间」。
// 左侧大区：当前进行中任务进度（任务名 / 百分比 / 已完成·总数 / 进度条 / 当前文件 / 本次预计完成 / 点按提示 逐行）；
//          无进行中时显示空闲 + 上次结果。点左侧只读进 App 详情，绝不运行。
// 右侧小栏：每个同步任务一栏（状态点 + 任务名 + 运行按钮）；点栏身只读进详情；
//          点运行按钮只带 taskId 打开 App —— 由 App 内统一防重复预检 + 确认后才入队。
import { WidgetTaskRow } from '../WidgetModel';
import { CardLeftSpec, cardLeftSpec } from '../CardLayout';

interface CardActionParams {
  molisyncCardAction?: string;
  molisyncCardTaskId?: string;
  molisyncCardEvent?: string;
}

interface CardActionArg {
  action: string;
  bundleName?: string;
  abilityName?: string;
  params?: CardActionParams;
}

// 官方卡片样例的写法：@Entry 绑定自己的 LocalStorage，@LocalStorageProp 才能接到 FormBindingData 的字段。
let widgetStorage: LocalStorage = new LocalStorage();

@Entry(widgetStorage)
@Component
struct TaskWidgetCard {
  @LocalStorageProp('dimension') dimension: string = '2*2';
  @LocalStorageProp('updatedText') updatedText: string = '未更新';
  @LocalStorageProp('leftStateKey') leftStateKey: string = 'empty';
  @LocalStorageProp('leftTaskId') leftTaskId: string = '';
  @LocalStorageProp('leftTitle') leftTitle: string = '空闲';
  @LocalStorageProp('leftStateText') leftStateText: string = '空闲';
  @LocalStorageProp('leftPercent') leftPercent: string = '0';
  @LocalStorageProp('leftCountText') leftCountText: string = '';
  @LocalStorageProp('leftFileText') leftFileText: string = '';
  @LocalStorageProp('leftEtaText') leftEtaText: string = '';
  @LocalStorageProp('leftEtaShortText') leftEtaShortText: string = '';
  @LocalStorageProp('leftResultText') leftResultText: string = '';
  @LocalStorageProp('leftHintText') leftHintText: string = '点按查看任务 · 只读';
  @LocalStorageProp('taskRowsJson') taskRowsJson: string = '[]';
  @LocalStorageProp('taskCount') taskCount: string = '0';
  @LocalStorageProp('moreText') moreText: string = '';
  @LocalStorageProp('refreshState') refreshState: string = 'idle';
  @LocalStorageProp('refreshText') refreshText: string = '刷新';
  @LocalStorageProp('refreshDisabled') refreshDisabled: string = '0';
  @LocalStorageProp('refreshNoticeText') refreshNoticeText: string = '';

  private isLive(): boolean {
    return this.leftStateKey === 'live' || this.leftStateKey === 'paused';
  }

  private percentValue(): number {
    const n: number = Number(this.leftPercent);
    if (!Number.isFinite(n)) return 0;
    if (n < 0) return 0;
    if (n > 100) return 100;
    return n;
  }

  private rows(): WidgetTaskRow[] {
    try {
      const parsed = JSON.parse(this.taskRowsJson) as WidgetTaskRow[];
      if (Array.isArray(parsed)) return parsed;
    } catch (_) {}
    return [];
  }

  private rowLimit(): number {
    return this.dimension === '2*4' ? 5 : 3;
  }

  private isCompact(): boolean {
    return this.dimension !== '2*4';
  }

  private rowColor(key: string): ResourceColor {
    if (key === 'live') return $r('sys.color.brand');
    if (key === 'paused') return '#D98A2B';
    if (key === 'failed') return '#E5484D';
    if (key === 'stopped') return '#D98A2B';
    if (key === 'disabled') return $r('sys.color.font_tertiary');
    return $r('sys.color.font_secondary');
  }

  private tapLeft(): void {
    // 只读：打开 App 的该任务进度详情（leftTaskId 为空时 App 回到任务列表），不运行。
    const arg: CardActionArg = {
      action: 'router', bundleName: 'com.molisync.app', abilityName: 'EntryAbility',
      params: { molisyncCardAction: 'progress', molisyncCardTaskId: this.leftTaskId }
    };
    postCardAction(this, arg);
  }

  private tapRow(row: WidgetTaskRow): void {
    // 只读：点栏身进该任务详情 / 列表，不运行。
    const arg: CardActionArg = {
      action: 'router', bundleName: 'com.molisync.app', abilityName: 'EntryAbility',
      params: { molisyncCardAction: 'open', molisyncCardTaskId: row.taskId }
    };
    postCardAction(this, arg);
  }

  private tapRun(row: WidgetTaskRow): void {
    // 第十二轮：卡片上不直接下发。只把 taskId 交给 App，由 App 做服务器防重复预检 → 确认 → 才入队。
    const arg: CardActionArg = {
      action: 'router', bundleName: 'com.molisync.app', abilityName: 'EntryAbility',
      params: { molisyncCardAction: 'run', molisyncCardTaskId: row.taskId }
    };
    postCardAction(this, arg);
  }

  private tapRefresh(): void {
    // 第十三轮：右下角手动刷新 → postCardAction message 事件，只到 FormExtensionAbility
    // 的 onFormEvent（查 OpenList 只读进度并 updateForm），不拉起 App、不入队、不运行。
    if (this.refreshDisabled === '1') return;
    const arg: CardActionArg = {
      action: 'message',
      params: { molisyncCardEvent: 'refresh' }
    };
    postCardAction(this, arg);
  }

  @Builder
  refreshButton(compact: boolean) {
    Button() {
      Row({ space: 3 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(compact ? 11 : 13)
          .fontColor([this.refreshState === 'failed' ? '#E5484D' : $r('sys.color.brand')])
        Text(this.refreshText)
          .fontSize(compact ? 9 : 10)
          .fontColor(this.refreshState === 'failed' ? '#E5484D' : $r('sys.color.brand'))
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
    }
    .height(compact ? 22 : 26)
    // 第十三轮验收修复：只放大热区（不改图标大小/不占布局高度），
    // 视觉按钮最小宽 48/56vp、热区 32vp 高（≥ 40×32vp），向下扩伸手感更好且不会压到上方任务小栏的「运行」按钮。
    .constraintSize({ minWidth: compact ? 48 : 56 })
    .responseRegion({ x: 0, y: 0, width: '100%', height: 32 })
    .padding({ left: compact ? 6 : 9, right: compact ? 6 : 9 })
    .borderRadius(compact ? 11 : 13)
    .backgroundColor($r('sys.color.comp_background_secondary'))
    .border({ width: 1, color: $r('sys.color.comp_divider') })
    .enabled(this.refreshDisabled !== '1')
    .opacity(this.refreshDisabled === '1' ? 0.55 : 1)
    .accessibilityText(this.refreshDisabled === '1' ? '刷新中' : '手动刷新任务进度')
    .onClick(() => this.tapRefresh())
  }

  @Builder
  refreshBar(compact: boolean) {
    Row({ space: 6 }) {
      Text(this.refreshNoticeText)
        .fontSize(9)
        .fontColor(this.refreshState === 'failed' ? '#E5484D' : $r('sys.color.font_tertiary'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
      this.refreshButton(compact)
    }
    .width('100%').alignItems(VerticalAlign.Center)
  }

  // 第十五轮：左侧文本列的统一几何（行高 / 字号 / 行间距）来自纯逻辑 CardLayout.ets，
  // 六个信息点逐行排版：任务名 → 百分比 → 进度条 → 当前文件 → 预计完成 → 点按提示。
  private leftSpec(): CardLeftSpec {
    return cardLeftSpec(this.isCompact() ? '2*2' : '2*4');
  }

  @Builder
  leftBlock(compact: boolean) {
    Column({ space: this.leftSpec().lineGap }) {
      Row({ space: 4 }) {
        Text(this.leftTitle)
          .fontSize(this.leftSpec().titleFont).lineHeight(this.leftSpec().titleLine)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        if (this.isLive()) {
          Text(this.leftStateText)
            .fontSize(this.leftSpec().stateFont).lineHeight(this.leftSpec().stateLine)
            .fontColor(this.leftStateKey === 'paused' ? '#D98A2B' : $r('sys.color.brand'))
            .maxLines(1)
        }
      }
      .width('100%').alignItems(VerticalAlign.Center)

      if (this.isLive()) {
        Row({ space: 4 }) {
          Text(`${this.leftPercent}%`)
            .fontSize(this.leftSpec().percentFont).lineHeight(this.leftSpec().percentLine)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.leftStateKey === 'paused' ? '#D98A2B' : $r('sys.color.brand'))
          Text(this.leftCountText)
            .fontSize(this.leftSpec().countFont).lineHeight(this.leftSpec().countLine)
            .fontColor($r('sys.color.font_secondary')).maxLines(1).layoutWeight(1)
        }
        .width('100%').alignItems(VerticalAlign.Bottom)

        Progress({ value: this.percentValue(), total: 100, type: ProgressType.Linear })
          .color($r('sys.color.brand')).height(this.leftSpec().progressHeight).width('100%')

        Text(this.leftFileText)
          .fontSize(this.leftSpec().fileFont).lineHeight(this.leftSpec().fileLine)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')

        // 2x2 用同口径短文案（预计 HH:MM）；宽版写全「本次预计完成 HH:MM」。
        Text(compact ? this.leftEtaShortText : this.leftEtaText)
          .fontSize(this.leftSpec().etaFont).lineHeight(this.leftSpec().etaLine)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      } else {
        Text(this.leftStateText)
          .fontSize(this.leftSpec().idleStateFont).lineHeight(this.leftSpec().idleStateLine)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_secondary')).maxLines(1).width('100%')
        Text(this.leftResultText)
          .fontSize(this.leftSpec().idleResultFont).lineHeight(this.leftSpec().idleResultLine)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }
      Blank()
      Text(this.leftHintText)
        .fontSize(this.leftSpec().hintFont).lineHeight(this.leftSpec().hintLine)
        .fontColor($r('sys.color.font_tertiary'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
    }
    .layoutWeight(compact ? 1 : 3).height('100%').alignItems(HorizontalAlign.Start)
    .onClick(() => this.tapLeft())
  }

  @Builder
  taskRowItem(row: WidgetTaskRow) {
    Row({ space: this.isCompact() ? 2 : 4 }) {
      SymbolGlyph($r('sys.symbol.circle_fill'))
        .fontSize(this.isCompact() ? 6 : 8).fontColor([this.rowColor(row.stateKey)])
      Column({ space: 0 }) {
        Text(row.name)
          .fontSize(this.isCompact() ? 10 : 11).fontColor($r('sys.color.font_primary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        if (!this.isCompact() && row.stateText.length > 0) {
          Text(row.percentText.length > 0 ? `${row.stateText} ${row.percentText}` : row.stateText)
            .fontSize(9).fontColor(this.rowColor(row.stateKey))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        }
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start)
      .onClick(() => this.tapRow(row))

      Button() {
        SymbolGlyph($r('sys.symbol.play_fill')).fontSize(this.isCompact() ? 10 : 12)
          .fontColor([$r('sys.color.font_on_primary')])
      }
      .width(this.isCompact() ? 22 : 26).height(this.isCompact() ? 22 : 26)
      .borderRadius(this.isCompact() ? 11 : 13).padding(0)
      .backgroundColor($r('sys.color.brand'))
      .opacity(row.enabled ? 1 : 0.35)
      .enabled(row.enabled)
      .accessibilityText(`运行 ${row.name}`)
      .onClick(() => this.tapRun(row))
    }
    .width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  taskColumn(compact: boolean) {
    Column({ space: 4 }) {
      if (compact) {
        Text(this.updatedText).fontSize(9).fontColor($r('sys.color.font_tertiary')).maxLines(1).width('100%')
      } else {
        Row({ space: 4 }) {
          Text(`任务 ${this.taskCount}`).fontSize(10).fontColor($r('sys.color.font_tertiary')).layoutWeight(1)
          Text(this.updatedText).fontSize(9).fontColor($r('sys.color.font_tertiary')).maxLines(1)
        }
        .width('100%').alignItems(VerticalAlign.Center)
      }

      if (this.rows().length === 0) {
        Text('还没有同步任务').fontSize(11).fontColor($r('sys.color.font_tertiary'))
          .maxLines(2).width('100%')
      } else {
        ForEach(this.rows().slice(0, this.rowLimit()), (row: WidgetTaskRow) => {
          this.taskRowItem(row)
        }, (row: WidgetTaskRow) => `${row.taskId}:${row.stateKey}:${row.percentText}`)
        if (this.moreText.length > 0) {
          Text(this.moreText).fontSize(9).fontColor($r('sys.color.font_tertiary')).maxLines(1).width('100%')
        }
      }
      Blank()
      if (!compact) {
        Text('点运行 = 打开 App 预检后确认').fontSize(9).fontColor($r('sys.color.font_tertiary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }
    }
    .layoutWeight(compact ? 1 : 2).height('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: compact ? 4 : 8 }).border({ width: { left: 1 }, color: $r('sys.color.comp_divider') })
  }

  @Builder
  squareLayout() {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        this.leftBlock(true)
        this.taskColumn(true)
      }
      .width('100%').layoutWeight(1).alignItems(VerticalAlign.Top)
      // 右下角：手动刷新按钮（2x2 也有）
      this.refreshBar(true)
    }
    .width('100%').height('100%').padding(12).alignItems(HorizontalAlign.Start)
  }

  @Builder
  wideLayout() {
    Column({ space: 4 }) {
      // 第十五轮：原顶部「茉莉同步 + 更新时间」独立标题行已移除（任务小栏已有「任务 N · HH:MM 更新」），
      // 把高度让给左侧六行文本，保证 158vp 高的宽卡里每行都有足够行高、互不重叠。
      Row({ space: 10 }) {
        this.leftBlock(false)
        this.taskColumn(false)
      }
      .width('100%').layoutWeight(1).alignItems(VerticalAlign.Top)
      // 右下角：手动刷新按钮（4x2 也有）
      this.refreshBar(false)
    }
    .width('100%').height('100%').padding(16).alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack() {
      if (this.dimension === '2*4') {
        this.wideLayout()
      } else {
        this.squareLayout()
      }
    }
    .width('100%').height('100%')
    .backgroundColor($r('sys.color.background_primary'))
  }
}

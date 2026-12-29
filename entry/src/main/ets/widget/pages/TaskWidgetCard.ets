// Moli List · 桌面服务卡片（2x2 / 2x4 宽版）—— 第十三轮：右下角手动刷新按钮。
// 本轮不设任何定时刷新（form_config.json updateEnabled=false / updateDuration=0）：
// 只有用户点右下角「刷新」才由 postCardAction message 事件触发 FormExtensionAbility 的
// onFormEvent 去只读查一次 OpenList（不打开 App、不运行任务）；刷新中按钮禁用防连点。
// 数据由 EntryFormAbility / FormBridge 通过 FormBindingData 推送（App 查询服务器后写入），
// 卡片自己不长驻轮询，只在顶部标注「更新时间」。
// 左侧大区：当前进行中任务进度（任务名 / 百分比 / 已完成·总数 / 进度条 / 当前文件 / 本次预计完成 / 点按提示 逐行）；
//          无进行中时显示空闲 + 上次结果。点左侧只读进 App 详情，绝不运行。
// 右侧小栏：固定标题和刷新区，中间纵向滚动。进行中任务只读，空闲任务的运行按钮交给 App 预检与确认。
import { WidgetTaskRow } from '../WidgetModel';
import { CardLeftSpec, cardLeftSpec, CardRightSpec, cardRightSpec } from '../CardLayout';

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

  private isCompact(): boolean {
    return this.dimension !== '2*4';
  }

  private rightSpec(): CardRightSpec {
    return cardRightSpec(this.dimension);
  }

  private refreshNotice(compact: boolean): string {
    if (!compact || this.refreshState !== 'failed') return this.refreshNoticeText;
    const clockStart = this.refreshNoticeText.lastIndexOf(' ');
    return clockStart >= 0 ? `失败 ${this.refreshNoticeText.slice(clockStart + 1)}` : '更新失败';
  }

  private rowStatus(row: WidgetTaskRow): string {
    if (row.percentText.length === 0) return row.stateText;
    const label = this.isCompact() && row.stateKey === 'live' ? '执行' : row.stateText;
    return `${label}${this.isCompact() ? '' : ' '}${row.percentText}`;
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
    if (row.inProgress) {
      this.tapRow(row);
      return;
    }
    if (!row.enabled) return;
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
      Row({ space: 2 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(compact ? 12 : 13)
          .fontColor([this.refreshState === 'failed' ? '#E5484D' : $r('sys.color.brand')])
        Text(this.refreshDisabled === '1' ? '刷新中' : this.refreshText)
          .fontSize(compact ? 8 : 10)
          .fontColor(this.refreshState === 'failed' ? '#E5484D' : $r('sys.color.brand'))
          .maxLines(1)
      }
      .width('100%').height(this.rightSpec().refreshHeight)
      .justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
      .borderRadius(this.rightSpec().refreshHeight / 2)
      .backgroundColor($r('sys.color.comp_background_secondary'))
      .border({ width: 1, color: $r('sys.color.comp_divider') })
    }
    .width(this.rightSpec().refreshWidth).height(this.rightSpec().refreshTouchHeight)
    .padding(0)
    .backgroundColor(Color.Transparent)
    .enabled(this.refreshDisabled !== '1')
    .opacity(this.refreshDisabled === '1' ? 0.55 : 1)
    .accessibilityText(this.refreshDisabled === '1' ? '刷新中' : '手动刷新任务进度')
    .onClick(() => this.tapRefresh())
  }

  @Builder
  refreshNoticeTextItem(compact: boolean) {
    Text(this.refreshNotice(compact))
      .fontSize(9).lineHeight(12)
      .fontColor(this.refreshState === 'failed' ? '#E5484D' : $r('sys.color.font_tertiary'))
      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .accessibilityText(this.refreshNoticeText)
  }

  @Builder
  refreshBar(compact: boolean) {
    Column() {
      if (compact) {
        Row() {
          this.refreshNoticeTextItem(true)
        }
        .width('100%').height(this.rightSpec().stackedNoticeHeight).justifyContent(FlexAlign.End)
      }
      Row({ space: 4 }) {
        if (!compact) {
          Row() {
            this.refreshNoticeTextItem(false)
          }
          .layoutWeight(1)
        }
        this.refreshButton(compact)
      }
      .width('100%').height(this.rightSpec().refreshTouchHeight)
      .justifyContent(FlexAlign.End).alignItems(VerticalAlign.Center)
    }
    .width('100%').height(this.rightSpec().stackedNoticeHeight + this.rightSpec().refreshTouchHeight)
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
    Row({ space: this.isCompact() ? 1 : 4 }) {
      Column() {
        Row({ space: 1 }) {
          SymbolGlyph($r('sys.symbol.circle_fill'))
            .fontSize(12).fontColor([this.rowColor(row.stateKey)])
          Text(row.name)
            .fontSize(this.isCompact() ? 10 : 11).lineHeight(12).fontColor($r('sys.color.font_primary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        }
        .width('100%').height(12)
        Text(this.rowStatus(row))
          .fontSize(this.isCompact() ? 8 : 9).lineHeight(10).fontColor(this.rowColor(row.stateKey))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }
      .layoutWeight(1).height('100%').justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Start)
      .onClick(() => this.tapRow(row))

      Button() {
        if (row.inProgress) {
          SymbolGlyph($r('sys.symbol.info_circle')).fontSize(12)
            .fontColor([$r('sys.color.font_on_primary')])
        } else {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(12)
            .fontColor([$r('sys.color.font_on_primary')])
        }
      }
      .width(this.rightSpec().taskButtonSize).height(this.rightSpec().taskButtonSize)
      .borderRadius(this.rightSpec().taskButtonSize / 2).padding(0)
      .backgroundColor($r('sys.color.brand'))
      .opacity(row.enabled || row.inProgress ? 1 : 0.35)
      .enabled(row.enabled || row.inProgress)
      .accessibilityText(row.inProgress ? `查看进度 ${row.name}，只读` : `运行 ${row.name}`)
      .onClick(() => this.tapRun(row))
    }
    .width('100%').height(this.rightSpec().taskRowHeight).alignItems(VerticalAlign.Center)
  }

  @Builder
  taskColumn(compact: boolean) {
    Column() {
      Row({ space: compact ? 2 : 4 }) {
        Text(`任务 ${this.taskCount}`)
          .fontSize(compact ? 8 : 10).fontColor($r('sys.color.font_tertiary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        Text(compact ? this.updatedText.replace(' 更新', '') : this.updatedText)
          .fontSize(compact ? 8 : 9).fontColor($r('sys.color.font_tertiary')).maxLines(1)
          .accessibilityText(this.updatedText)
      }
      .width('100%').height(this.rightSpec().titleHeight).alignItems(VerticalAlign.Center)

      List() {
        if (this.rows().length === 0) {
          ListItem() {
            Text('还没有同步任务').fontSize(compact ? 9 : 11).fontColor($r('sys.color.font_tertiary'))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
          }
          .height(this.rightSpec().taskRowHeight)
        } else {
          ForEach(this.rows(), (row: WidgetTaskRow) => {
            ListItem() {
              this.taskRowItem(row)
            }
            .height(this.rightSpec().taskRowHeight)
          }, (row: WidgetTaskRow) => `${row.taskId}:${row.name}:${row.stateKey}:${row.percentText}:${row.enabled}`)
        }
      }
      .width('100%').layoutWeight(1).listDirection(Axis.Vertical).clip(true)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })

      this.refreshBar(compact)
    }
    .layoutWeight(compact ? 1 : 2).height('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: compact ? 4 : 8 }).border({ width: { left: 1 }, color: $r('sys.color.comp_divider') })
  }

  @Builder
  cardLayout(compact: boolean) {
    Row({ space: compact ? 8 : 10 }) {
      Row() {
        this.leftBlock(compact)
      }
      .layoutWeight(compact ? 1 : 3).height('100%').alignItems(VerticalAlign.Top)
      .padding({ bottom: this.leftSpec().sectionGap + this.leftSpec().refreshBarHeight })
      this.taskColumn(compact)
    }
    .width('100%').height('100%').padding(this.leftSpec().outerPadding).alignItems(VerticalAlign.Top)
  }

  build() {
    Stack() {
      this.cardLayout(this.isCompact())
    }
    .width('100%').height('100%').clip(true)
    .backgroundColor($r('sys.color.background_primary'))
  }
}

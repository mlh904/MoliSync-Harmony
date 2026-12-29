// 桌面服务卡片配置页（第十二轮改版）。
// 入口：桌面长按卡片 → 编辑（formConfigAbility = EntryAbility），或点未绑定 / 异常的卡片。
// 第十二轮卡片是「左进度 + 右任务栏」总览：自动展示当前服务器的全部同步任务，无需再绑定单个任务。
import { runtime } from './Runtime';
import { FormStore } from '../data/FormStore';
import { FormBridge } from './FormBridge';

@Component
export struct FormConfigPage {
  @Prop formId: string = '';
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State dimension: string = '2*2';
  @State taskCount: number = 0;
  @State refreshing: boolean = false;
  @State swipeX: number = 0;
  onClose: () => void = () => {};
  private swipeArmed: boolean = false;

  aboutToAppear(): void {
    this.taskCount = runtime.store.tasks.length;
    const ctx = runtime.context;
    if (ctx !== undefined && this.formId.length > 0) {
      const binding = FormStore.findBinding(ctx, this.formId);
      if (binding !== undefined) this.dimension = binding.dimension;
    }
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch (_) {}
  }

  // 立即向 OpenList 只读查询进度 → 写入 FormStore → 重绘所有卡片。
  private refreshNow(): void {
    if (this.refreshing) return;
    this.refreshing = true;
    this.taskCount = runtime.store.tasks.length;
    runtime.refreshAllTaskProgress().then(() => {
      const ctx = runtime.context;
      if (ctx !== undefined) FormBridge.refreshAll(ctx).catch(() => {});
      this.refreshing = false;
      this.toast('已刷新卡片进度');
    }).catch(() => {
      this.refreshing = false;
      this.toast('刷新失败，请检查服务器连接');
    });
  }

  private onSwipeStart(event: GestureEvent): void {
    const fingers = event.fingerList;
    this.swipeArmed = fingers !== undefined && fingers.length > 0 && fingers[0].localX < 48;
  }
  private onSwipeUpdate(event: GestureEvent): void {
    if (this.swipeArmed) this.swipeX = event.offsetX > 0 ? event.offsetX : 0;
  }
  private onSwipeEnd(): void {
    const moved = this.swipeX;
    const armed = this.swipeArmed;
    this.swipeX = 0;
    this.swipeArmed = false;
    if (armed && moved > 72) this.onClose();
  }

  @Builder
  infoRow(icon: Resource, title: string, detail: string) {
    Row({ space: 10 }) {
      SymbolGlyph(icon).fontSize(20).fontColor([$r('sys.color.brand')])
      Column({ space: 2 }) {
        Text(title).fontSize(14).fontWeight(600).fontColor($r('sys.color.font_primary'))
        Text(detail).fontSize(12).fontColor($r('sys.color.font_tertiary'))
          .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }
    .width('100%').padding(12).borderRadius(14).backgroundColor($r('sys.color.background_secondary'))
  }

  build() {
    Column() {
      Row() {
        Button() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.icon_primary')]) }
          .width(44).height(44).backgroundColor(Color.Transparent).onClick(() => this.onClose())
        Text('卡片配置').fontSize(20).fontWeight(700).fontColor($r('sys.color.font_primary'))
        Blank()
      }
      .width('100%').height(52).padding({ left: 4, right: 4 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 6 }) {
            Text('桌面服务卡片').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary')).width('100%')
            Text(`卡片尺寸 ${this.dimension === '2*4' ? '2×4（宽版 · 完整）' : '2×2（精简）'} · 共 ${this.taskCount} 个同步任务`)
              .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
            Text('卡片不需要绑定单个任务：左侧显示当前进行中任务，右侧列出全部同步任务。')
              .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
          }.width('100%').padding(12).borderRadius(16).backgroundColor($r('sys.color.background_secondary'))

          this.infoRow($r('sys.symbol.arrow_2_circlepath'), '左侧 · 当前进行中任务',
            '任务名 / 百分比 / 已完成·总数 / 当前文件 / 本次预计完成。无进行中时显示空闲与上次结果。点左侧只读进 App 详情，不运行。')
          this.infoRow($r('sys.symbol.list_bullet'), '右侧 · 每个任务一栏',
            '状态点 + 任务名 + 运行按钮。点栏身只读进该任务详情；点运行按钮会打开 App，先查服务器防重复再确认，绝不从卡片直接下发。')
          this.infoRow($r('sys.symbol.arrow_clockwise'), '右下角 · 手动刷新',
            '点卡片右下角「刷新」立即查一次 OpenList 并更新卡片（不打开 App、不运行任务）；刷新中按钮禁用防连点。失败保留旧数据并标注「更新失败 HH:mm」。')
          this.infoRow($r('sys.symbol.clock'), '更新时间',
            '不做定时刷新 / 后台轮询：只显示最近一次查询时间；打开 App 或点右下角刷新才会向服务器查询。')

          Button() {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.arrow_2_circlepath')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
              Text(this.refreshing ? '正在刷新…' : '立即刷新卡片进度').fontSize(15).fontWeight(600)
                .fontColor($r('sys.color.font_on_primary'))
            }
          }.width('100%').height(48).borderRadius(24)
            .backgroundColor($r('sys.color.brand'))
            .enabled(!this.refreshing)
            .onClick(() => this.refreshNow())
            .margin({ top: 4, bottom: 16 })
        }.width('100%').padding({ left: 16, right: 16 })
      }.layoutWeight(1).scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    }
    .width('100%').height('100%')
    .padding({ top: this.statusInset + 6, bottom: this.navInset + 6 })
    .backgroundColor($r('sys.color.background_primary'))
    .translate({ x: this.swipeX })
    .priorityGesture(
      PanGesture({ direction: PanDirection.Right, distance: 16 })
        .onActionStart((event: GestureEvent) => { this.onSwipeStart(event); })
        .onActionUpdate((event: GestureEvent) => { this.onSwipeUpdate(event); })
        .onActionEnd(() => { this.onSwipeEnd(); })
        .onActionCancel(() => { this.swipeX = 0; this.swipeArmed = false; })
    )
  }
}

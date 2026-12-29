// OpenList 文件夹选择器：逐级点选、返回上级、显示当前路径。
// 右滑（从左侧边缘）：先回上级目录，根目录再右滑退出选择器。
import { runtime } from './Runtime';
import { OpenListClient } from '../api/OpenListClient';
import { OpenListFailure, FsEntry } from '../api/OpenListTypes';

@Component
export struct FolderPicker {
  @Prop initialPath: string = '/';
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State path: string = '/';
  @State entries: FsEntry[] = [];
  @State loading: boolean = false;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State swipeX: number = 0;
  onPick: (path: string) => void = () => {};
  onCancel: () => void = () => {};
  private client?: OpenListClient;
  private swipeArmed: boolean = false;

  aboutToAppear(): void {
    const start = this.initialPath.trim().length > 0 ? this.initialPath : '/';
    this.path = start;
    this.initClient().then(() => this.load(start)).catch((err: Object) => {
      this.error = (err as Error).message;
    });
  }

  private async initClient(): Promise<void> {
    const server = runtime.store.activeServer();
    if (server === undefined) throw new Error('还没有服务器，请先添加服务器');
    const token = await runtime.store.tokenFor(server);
    this.client = new OpenListClient(server.address, token);
  }

  private async load(target: string, force: boolean = false): Promise<void> {
    if (this.client === undefined) return;
    this.loading = true;
    this.error = '';
    try {
      const all: FsEntry[] = [];
      let page = 1;
      while (page <= 50) {
        const result = await this.client.listDir(target, page, 200, force);
        for (const entry of result.entries) all.push(entry);
        if (result.entries.length === 0) break;
        if (result.total > 0 && all.length >= result.total) break;
        if (result.total === 0 && result.entries.length < 200) break;
        page++;
      }
      const dirs: FsEntry[] = all.filter((e: FsEntry): boolean => e.isDir);
      dirs.sort((a: FsEntry, b: FsEntry): number => a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1);
      this.entries = dirs;
      this.path = target;
    } catch (err) {
      const failure = err as OpenListFailure;
      this.error = failure instanceof OpenListFailure ? failure.message : '读取目录失败';
      this.entries = [];
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  private forceRefresh(): void {
    this.refreshing = true;
    this.load(this.path, true);
  }

  private parent(): string {
    if (this.path === '/' || this.path.length === 0) return '/';
    const i = this.path.lastIndexOf('/');
    return i <= 0 ? '/' : this.path.slice(0, i);
  }

  private child(name: string): string {
    return this.path === '/' ? '/' + name : this.path + '/' + name;
  }

  // 右滑：有上级先回上级，根目录再右滑退出选择器。
  private goBackOneLevel(): void {
    if (this.path !== '/') {
      this.load(this.parent());
    } else {
      this.onCancel();
    }
  }

  private onSwipeStart(event: GestureEvent): void {
    const fingers = event.fingerList;
    this.swipeArmed = fingers !== undefined && fingers.length > 0 && fingers[0].localX < 48;
  }
  private onSwipeUpdate(event: GestureEvent): void {
    if (!this.swipeArmed) return;
    this.swipeX = event.offsetX > 0 ? event.offsetX : 0;
  }
  private onSwipeEnd(): void {
    const moved = this.swipeX;
    const armed = this.swipeArmed;
    this.swipeX = 0;
    this.swipeArmed = false;
    if (armed && moved > 72) this.goBackOneLevel();
  }

  build() {
    Column() {
      Row() {
        Button() { SymbolGlyph($r('sys.symbol.xmark')).fontSize(20).fontColor([$r('sys.color.icon_primary')]) }
          .width(44).height(44).backgroundColor(Color.Transparent).onClick(() => this.onCancel())
        Text('选择文件夹').fontSize(20).fontWeight(700).fontColor($r('sys.color.font_primary'))
        Blank()
        Button() { SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(20).fontColor([$r('sys.color.icon_primary')]) }
          .width(40).height(40).backgroundColor(Color.Transparent)
          .accessibilityText('强制刷新当前目录')
          .onClick(() => { this.forceRefresh(); })
        Button() {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(18).fontColor([$r('sys.color.font_primary')])
            Text('上级').fontSize(13).fontColor($r('sys.color.font_primary'))
          }
        }.height(40).borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .enabled(this.path !== '/')
          .onClick(() => { this.load(this.parent()); })
      }.width('100%').height(56)

      Column({ space: 4 }) {
        Text('当前路径').fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
        Text(this.path).fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary')).width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }.width('100%').padding(12).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary'))

      if (this.loading) {
        Row({ space: 8 }) { LoadingProgress().width(22).height(22); Text('正在读取目录…').fontSize(13).fontColor($r('sys.color.font_secondary')) }
          .width('100%').justifyContent(FlexAlign.Center).padding(12)
      }
      if (this.error.length > 0) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(18).fontColor(['#E5484D'])
          Text(this.error).fontSize(13).fontColor('#E5484D').layoutWeight(1)
        }.width('100%').padding(12)
      }

      Refresh({ refreshing: $$this.refreshing }) {
        List({ space: 6 }) {
          ForEach(this.entries, (entry: FsEntry) => {
            ListItem() {
              Row({ space: 10 }) {
                SymbolGlyph($r('sys.symbol.folder_fill')).fontSize(22).fontColor([$r('sys.color.icon_emphasize')])
                Text(entry.name).fontSize(15).fontColor($r('sys.color.font_primary')).layoutWeight(1)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
              }.width('100%').height(48).padding({ left: 12, right: 12 })
                .backgroundColor($r('sys.color.comp_background_secondary')).borderRadius(12)
                .onClick(() => { this.load(this.child(entry.name)); })
            }
          }, (entry: FsEntry) => this.path + '/' + entry.name)
        }.width('100%').height('100%').scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
      }
      .layoutWeight(1).width('100%').margin({ top: 8 })
      .onRefreshing(() => { this.forceRefresh(); })

      if (!this.loading && this.error.length === 0 && this.entries.length === 0) {
        Column({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.folder')).fontSize(40).fontColor([$r('sys.color.icon_tertiary')])
          Text('这个文件夹里没有子文件夹').fontSize(13).fontColor($r('sys.color.font_tertiary'))
        }.width('100%').padding(12)
      }

      Text('从左侧边缘右滑：返回上级目录（根目录再右滑退出）')
        .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%').textAlign(TextAlign.Center)

      Button() {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(20).fontColor([$r('sys.color.font_on_primary')])
          Text(`选择「${this.path}」`).fontSize(15).fontWeight(600).fontColor($r('sys.color.font_on_primary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        }.width('100%').justifyContent(FlexAlign.Center).padding({ left: 16, right: 16 })
      }.width('100%').height(48).borderRadius(24)
        .backgroundColor($r('sys.color.brand'))
        .onClick(() => this.onPick(this.path))
        .margin({ top: 8 })
    }
    .width('100%').height('100%')
    .padding({ top: this.statusInset + 6, bottom: this.navInset + 8, left: 16, right: 16 })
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

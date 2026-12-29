// 文件浏览页：浏览当前服务器目录，一键设为某任务的源 / 目标。
// 支持搜索、类型筛选、排序、路径复制。
import { pasteboard } from '@kit.BasicServicesKit';
import { uiMaterial } from '@kit.ArkUI';
import { runtime, bumpRevision } from './Runtime';
import { OpenListClient } from '../api/OpenListClient';
import { OpenListFailure, FsEntry } from '../api/OpenListTypes';
import { SyncTask, cloneTask } from '../model/Models';
import { formatSize } from '../model/Format';
import { validateTaskPaths } from '../sync/SyncPlanner';
import { shortTime } from './UiUtil';
import { fileKindOf, fileKindLabel, filterAndSortEntries, sortKeyLabel, FILE_KIND_FILTERS } from '../model/FileKinds';
import { buildSheetMaterial } from './Immersive';

function kindIcon(kind: string): Resource {
  if (kind === 'folder') return $r('sys.symbol.folder_fill');
  if (kind === 'video') return $r('sys.symbol.video_fill');
  if (kind === 'image') return $r('sys.symbol.picture_fill');
  if (kind === 'audio') return $r('sys.symbol.music_fill');
  if (kind === 'doc') return $r('sys.symbol.doc_text_fill');
  if (kind === 'archive') return $r('sys.symbol.archivebox_fill');
  return $r('sys.symbol.doc_plaintext');
}

function kindColor(kind: string): ResourceColor {
  if (kind === 'folder') return $r('sys.color.icon_emphasize');
  if (kind === 'video') return '#7A5AF8';
  if (kind === 'image') return '#2EA44F';
  if (kind === 'audio') return '#D98A2B';
  if (kind === 'doc') return '#3E7BFA';
  if (kind === 'archive') return '#8A5A2B';
  return $r('sys.color.icon_secondary');
}

function kindFilterLabel(filter: string): string {
  if (filter === 'all') return '全部';
  if (filter === 'folder') return '文件夹';
  return fileKindLabel(filter);
}

@Component
export struct BrowsePage {
  @StorageLink('msRev') @Watch('onRev') rev: number = 0;
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State path: string = '/';
  @State entries: FsEntry[] = [];
  @State loading: boolean = false;
  @State refreshing: boolean = false;
  @State error: string = '';
  @State hasServer: boolean = false;
  @State pickMode: string = '';
  @State taskChoices: SyncTask[] = [];
  @State serverId: string = '';
  @State query: string = '';
  @State sortKey: string = 'name';
  @State sortAsc: boolean = true;
  @State typeFilter: string = 'all';
  @State sheetShow: boolean = false;
  @State sheetMaterial: uiMaterial.ImmersiveMaterial = buildSheetMaterial(true);
  @StorageLink('msMotionEnabled') motionOn: boolean = true;
  private client?: OpenListClient;

  aboutToAppear(): void {
    this.reloadServer(true);
  }

  onRev(): void {
    if (runtime.store.activeServerId !== this.serverId) this.reloadServer(true);
  }

  private reloadServer(resetToRoot: boolean): void {
    const server = runtime.store.activeServer();
    this.serverId = runtime.store.activeServerId;
    this.hasServer = server !== undefined;
    if (server === undefined) { this.entries = []; this.client = undefined; return; }
    runtime.store.tokenFor(server).then((token: string) => {
      this.client = new OpenListClient(server.address, token);
      if (resetToRoot) this.path = '/';
      this.load(this.path);
    }).catch((err: Object) => {
      this.error = `无法读取 Token：${(err as Error).message}`;
    });
  }

  // force=true maps to OpenList's /api/fs/list refresh flag: bypass the directory cache
  // and re-read the whole listing from the storage before the UI updates.
  private async load(target: string, force: boolean = false): Promise<void> {
    if (this.client === undefined) return;
    this.loading = true;
    this.error = '';
    try {
      const all: FsEntry[] = [];
      let page = 1;
      while (page <= 100) {
        const result = await this.client.listDir(target, page, 200, force);
        for (const entry of result.entries) all.push(entry);
        if (result.entries.length === 0) break;
        if (result.total > 0 && all.length >= result.total) break;
        if (result.total === 0 && result.entries.length < 200) break;
        page++;
      }
      all.sort((a: FsEntry, b: FsEntry): number => {
        if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
        return a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1;
      });
      this.entries = all;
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

  private enter(name: string): void {
    this.load(this.path === '/' ? '/' + name : this.path + '/' + name);
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch (_) {}
  }

  private copyPath(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.path);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.toast(`已复制路径：${this.path}`);
    }).catch(() => { this.toast('复制失败'); });
  }

  private cycleSort(): void {
    if (this.sortKey === 'name') this.sortKey = 'size';
    else if (this.sortKey === 'size') this.sortKey = 'time';
    else this.sortKey = 'name';
  }

  private filtered(): FsEntry[] {
    return filterAndSortEntries(this.entries, this.query, this.typeFilter, this.sortKey, this.sortAsc);
  }

  private openPicker(mode: string): void {
    if (!this.hasServer) { this.toast('请先在设置里添加服务器'); return; }
    const list = runtime.store.tasks.filter((t: SyncTask): boolean => t.serverId === runtime.store.activeServerId);
    if (list.length === 0) { this.toast('还没有同步任务，请先到「同步任务」新建'); return; }
    this.taskChoices = list;
    this.pickMode = mode;
    this.sheetMaterial = buildSheetMaterial(this.motionOn);
    this.sheetShow = true;
  }

  private assign(task: SyncTask): void {
    const copy = cloneTask(task);
    if (this.pickMode === 'source') copy.sourcePath = this.path; else copy.targetPath = this.path;
    const check = validateTaskPaths(copy.sourcePath, copy.targetPath);
    if (check.length > 0) { this.toast(check); return; }
    runtime.store.saveTask(copy).then(() => {
      bumpRevision();
      this.toast(`已设为「${task.name}」的${this.pickMode === 'source' ? '源' : '目标'}路径：${this.path}`);
      this.pickMode = '';
      this.sheetShow = false;
    }).catch(() => this.toast('保存失败'));
  }

  @Builder
  taskChoiceRow(task: SyncTask) {
    Column({ space: 2 }) {
      Text(task.name).fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary')).width('100%')
      Text(`源 ${task.sourcePath}`).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(`目标 ${task.targetPath}`).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.width('100%').padding(12).borderRadius(14).backgroundColor($r('sys.color.background_secondary'))
      .onClick(() => this.assign(task))
  }

  build() {
    Stack() {
      Column() {
        Row() {
          Text('文件浏览').fontSize(26).fontWeight(700).fontColor($r('sys.color.font_primary'))
          Blank()
          Button() { SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(20).fontColor([$r('sys.color.icon_primary')]) }
            .width(40).height(40).backgroundColor(Color.Transparent)
            .accessibilityText('强制刷新当前目录')
            .onClick(() => { this.forceRefresh(); })
        }.width('100%').height(48)

        Row({ space: 4 }) {
          Button() { SymbolGlyph($r('sys.symbol.chevron_up')).fontSize(18).fontColor([$r('sys.color.font_primary')]) }
            .width(40).height(40).borderRadius(20)
            .backgroundColor($r('sys.color.background_secondary'))
            .enabled(this.path !== '/')
            .onClick(() => { this.load(this.parent()); })
          Text(this.path).fontSize(13).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
            .wordBreak(WordBreak.BREAK_ALL).padding({ left: 4, right: 4 })
          Button() { SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(18).fontColor([$r('sys.color.brand')]) }
            .width(40).height(40).borderRadius(20)
            .backgroundColor($r('sys.color.background_secondary'))
            .accessibilityText('复制当前路径')
            .onClick(() => this.copyPath())
        }.width('100%').padding(6).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary'))

        // 搜索 + 排序
        Row({ space: 8 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(18).fontColor([$r('sys.color.icon_secondary')])
            TextInput({ text: this.query, placeholder: '搜索当前目录' })
              .fontSize(14).height(40).layoutWeight(1).backgroundColor(Color.Transparent)
              .onChange((value: string) => { this.query = value; })
          }.layoutWeight(1).padding({ left: 10, right: 10 }).height(42).borderRadius(21)
            .backgroundColor($r('sys.color.comp_background_secondary'))
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.sort')).fontSize(18)
                .fontColor([$r('sys.color.brand')])
              Text(`${sortKeyLabel(this.sortKey)}${this.sortAsc ? '↑' : '↓'}`).fontSize(12)
                .fontColor($r('sys.color.brand'))
            }
          }.height(42).borderRadius(21).padding({ left: 12, right: 12 })
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .accessibilityText('切换排序方式')
            .onClick(() => this.cycleSort())
          Button() { SymbolGlyph(this.sortAsc ? $r('sys.symbol.arrow_up') : $r('sys.symbol.arrow_down')).fontSize(18).fontColor([$r('sys.color.font_primary')]) }
            .width(42).height(42).borderRadius(21).backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => { this.sortAsc = !this.sortAsc; })
        }.width('100%').margin({ top: 8 })

        // 类型筛选
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(FILE_KIND_FILTERS, (filter: string) => {
            Button(kindFilterLabel(filter)).height(40).fontSize(12).borderRadius(20)
              .backgroundColor(this.typeFilter === filter ? $r('sys.color.brand') : $r('sys.color.comp_background_secondary'))
              .fontColor(this.typeFilter === filter ? $r('sys.color.font_on_primary') : $r('sys.color.font_secondary'))
              .margin({ right: 6, bottom: 4 })
              .onClick(() => { this.typeFilter = filter; })
          }, (filter: string) => filter)
        }.width('100%').margin({ top: 8 })

        Refresh({ refreshing: $$this.refreshing }) {
          Column() {
            if (!this.hasServer) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.cloud')).fontSize(46).fontColor([$r('sys.color.icon_tertiary')])
            Text('请先在「设置 → 服务器管理」添加服务器').fontSize(14).fontColor($r('sys.color.font_secondary'))
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else if (this.loading) {
          Row({ space: 8 }) { LoadingProgress().width(22).height(22); Text('正在读取目录…').fontSize(13).fontColor($r('sys.color.font_secondary')) }
            .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else if (this.error.length > 0) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(36).fontColor(['#E5484D'])
            Text(this.error).fontSize(13).fontColor('#E5484D')
            Button('重试').height(40).fontSize(13).borderRadius(20).onClick(() => { this.load(this.path); })
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else if (this.filtered().length === 0) {
          Column({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.folder')).fontSize(44).fontColor([$r('sys.color.icon_tertiary')])
            Text(this.entries.length === 0 ? '这个文件夹是空的' : '没有符合条件的文件').fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
          }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.filtered(), (entry: FsEntry) => {
              ListItem() {
                Row({ space: 10 }) {
                  SymbolGlyph(kindIcon(fileKindOf(entry.name, entry.isDir)))
                    .fontSize(22).fontColor([kindColor(fileKindOf(entry.name, entry.isDir))])
                  Column({ space: 2 }) {
                    Text(entry.name).fontSize(15).fontColor($r('sys.color.font_primary')).width('100%')
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(entry.isDir ? '文件夹' : `${formatSize(entry.size)} · ${shortTime(entry.modified)}`)
                      .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  if (entry.isDir) {
                    SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
                  }
                }.width('100%').height(54).padding({ left: 8, right: 8 })
                  .onClick(() => {
                    if (entry.isDir) this.enter(entry.name);
                    else AlertDialog.show({
                      title: entry.name,
                      message: `类型：${fileKindLabel(fileKindOf(entry.name, false))}\n大小：${formatSize(entry.size)}\n修改时间：${shortTime(entry.modified)}`,
                      confirm: { value: '知道了', action: () => {} }
                    });
                  })
              }
            }, (entry: FsEntry) => this.path + '/' + entry.name + '/' + entry.size + '/' + this.typeFilter + this.sortKey + this.sortAsc + this.query)
          }.layoutWeight(1).width('100%').margin({ top: 8 }).scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
        }
          }.width('100%').height('100%')
        }
        .layoutWeight(1).width('100%')
        .onRefreshing(() => { this.forceRefresh(); })

        Row({ space: 8 }) {
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.folder')).fontSize(18).fontColor([$r('sys.color.font_primary')])
              Text('设为任务源').fontSize(14).fontColor($r('sys.color.font_primary'))
            }
          }.height(42).layoutWeight(1).fontSize(14).borderRadius(21)
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => this.openPicker('source'))
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
              Text('设为任务目标').fontSize(14).fontColor($r('sys.color.font_on_primary'))
            }
          }.height(42).layoutWeight(1).fontSize(14).borderRadius(21)
            .backgroundColor($r('sys.color.brand'))
            .onClick(() => this.openPicker('target'))
        }.width('100%').margin({ top: 8 })
      }
      .width('100%').height('100%')
      .padding({ top: this.statusInset + 8, bottom: this.navInset + 92, left: 14, right: 14 })

    }.width('100%').height('100%')
    // 底部面板改为官方 bindSheet + systemMaterial（沉浸光感 ULTRA_THICK 一层）+ 系统自带下滑关闭。
    .bindSheet($$this.sheetShow, this.pickSheet(), {
      height: '70%',
      dragBar: true,
      showClose: false,
      systemMaterial: this.sheetMaterial,
      onDisappear: () => { this.sheetShow = false; this.pickMode = ''; }
    })
  }

  @Builder
  pickSheet() {
    Column() {
      Row() {
        Text(`选择要设为${this.pickMode === 'source' ? '源' : '目标'}的任务`).fontSize(17).fontWeight(700)
          .fontColor($r('sys.color.font_primary')).layoutWeight(1)
        Button('取消').height(40).fontSize(13).backgroundColor(Color.Transparent).fontColor($r('sys.color.font_secondary'))
          .onClick(() => { this.sheetShow = false; })
      }.width('100%').padding({ bottom: 8 })
      Text(`当前文件夹：${this.path}`).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
        .wordBreak(WordBreak.BREAK_ALL).padding({ bottom: 8 })
      List({ space: 8 }) {
        ForEach(this.taskChoices, (task: SyncTask) => {
          ListItem() { this.taskChoiceRow(task) }
        }, (task: SyncTask) => task.id + ':' + task.sourcePath + ':' + task.targetPath)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    }
    .width('100%').height('100%').padding(16)
  }
}

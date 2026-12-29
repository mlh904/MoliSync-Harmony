// 新建 / 编辑同步任务。
import { util } from '@kit.ArkTS';
import { runtime, bumpRevision } from './Runtime';
import { FolderPicker } from './FolderPicker';
import { SyncTask, defaultWhitelist, defaultBlacklist } from '../model/Models';
import { validateTaskPaths, normalizeDirPath, splitExtText, normalizeExts } from '../sync/SyncPlanner';
import { applyPickedPath, swapDraftPaths, cancelPick } from '../model/TaskDraft';

@Component
export struct TaskEditor {
  @Prop taskId: string = '';
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @StorageLink('msPickerOpen') @Watch('onPickerOpenChanged') pickerOpen: boolean = false;
  @State name: string = '';
  @State taskEnabled: boolean = true;
  @State sourcePath: string = '';
  @State targetPath: string = '';
  @State deleteExtra: boolean = false;
  @State whitelistMode: boolean = false;
  @State whitelistText: string = defaultWhitelist().join(', ');
  @State blacklistText: string = defaultBlacklist().join(', ');
  @State sizeMismatch: string = 'overwrite';
  @State maxRetries: number = 0;
  @State errorText: string = '';
  @State pickerFor: string = '';
  @State swipeX: number = 0;
  onClose: () => void = () => {};
  private editing: boolean = false;
  private swipeArmed: boolean = false;

  aboutToAppear(): void {
    this.pickerOpen = false;
    if (this.taskId.length > 0) {
      const found = runtime.store.tasks.find((t: SyncTask): boolean => t.id === this.taskId);
      if (found !== undefined) {
        this.editing = true;
        this.name = found.name;
        this.taskEnabled = found.enabled;
        this.sourcePath = found.sourcePath;
        this.targetPath = found.targetPath;
        this.deleteExtra = found.deleteExtra;
        this.whitelistMode = found.whitelistMode;
        this.whitelistText = found.whitelistExts.join(', ');
        this.blacklistText = found.blacklistExts.join(', ');
        this.sizeMismatch = found.sizeMismatch;
        this.maxRetries = found.maxRetries;
      }
    } else {
      this.whitelistText = runtime.store.settings.whitelistExts.join(', ');
      this.blacklistText = runtime.store.settings.blacklistExts.join(', ');
    }
  }

  // 系统返回键（Index.onBackPress 把 msPickerOpen 置 false）→ 先关掉文件夹选择器。
  onPickerOpenChanged(): void {
    if (!this.pickerOpen && this.pickerFor.length > 0) this.pickerFor = '';
  }

  private openPicker(which: string): void {
    this.pickerFor = which;
    this.pickerOpen = true;
  }

  private closePicker(picked: string, isPick: boolean): void {
    const which = this.pickerFor;
    if (isPick) {
      const next = applyPickedPath(this.sourcePath, this.targetPath, which, picked);
      this.sourcePath = next.sourcePath;
      this.targetPath = next.targetPath;
    } else {
      const kept = cancelPick(this.sourcePath, this.targetPath);
      this.sourcePath = kept.sourcePath;
      this.targetPath = kept.targetPath;
    }
    this.pickerFor = '';
    this.pickerOpen = false;
  }

  private confirmDeleteExtra(): void {
    if (this.deleteExtra) { this.deleteExtra = false; return; }
    AlertDialog.show({
      title: '开启「删除多余文件」？',
      message: '开启后，每次运行会删除目标端「源端不存在、且不在黑名单保护内」的文件。\n这些文件会从目标端永久删除，请确认目标目录没有你要保留的其他文件。',
      autoCancel: true,
      primaryButton: { value: '取消', action: () => { this.deleteExtra = false; } },
      secondaryButton: { value: '我已了解，开启', fontColor: '#E5484D', action: () => { this.deleteExtra = true; } }
    });
  }

  private swapPaths(): void {
    const next = swapDraftPaths(this.sourcePath, this.targetPath);
    this.sourcePath = next.sourcePath;
    this.targetPath = next.targetPath;
  }

  private changeRetries(delta: number): void {
    const next = this.maxRetries + delta;
    if (next >= 0 && next <= 3) this.maxRetries = next;
  }

  private save(): void {
    const check = validateTaskPaths(this.sourcePath, this.targetPath);
    if (check.length > 0) { this.errorText = check; return; }
    this.errorText = '';
    const old = this.taskId.length > 0
      ? runtime.store.tasks.find((t: SyncTask): boolean => t.id === this.taskId) : undefined;
    const id = old !== undefined ? old.id : util.generateRandomUUID(true);
    const task: SyncTask = {
      id: id,
      serverId: old !== undefined ? old.serverId : runtime.store.activeServerId,
      name: this.name.trim().length > 0 ? this.name.trim() : '未命名任务',
      enabled: this.taskEnabled,
      sourcePath: normalizeDirPath(this.sourcePath),
      targetPath: normalizeDirPath(this.targetPath),
      deleteExtra: this.deleteExtra,
      whitelistMode: this.whitelistMode,
      whitelistExts: normalizeExts(splitExtText(this.whitelistText)),
      blacklistExts: normalizeExts(splitExtText(this.blacklistText)),
      // 第十轮：手机端不再控制提交并发（下发时不限制）；0 = 由 OpenList 服务器端并发设置决定。
      concurrency: 0,
      sizeMismatch: this.sizeMismatch === 'skip' ? 'skip' : 'overwrite',
      maxRetries: this.maxRetries,
      createdAt: old !== undefined ? old.createdAt : Date.now(),
      lastRunAt: old !== undefined ? old.lastRunAt : 0,
      lastRunResult: old !== undefined ? old.lastRunResult : ''
    };
    runtime.store.saveTask(task).then(() => { bumpRevision(); runtime.refreshTaskCard(task.id); this.onClose(); }).catch(() => {
      this.errorText = '保存任务失败，请重试';
    });
  }

  // 注意：@Builder 的按值参数不会随状态变量刷新（官方文档）。
  // 所以这里只传常量 title / which，源路径和目标路径在 builder 内部直接读 @State。
  @Builder
  pathBlock(title: string, which: string, placeholder: string) {
    Column({ space: 6 }) {
      Row() {
        Text(title).fontSize(13).fontColor($r('sys.color.font_secondary'))
        Blank()
        Button() {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.folder')).fontSize(18).fontColor([$r('sys.color.brand')])
            Text('浏览').fontSize(12).fontColor($r('sys.color.brand'))
          }
        }.height(40).borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .onClick(() => this.openPicker(which))
      }.width('100%')
      TextInput({ text: which === 'source' ? this.sourcePath : this.targetPath, placeholder: placeholder })
        .fontSize(15).height(46).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
        .onChange((value: string) => {
          if (which === 'source') this.sourcePath = value; else this.targetPath = value;
        })
    }.width('100%').padding(12).borderRadius(16).backgroundColor($r('sys.color.background_secondary'))
  }

  @Builder
  mismatchChip(value: string, label: string) {
    Button(label).height(40).fontSize(13).borderRadius(20)
      .backgroundColor(this.sizeMismatch === value ? $r('sys.color.brand') : $r('sys.color.comp_background_secondary'))
      .fontColor(this.sizeMismatch === value ? $r('sys.color.font_on_primary') : $r('sys.color.font_primary'))
      .onClick(() => { this.sizeMismatch = value; })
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
    if (armed && moved > 72) this.onClose();
  }

  build() {
    Stack() {
      Column() {
        Row() {
          Button() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.icon_primary')]) }
            .width(44).height(44).backgroundColor(Color.Transparent).onClick(() => this.onClose())
          Text(this.editing ? '编辑任务' : '新建任务').fontSize(20).fontWeight(700).fontColor($r('sys.color.font_primary'))
          Blank()
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
              Text('保存').fontSize(14).fontColor($r('sys.color.font_on_primary'))
            }
          }.height(40).borderRadius(20)
            .backgroundColor($r('sys.color.brand'))
            .onClick(() => this.save())
        }.width('100%').height(56)

        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.doc_text')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                Text('任务名称').fontSize(13).fontColor($r('sys.color.font_secondary'))
              }.width('100%')
              TextInput({ text: this.name, placeholder: '例如：电影 → NAS 备份' })
                .fontSize(16).height(46).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
                .onChange((value: string) => { this.name = value; })
            }.width('100%')

            Row() {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.power')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                Column({ space: 2 }) {
                  Text('启用').fontSize(15).fontColor($r('sys.color.font_primary'))
                  Text('停用后不会参与运行和排队').fontSize(12).fontColor($r('sys.color.font_tertiary'))
                }.alignItems(HorizontalAlign.Start)
              }.layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.taskEnabled })
                .onChange((isOn: boolean) => { this.taskEnabled = isOn; })
            }.width('100%').padding(12).borderRadius(16).backgroundColor($r('sys.color.background_secondary'))

            Column({ space: 8 }) {
              Text('同步方向').fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
              Row({ space: 10 }) {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.arrow_right')).fontSize(18).fontColor([$r('sys.color.brand')])
                  Text('单向（源 → 目标）').fontSize(14).fontColor($r('sys.color.font_primary'))
                }.padding(10).borderRadius(14).backgroundColor('#1F3E7BFA').layoutWeight(1)
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.arrow_left_arrow_right')).fontSize(18).fontColor([$r('sys.color.font_tertiary')])
                  Text('双向 · 后续支持').fontSize(13).fontColor($r('sys.color.font_tertiary'))
                }.padding(10).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary')).opacity(0.5)
              }.width('100%')
            }.width('100%').padding(12).borderRadius(16).backgroundColor($r('sys.color.background_secondary'))

            this.pathBlock('源配置', 'source', '例如：/夸克/日韩动漫')

            Row() {
              Button() {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.arrow_left_arrow_right')).fontSize(18).fontColor([$r('sys.color.brand')])
                  Text('切换方向').fontSize(13).fontColor($r('sys.color.brand'))
                }
              }.height(40).borderRadius(20).backgroundColor($r('sys.color.comp_background_secondary'))
                .onClick(() => this.swapPaths())
            }.width('100%').justifyContent(FlexAlign.Center)

            this.pathBlock('目标配置', 'target', '例如：/夸克/备份/日韩动漫')

            Column({ space: 10 }) {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.slider_horizontal_2')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                Text('高级配置').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary'))
              }.width('100%')

              Row() {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                  Column({ space: 2 }) {
                    Text('删除多余文件').fontSize(14).fontColor($r('sys.color.font_primary'))
                    Text('默认关闭；开启后会删除目标端多出的文件').fontSize(12).fontColor($r('sys.color.font_tertiary'))
                  }.alignItems(HorizontalAlign.Start)
                }.layoutWeight(1)
                Button(this.deleteExtra ? '已开启' : '关闭').height(40).fontSize(12).borderRadius(20)
                  .backgroundColor(this.deleteExtra ? '#33E5484D' : $r('sys.color.comp_background_secondary'))
                  .fontColor(this.deleteExtra ? '#E5484D' : $r('sys.color.font_primary'))
                  .onClick(() => this.confirmDeleteExtra())
              }.width('100%')

              Row() {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.list_checkmask')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                  Column({ space: 2 }) {
                    Text('白名单模式').fontSize(14).fontColor($r('sys.color.font_primary'))
                    Text('只同步列表内的后缀，其余计入跳过').fontSize(12).fontColor($r('sys.color.font_tertiary'))
                  }.alignItems(HorizontalAlign.Start)
                }.layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.whitelistMode })
                  .onChange((isOn: boolean) => { this.whitelistMode = isOn; })
              }.width('100%')

              Text('白名单后缀').fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
              TextInput({ text: this.whitelistText, placeholder: '用逗号分隔，例如 mp4, mkv' })
                .fontSize(14).height(42).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
                .onChange((value: string) => { this.whitelistText = value; })

              Text('黑名单后缀（优先级高于白名单）').fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
              TextInput({ text: this.blacklistText, placeholder: '例如 tmp, part' })
                .fontSize(14).height(42).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
                .onChange((value: string) => { this.blacklistText = value; })

              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.slider_horizontal_2')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                Column({ space: 2 }) {
                  Text('并发由 OpenList 服务器决定').fontSize(14).fontColor($r('sys.color.font_primary'))
                  Text('本软件不再逐个限制提交节奏：待复制文件会一次性（names[] 批量）下发给 OpenList，由服务器按自己的并发设置排队执行。')
                    .fontSize(12).fontColor($r('sys.color.font_tertiary'))
                }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              }.width('100%')

              Row() {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.arrow_left_arrow_right')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                  Text('大小不一致时').fontSize(14).fontColor($r('sys.color.font_primary'))
                }.layoutWeight(1)
                Row({ space: 8 }) {
                  this.mismatchChip('overwrite', '覆盖')
                  this.mismatchChip('skip', '跳过')
                }
              }.width('100%')

              Row() {
                Row({ space: 6 }) {
                  SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize(18).fontColor([$r('sys.color.font_secondary')])
                  Text('失败自动重试次数').fontSize(14).fontColor($r('sys.color.font_primary'))
                }.layoutWeight(1)
                Row({ space: 8 }) {
                  Button() { SymbolGlyph($r('sys.symbol.minus')).fontSize(18).fontColor([$r('sys.color.font_primary')]) }
                    .width(40).height(40).borderRadius(20)
                    .backgroundColor($r('sys.color.comp_background_secondary'))
                    .onClick(() => this.changeRetries(-1))
                  Text(`${this.maxRetries}`).fontSize(15).fontColor($r('sys.color.font_primary')).width(20).textAlign(TextAlign.Center)
                  Button() { SymbolGlyph($r('sys.symbol.plus')).fontSize(18).fontColor([$r('sys.color.font_primary')]) }
                    .width(40).height(40).borderRadius(20)
                    .backgroundColor($r('sys.color.comp_background_secondary'))
                    .onClick(() => this.changeRetries(1))
                }
              }.width('100%')
            }.width('100%').padding(12).borderRadius(16).backgroundColor($r('sys.color.background_secondary'))

            if (this.errorText.length > 0) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(18).fontColor(['#E5484D'])
                Text(this.errorText).fontSize(13).fontColor('#E5484D').layoutWeight(1)
              }.width('100%').padding(12).borderRadius(12).backgroundColor('#1FE5484D')
            }

            Button() {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(20).fontColor([$r('sys.color.font_on_primary')])
                Text('保存任务').fontSize(16).fontWeight(600).fontColor($r('sys.color.font_on_primary'))
              }
            }.width('100%').height(48).borderRadius(24)
              .backgroundColor($r('sys.color.brand'))
              .onClick(() => this.save())
              .margin({ bottom: 16 })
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

      if (this.pickerFor.length > 0) {
        FolderPicker({
          initialPath: this.pickerFor === 'source' ? this.sourcePath : this.targetPath,
          onPick: (p: string) => { this.closePicker(p, true); },
          onCancel: () => { this.closePicker('', false); }
        })
      }
    }.width('100%').height('100%')
  }
}

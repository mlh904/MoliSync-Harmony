// Moli List · 根页面：官方 HDS 底部页签 HdsTabs（沉浸光感材质 systemMaterialEffect）。
// 选中态只靠「填充图标 + 主题色 + 加粗文字」；不画胶囊/药丸底色或滑动形变块。
// 手指滑动高光 / 松手平滑消退 = 官方沉浸光感材质内置（lightColor 用明亮通透浅色），绝不自绘暗色团。
// + 按压缩放 / 切页弹跳 / 轻触觉 + 全屏子页（overlay）。
import { common } from '@kit.AbilityKit';
import { curves } from '@kit.ArkUI';
import { HdsTabs, HdsTabsController, hdsMaterial } from '@kit.UIDesignKit';
import { runtime, bumpRevision } from '../ui/Runtime';
import { TasksPage } from '../ui/TasksPage';
import { BrowsePage } from '../ui/BrowsePage';
import { RecordsPage } from '../ui/RecordsPage';
import { SettingsPage } from '../ui/SettingsPage';
import { TaskEditor } from '../ui/TaskEditor';
import { ProgressPage } from '../ui/ProgressPage';
import { ServerManage } from '../ui/ServerManage';
import { ServerEditor } from '../ui/ServerEditor';
import { FormConfigPage } from '../ui/FormConfigPage';
import { pressScaleFor } from '../model/ImmersiveModel';
import { tapHaptic } from '../ui/Immersive';
import { SyncTask } from '../model/Models';
import { PRIVACY_POLICY_VERSION, PRIVACY_CONSENT_SUMMARY, PRIVACY_CONTACT_EMAIL, needsPrivacyConsent } from '../model/PrivacyModel';
import { ServerInProgressProbe } from '../sync/ServerProgress';
import { confirmServerInProgress } from '../ui/RunGuard';
import { NOTIFY_ACTION_PAUSE, NOTIFY_ACTION_STOP, PAUSE_CONFIRM_TITLE, PAUSE_CONFIRM_MESSAGE,
  PAUSE_CONFIRM_NEGATIVE, PAUSE_CONFIRM_POSITIVE, STOP_CONFIRM_TITLE, STOP_CONFIRM_MESSAGE,
  STOP_CONFIRM_NEGATIVE, STOP_CONFIRM_POSITIVE } from '../model/NotificationModel';

@Entry
@Component
struct Index {
  @StorageLink('msRev') rev: number = 0;
  @StorageLink('msOpenRecordId') @Watch('onOpenRecordId') openRecordId: string = '';
  @StorageLink('msCardAction') @Watch('onCardRequest') cardAction: string = '';
  @StorageLink('msFormConfigId') @Watch('onFormConfigRequest') formConfigId: string = '';
  @StorageLink('msOpenTaskId') @Watch('onOpenTaskId') openTaskId: string = '';
  @StorageLink('msNotifyAction') @Watch('onNotifyAction') notifyAction: string = '';
  @StorageLink('msMotionEnabled') @Watch('onMotionSetting') motionOn: boolean = true;
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State pageIndex: number = 0;
  @State overlayName: string = '';
  @State overlayArg: string = '';
  @State backOverlay: string = '';
  @State ready: boolean = false;
  // 第二十轮：首次启动隐私说明弹窗（同意前不联网不收集）。
  @State showPrivacy: boolean = false;
  // Dock 互动状态（只影响 Dock 自己，不碰页面列表）
  @State dockPressed: number = -1;
  @State bounceTick: number = 0;
  private tabsController: HdsTabsController = new HdsTabsController();

  aboutToAppear(): void {
    AppStorage.setOrCreate<number>('msRev', 0);
    const ctx = getContext(this) as common.UIAbilityContext;
    runtime.context = ctx;
    runtime.store.init(ctx).then(() => {
      runtime.storeReady = true;
      // 把设置同步到 AppStorage（设置页保存时也会写这两项）
      AppStorage.setOrCreate<boolean>('msMotionEnabled', runtime.store.settings.motionEnabled);
      AppStorage.setOrCreate<boolean>('msHapticEnabled', runtime.store.settings.hapticEnabled);
      // 第二十轮：首次启动隐私说明 —— 未同意前：不调用 onAppLaunch（不弹系统授权）、不联网
      // （refreshAllTaskProgress / 卡片/通知的自动联网入口），只显示隐私弹窗。
      if (needsPrivacyConsent(runtime.store.privacyConsentVersion)) {
        this.showPrivacy = true;
        this.ready = true;
        bumpRevision();
        return;
      }
      runtime.markPrivacyConsented(runtime.store.privacyConsentVersion);
      this.startAfterPrivacyConsent();
    }).catch(() => { this.ready = true; bumpRevision(); });
  }

  // 同意（或已同意）之后才开始的启动流程：恢复打开记录 / 卡片请求 / 通知授权 / 服务器对账。
  private startAfterPrivacyConsent(): void {
      this.ready = true;
      bumpRevision();
      const openId = AppStorage.get<string>('msOpenRecordId');
      if (openId !== undefined && openId.length > 0) {
        AppStorage.setOrCreate<string>('msOpenRecordId', '');
        this.overlayName = 'progress';
        this.overlayArg = 'record:' + openId;
      }
      // Cold start from a desktop card tap: @Watch does not fire for the initial value.
      this.consumeCardRequest();
      this.consumeFormConfigRequest();
      this.consumeOpenTask();
      this.consumeNotifyAction();
      // 第十八轮：恢复落盘通知发布记录 + 同步权限三态 + 首次打开（及升级后首次）主动请求通知授权。
      // 先 onAppLaunch（同步占「等待授权」→ 再弹系统授权框）→ 再向服务器对账，避免并发 publish 抢跑。
      runtime.onAppLaunch().catch(() => {});
      // 第七轮：打开 App 就主动向 OpenList 查询复制任务进度（重开重建/按路径找回）。
      runtime.refreshAllTaskProgress().catch(() => {});
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch (_) {}
  }

  // 第二十轮：同意隐私说明 → 落盘同意版本 → 放开联网闸门 → 继续启动流程。
  private agreePrivacy(): void {
    runtime.store.savePrivacyConsent(PRIVACY_POLICY_VERSION).then(() => {
      runtime.markPrivacyConsented(PRIVACY_POLICY_VERSION);
      this.showPrivacy = false;
      this.startAfterPrivacyConsent();
    }).catch(() => { this.toast('保存失败，请重试'); });
  }

  // 不同意 → 不联网、不收集，直接退出应用（下次打开仍会弹出说明）。
  private declinePrivacy(): void {
    const ctx = runtime.context;
    try { if (ctx !== undefined) ctx.terminateSelf().catch(() => {}); } catch (_) {}
  }

  onMotionSetting(): void {}

  // 官方 HDS 沉浸光感材质等级：设备支持 IMMERSIVE → 自适应（ADAPTIVE）；否则按官方建议降级 SMOOTH。
  private dockMaterialLevel(): hdsMaterial.MaterialLevel {
    try {
      const types: hdsMaterial.MaterialType[] = hdsMaterial.getSystemMaterialTypes();
      if (types.indexOf(hdsMaterial.MaterialType.IMMERSIVE) >= 0) {
        return hdsMaterial.MaterialLevel.ADAPTIVE;
      }
    } catch (_) {}
    return hdsMaterial.MaterialLevel.SMOOTH;
  }

  private hapticAllowed(): boolean {
    return AppStorage.get<boolean>('msHapticEnabled') === true;
  }

  private onTabChange(index: number): void {
    if (index === this.pageIndex) return;
    this.pageIndex = index;
    this.bounceTick = this.bounceTick + 1;
    this.dockPressed = -1;
    if (this.hapticAllowed()) tapHaptic();
  }

  // 按压缩放（只动 scale，不动布局）；指尖高光跟随 + 松手消退由官方 HDS 沉浸光感材质负责。
  private onDockTouch(index: number, event: TouchEvent): void {
    if (!this.motionOn) return;
    if (event.type === TouchType.Down) {
      this.dockPressed = index;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.dockPressed = -1;
    }
  }

  private consumeFormConfigRequest(): void {
    const id = AppStorage.get<string>('msFormConfigId');
    if (id !== undefined && id.length > 0) {
      AppStorage.setOrCreate<string>('msFormConfigId', '');
      this.overlayName = 'formConfig';
      this.overlayArg = id;
    }
  }

  onFormConfigRequest(): void {
    if (!this.ready) return;
    if (this.formConfigId.length > 0) this.consumeFormConfigRequest();
  }

  // 桌面卡片点击（第十二轮）：
  //   progress / open → 只读：打开该任务进度详情（taskId 为空回到任务列表）；绝不运行。
  //   run → 打开 App 并走「服务器预检 → 防重复确认 → 才入队」（绝不从卡片直接下发）。
  //   config → 卡片配置页。
  private consumeCardRequest(): void {
    const action = AppStorage.get<string>('msCardAction');
    if (action === undefined || action.length === 0) return;
    const taskIdRaw = AppStorage.get<string>('msCardTaskId');
    const formIdRaw = AppStorage.get<string>('msCardFormId');
    const taskId = taskIdRaw === undefined ? '' : taskIdRaw;
    const formId = formIdRaw === undefined ? '' : formIdRaw;
    AppStorage.setOrCreate<string>('msCardAction', '');
    AppStorage.setOrCreate<string>('msCardTaskId', '');
    AppStorage.setOrCreate<string>('msCardFormId', '');
    if (action === 'config') {
      if (formId.length > 0) { this.overlayName = 'formConfig'; this.overlayArg = formId; }
      return;
    }
    if (action === 'progress' || action === 'open' || action === 'detail') {
      // 点卡片左侧进度区 / 任务栏身 = 只读查看，不运行。
      if (taskId.length > 0) { this.overlayName = 'progress'; this.overlayArg = taskId; }
      else { this.pageIndex = 0; }
      return;
    }
    if (taskId.length === 0) return;
    const task = runtime.store.tasks.find((t: SyncTask): boolean => t.id === taskId);
    if (task === undefined) return;
    if (action === 'run' || action === 'autorun') {
      this.overlayName = 'progress';
      this.overlayArg = taskId;
      if (!task.enabled) return; // disabled task: card button is disabled; never auto-start
      this.requestCardRun(task);
    }
  }

  // 卡片运行按钮 → 先向 OpenList 只读预检；服务器还有进行中任务就弹防重复确认（默认只看进度），
  // 只有用户明确点「仍要续跑补提交」才 enqueue → 强制刷新目录 / 比对 / 一次性下发。
  private requestCardRun(task: SyncTask): void {
    runtime.probeServerInProgress(task.id).then((probe: ServerInProgressProbe): void => {
      if (probe.inProgress) {
        confirmServerInProgress(task.name, probe,
          () => { /* 已经在进度详情页，只读查看 */ },
          () => { runtime.enqueue(task.id); });
        return;
      }
      runtime.enqueue(task.id);
    }).catch((): void => { runtime.enqueue(task.id); });
  }

  onCardRequest(): void {
    if (!this.ready) return;
    if (this.cardAction.length > 0) this.consumeCardRequest();
  }

  onOpenRecordId(): void {
    if (this.openRecordId.length > 0) {
      this.overlayName = 'progress';
      this.overlayArg = 'record:' + this.openRecordId;
      AppStorage.setOrCreate<string>('msOpenRecordId', '');
    }
  }

  // 第十六轮：点进度通知 → 进该任务详情页。
  private consumeOpenTask(): void {
    const id = AppStorage.get<string>('msOpenTaskId');
    if (id === undefined || id.length === 0) return;
    AppStorage.setOrCreate<string>('msOpenTaskId', '');
    this.overlayName = 'progress';
    this.overlayArg = id;
  }

  onOpenTaskId(): void { if (this.ready) this.consumeOpenTask(); }

  // 第十六轮：通知里的「暂停 / 停止」按钮 → 打开同样的二次确认（文案与 App 内完全一致），确认后才执行。
  private consumeNotifyAction(): void {
    const action = AppStorage.get<string>('msNotifyAction');
    if (action === undefined || action.length === 0) return;
    const taskIdRaw = AppStorage.get<string>('msNotifyTaskId');
    const taskId = taskIdRaw === undefined ? '' : taskIdRaw;
    AppStorage.setOrCreate<string>('msNotifyAction', '');
    AppStorage.setOrCreate<string>('msNotifyTaskId', '');
    const activeId = runtime.activeTaskId;
    if (activeId.length === 0 || (taskId.length > 0 && taskId !== activeId)) {
      try { this.getUIContext().getPromptAction().showToast({ message: '没有正在运行的任务' }); } catch (_) {}
      return;
    }
    this.overlayName = 'progress';
    this.overlayArg = activeId;
    if (action === NOTIFY_ACTION_PAUSE) {
      AlertDialog.show({
        title: PAUSE_CONFIRM_TITLE, message: PAUSE_CONFIRM_MESSAGE, autoCancel: true,
        primaryButton: { value: PAUSE_CONFIRM_NEGATIVE, action: () => {} },
        secondaryButton: { value: PAUSE_CONFIRM_POSITIVE, fontColor: '#E5484D', action: () => { runtime.pauseActive(); } }
      });
    } else if (action === NOTIFY_ACTION_STOP) {
      AlertDialog.show({
        title: STOP_CONFIRM_TITLE, message: STOP_CONFIRM_MESSAGE, autoCancel: true,
        primaryButton: { value: STOP_CONFIRM_NEGATIVE, action: () => {} },
        secondaryButton: { value: STOP_CONFIRM_POSITIVE, fontColor: '#E5484D', action: () => { runtime.stopActive(); } }
      });
    }
  }

  onNotifyAction(): void { if (this.ready) this.consumeNotifyAction(); }

  private openServerManage(): void {
    this.backOverlay = '';
    this.overlayName = 'serverManage';
    this.overlayArg = '';
  }

  private openServerEdit(serverId: string): void {
    this.backOverlay = this.overlayName;
    this.overlayName = 'serverEdit';
    this.overlayArg = serverId;
  }

  private closeServerEdit(): void {
    this.overlayName = this.backOverlay.length > 0 ? this.backOverlay : 'serverManage';
    this.overlayArg = '';
    this.backOverlay = '';
  }

  // 系统返回键 / 系统返回手势：优先关闭选择文件夹，再逐级关闭 overlay 页面。
  // 返回 true 表示已消费；false 交给系统（退出应用）。
  onBackPress(): boolean {
    return this.handleBack();
  }

  private handleBack(): boolean {
    if (this.overlayName === 'taskEdit' && AppStorage.get<boolean>('msPickerOpen') === true) {
      AppStorage.setOrCreate<boolean>('msPickerOpen', false);
      return true;
    }
    if (this.overlayName.length === 0) return false;
    if (this.overlayName === 'serverEdit' && this.backOverlay.length > 0) {
      this.closeServerEdit();
      return true;
    }
    this.overlayName = '';
    this.overlayArg = '';
    this.backOverlay = '';
    return true;
  }

  @Builder
  loadingSplash() {
    Column({ space: 12 }) {
      Image($r('app.media.app_icon')).width(72).height(72).borderRadius(18)
      Text('Moli List').fontSize(20).fontWeight(700).fontColor($r('sys.color.font_primary'))
      LoadingProgress().width(28).height(28).color($r('sys.color.brand'))
    }
    .width('100%').height('100%')
    .justifyContent(FlexAlign.Center)
  }

  // 第二十轮：首次启动隐私说明弹窗。点「同意并继续」前不联网、不收集任何信息。
  @Builder
  privacyConsentDialog() {
    Column() {
      Column({ space: 10 }) {
        Row({ space: 10 }) {
          Image($r('app.media.app_icon')).width(44).height(44).borderRadius(12)
          Column({ space: 2 }) {
            Text('Moli List 隐私说明').fontSize(18).fontWeight(700).fontColor($r('sys.color.font_primary'))
            Text(`隐私政策版本 ${PRIVACY_POLICY_VERSION}`).fontSize(11).fontColor($r('sys.color.font_tertiary'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        }.width('100%')
        Scroll() {
          Column({ space: 8 }) {
            Text('欢迎使用 Moli List。首次使用前，请阅读并同意下面的隐私说明：')
              .fontSize(13).fontColor($r('sys.color.font_primary')).width('100%')
            ForEach(PRIVACY_CONSENT_SUMMARY, (line: string) => {
              Text('· ' + line).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
            })
            Text('完整《隐私政策》可稍后在「设置 → 关于 → 隐私政策」查看；联系邮箱：' + PRIVACY_CONTACT_EMAIL)
              .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          }.width('100%')
        }.width('100%').height(280).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
        Button() {
          Text('同意并继续').fontSize(15).fontColor($r('sys.color.font_on_primary'))
        }.width('100%').height(44).borderRadius(22).backgroundColor($r('sys.color.brand'))
          .onClick(() => { this.agreePrivacy(); })
        Button() {
          Text('不同意并退出').fontSize(14).fontColor($r('sys.color.font_secondary'))
        }.width('100%').height(40).borderRadius(18).backgroundColor($r('sys.color.comp_background_secondary'))
          .onClick(() => { this.declinePrivacy(); })
        Text('点击「同意并继续」前，本应用不会联网，也不会收集或上传任何信息。')
          .fontSize(11).fontColor($r('sys.color.font_tertiary')).width('100%')
      }
      .width('88%')
      .padding(16)
      .borderRadius(22)
      .backgroundColor($r('sys.color.background_primary'))
    }
    .width('100%').height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#80000000')
  }

  // Dock 单项：选中换填充符号 + 品牌色 + 加粗（不只靠颜色）；按压缩放；切页弹跳；无障碍语义。
  // @Builder 只收常量参数（index/文案/资源），动态值都从 this.* 读（按值传状态变量不会刷新）。
  @Builder
  dockItem(index: number, label: string, icon: Resource, iconActive: Resource) {
    Column({ space: 2 }) {
      if (this.motionOn && this.pageIndex === index) {
        SymbolGlyph(iconActive).fontSize(24).fontColor([$r('sys.color.brand')])
          .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.bounceTick)
      } else {
        SymbolGlyph(this.pageIndex === index ? iconActive : icon)
          .fontSize(24)
          .fontColor([this.pageIndex === index ? $r('sys.color.brand') : $r('sys.color.icon_secondary')])
      }
      Text(label).fontSize(11).maxLines(1).textAlign(TextAlign.Center).width('100%')
        .fontWeight(this.pageIndex === index ? 600 : 400)
        .fontColor(this.pageIndex === index ? $r('sys.color.brand') : $r('sys.color.font_secondary'))
    }
    .width('100%').height(52).justifyContent(FlexAlign.Center)
    .scale({ x: pressScaleFor(this.dockPressed === index, this.motionOn), y: pressScaleFor(this.dockPressed === index, this.motionOn) })
    .animation({ curve: curves.springMotion(0.32, 0.72) })
    .accessibilityGroup(true)
    .accessibilityText(this.pageIndex === index ? `${label}，已选中` : label)
    .accessibilitySelected(this.pageIndex === index)
    .onTouch((event: TouchEvent) => { this.onDockTouch(index, event); })
  }

  build() {
    Stack() {
      if (!this.ready) {
        this.loadingSplash()
      }
      if (this.ready) {
        HdsTabs({ index: this.pageIndex, controller: this.tabsController }) {
          TabContent() {
            TasksPage({
              onNewTask: () => { this.overlayName = 'taskEdit'; this.overlayArg = ''; },
              onEditTask: (id: string) => { this.overlayName = 'taskEdit'; this.overlayArg = id; },
              onOpenProgress: (taskId: string) => { this.overlayName = 'progress'; this.overlayArg = taskId; },
              onOpenServers: () => this.openServerManage()
            })
          }.tabBar(this.dockItem(0, '同步任务', $r('sys.symbol.arrow_2_circlepath'), $r('sys.symbol.arrow_clockwise_circle_fill')))

          TabContent() {
            BrowsePage()
          }.tabBar(this.dockItem(1, '文件浏览', $r('sys.symbol.folder'), $r('sys.symbol.folder_fill')))

          TabContent() {
            RecordsPage({
              onOpenRecord: (recordId: string) => { this.overlayName = 'progress'; this.overlayArg = 'record:' + recordId; },
              onOpenTask: (taskId: string) => { this.overlayName = 'progress'; this.overlayArg = taskId; },
              onOpenServerTask: (tid: string) => { this.overlayName = 'progress'; this.overlayArg = 'srv:' + tid; }
            })
          }.tabBar(this.dockItem(2, '执行记录', $r('sys.symbol.clock'), $r('sys.symbol.clock_fill')))

          TabContent() {
            SettingsPage({ onOpenServers: () => this.openServerManage() })
          }.tabBar(this.dockItem(3, '设置', $r('sys.symbol.gearshape'), $r('sys.symbol.gearshape_fill')))
        }
        .width('100%').height('100%')
        .barPosition(BarPosition.End)
        .vertical(false)
        .barMode(BarMode.Fixed)
        .barOverlap(true)
        .scrollable(false)
        .animationDuration(0)
        // 官方 HDS 底部页签沉浸光感（HdsTabsFloatingStyle.systemMaterialEffect）：
        // 手指触摸的流光跟随 / 边缘高光 / 松手平滑消退 都由官方材质内置；
        // lightColor 用「低透明度、高亮度」的浅色（深浅两套都亮，绝无黑灰团）。
        // 官方约束：不要再设 barBackgroundColor / barBackgroundBlurStyle / backgroundBlurStyle。
        .barFloatingStyle({
          barSideMargin: 12,
          barBottomMargin: this.navInset + 8,
          systemMaterialEffect: {
            materialType: hdsMaterial.MaterialType.ADAPTIVE,
            materialLevel: this.dockMaterialLevel()
          },
          lightColor: $r('app.color.app_dock_glow')
        })
        .onChange((index: number) => { this.onTabChange(index); })
      }

      if (this.overlayName === 'serverManage') {
        ServerManage({
          onClose: () => { this.overlayName = ''; this.overlayArg = ''; },
          onEdit: (id: string) => this.openServerEdit(id),
          onAdd: () => this.openServerEdit('')
        })
      } else if (this.overlayName === 'serverEdit') {
        ServerEditor({
          serverId: this.overlayArg,
          onClose: () => this.closeServerEdit(),
          onSaved: () => this.closeServerEdit()
        })
      } else if (this.overlayName === 'taskEdit') {
        TaskEditor({
          taskId: this.overlayArg,
          onClose: () => { this.overlayName = ''; this.overlayArg = ''; }
        })
      } else if (this.overlayName === 'formConfig') {
        FormConfigPage({
          formId: this.overlayArg,
          onClose: () => { this.overlayName = ''; this.overlayArg = ''; }
        })
      } else if (this.overlayName === 'progress') {
        if (this.overlayArg.startsWith('record:')) {
          ProgressPage({
            taskId: '', recordId: this.overlayArg.slice(7),
            onClose: () => { this.overlayName = ''; this.overlayArg = ''; }
          })
        } else if (this.overlayArg.startsWith('srv:')) {
          ProgressPage({
            taskId: '', recordId: '', serverTid: this.overlayArg.slice(4),
            onClose: () => { this.overlayName = ''; this.overlayArg = ''; }
          })
        } else {
          ProgressPage({
            taskId: this.overlayArg, recordId: '',
            onClose: () => { this.overlayName = ''; this.overlayArg = ''; }
          })
        }
      }

      if (this.showPrivacy) {
        this.privacyConsentDialog()
      }
    }
    .width('100%').height('100%')
    .backgroundColor($r('sys.color.background_primary'))
  }
}

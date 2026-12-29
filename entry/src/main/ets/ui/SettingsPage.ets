// 设置页：服务器管理入口、全局白名单/黑名单、通知开关、操作日志导出、关于。
import { pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { runtime, bumpRevision } from './Runtime';
import { GlobalSettings, CardRefreshDiag } from '../model/Models';
import { splitExtText, normalizeExts } from '../sync/SyncPlanner';
import { buildOperationLog, cardRefreshDiagLine } from '../model/LogExport';
import { FormStore } from '../data/FormStore';
import { permissionStateLabel, notifyResultText, shouldShowNotificationGrantButton,
  isNotificationPermanentlyDenied } from '../model/NotificationModel';
import { PRIVACY_POLICY_VERSION, PRIVACY_POLICY_TITLE, PRIVACY_CONTACT_EMAIL, PRIVACY_SECTIONS, PrivacySection } from '../model/PrivacyModel';
import { APP_VERSION_NAME } from '../model/AppVersion';

@Component
export struct SettingsPage {
  @StorageLink('msRev') @Watch('onRev') rev: number = 0;
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State whitelistText: string = '';
  @State blacklistText: string = '';
  @State notifyComplete: boolean = true;
  @State notifyFail: boolean = true;
  @State notifyProgress: boolean = true;
  @State notifySound: boolean = false;
  @State notifyPermissionAsked: boolean = false;
  @State notifyPermState: string = 'unasked';
  @State notifyPermLabel: string = '未授权';
  @State notifyResultLine: string = '最近一次通知发布：暂无记录';
  @State motionEnabled: boolean = true;
  @State hapticEnabled: boolean = true;
  @State serverCount: number = 0;
  @State activeName: string = '';
  @State cardRefreshText: string = '最近一次桌面卡片手动刷新：暂无记录';
  // 第二十轮：关于页 → 隐私政策 sheet。
  @State showPrivacyPolicy: boolean = false;
  onOpenServers: () => void = () => {};

  aboutToAppear(): void {
    this.reload();
    runtime.syncNotificationPermissionState().then(() => { this.reload(); }).catch(() => {});
  }
  onRev(): void { this.reload(); }

  private reload(): void {
    const settings = runtime.store.settings;
    this.whitelistText = settings.whitelistExts.join(', ');
    this.blacklistText = settings.blacklistExts.join(', ');
    this.notifyComplete = settings.notifyComplete;
    this.notifyFail = settings.notifyFail;
    this.notifyProgress = settings.notifyProgress;
    this.notifySound = settings.notifySound;
    this.notifyPermissionAsked = settings.notifyPermissionAsked;
    const perm = AppStorage.get<string>('msNotifyPermission');
    this.notifyPermState = perm === undefined ? 'unasked' : perm;
    this.notifyPermLabel = permissionStateLabel(this.notifyPermState);
    const res = AppStorage.get<string>('msNotifyResultText');
    this.notifyResultLine = res === undefined ? notifyResultText(null) : res;
    this.motionEnabled = settings.motionEnabled;
    this.hapticEnabled = settings.hapticEnabled;
    this.serverCount = runtime.store.servers.length;
    const server = runtime.store.activeServer();
    this.activeName = server !== undefined ? server.name : '';
    // 第十四轮：最近一次卡片手动刷新诊断（时间 + 成功条数 / 失败原因；不含 token / 服务器地址）。
    try {
      const ctx = runtime.context;
      if (ctx !== undefined) this.cardRefreshText = cardRefreshDiagLine(FormStore.readRefreshDiag(ctx));
    } catch (_) {}
  }

  private toast(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch (_) {}
  }

  private persist(showToast: boolean): void {
    const next: GlobalSettings = {
      whitelistExts: normalizeExts(splitExtText(this.whitelistText)),
      blacklistExts: normalizeExts(splitExtText(this.blacklistText)),
      notifyComplete: this.notifyComplete, notifyFail: this.notifyFail,
      notifyProgress: this.notifyProgress, notifySound: this.notifySound,
      notifyPermissionAsked: this.notifyPermissionAsked,
      motionEnabled: this.motionEnabled, hapticEnabled: this.hapticEnabled
    };
    runtime.store.saveSettings(next).then(() => {
      AppStorage.setOrCreate<boolean>('msMotionEnabled', this.motionEnabled);
      AppStorage.setOrCreate<boolean>('msHapticEnabled', this.hapticEnabled);
      bumpRevision();
      if (showToast) this.toast('已保存全局后缀配置');
    }).catch(() => this.toast('保存失败'));
  }

  // 第二十轮：关于页的联系邮箱（点一下复制；不上传）。
  private copyContactEmail(): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, PRIVACY_CONTACT_EMAIL);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.toast('已复制联系邮箱');
      }).catch(() => { this.toast('复制失败，请手动记录邮箱：' + PRIVACY_CONTACT_EMAIL); });
    } catch (_) { this.toast('复制失败，请手动记录邮箱：' + PRIVACY_CONTACT_EMAIL); }
  }

  private exportLogs(): void {
    let diag: CardRefreshDiag | null = null;
    try { if (runtime.context !== undefined) diag = FormStore.readRefreshDiag(runtime.context); } catch (_) {}
    const text = buildOperationLog(runtime.store.records, APP_VERSION_NAME, diag);
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.toast(`已复制操作日志（${runtime.store.records.length} 条记录，不含 Token）`);
    }).catch(() => { this.toast('导出失败，请重试'); });
  }

  private openNotificationSettings(): void {
    const ctx = runtime.context;
    if (ctx === undefined) return;
    try {
      notificationManager.openNotificationSettingsWithResult(ctx).then((result: notificationManager.NotificationSetting) => {
        this.notifyPermState = result !== undefined && result.notificationEnabled === true ? 'granted' : 'denied';
        AppStorage.setOrCreate<string>('msNotifyPermission', this.notifyPermState);
        this.notifyPermLabel = permissionStateLabel(this.notifyPermState);
        if (this.notifyPermState === 'granted') {
          this.toast('通知已开启');
          // 第十七轮：授权回来立刻补发当前进行中的进度通知。
          runtime.republishActiveProgress().then(() => { this.reload(); }).catch(() => {});
        }
      }).catch((err: BusinessError) => {
        this.toast(`打开通知设置失败（${err.code}）`);
      });
    } catch (_) {
      this.toast('打开通知设置失败');
    }
  }

  // 第十八轮：设置页「开启通知授权」——再次主动拉起系统通知授权框（未授权 / 已拒绝都能点）。
  private requestAuthorization(): void {
    runtime.requestNotificationAuthorization().then((ok: boolean) => {
      this.reload();
      if (ok) this.toast('通知已授权，已补发当前进度通知');
      else this.toast('未获得通知授权，可稍后再试或去系统设置开启');
    }).catch(() => { this.reload(); });
  }

  private toggleValue(kind: string): boolean {
    if (kind === 'complete') return this.notifyComplete;
    if (kind === 'fail') return this.notifyFail;
    if (kind === 'progress') return this.notifyProgress;
    if (kind === 'motion') return this.motionEnabled;
    if (kind === 'haptic') return this.hapticEnabled;
    return this.notifySound;
  }

  private setToggle(kind: string, value: boolean): void {
    if (kind === 'complete') this.notifyComplete = value;
    else if (kind === 'fail') this.notifyFail = value;
    else if (kind === 'progress') this.notifyProgress = value;
    else if (kind === 'motion') this.motionEnabled = value;
    else if (kind === 'haptic') this.hapticEnabled = value;
    else this.notifySound = value;
    this.persist(false);
  }

  // 只传常量 kind / 文案；开关值在 builder 内部读 @State（按值传状态变量不会刷新）。
  @Builder
  toggleRow(kind: string, title: string, hint: string) {
    Row() {
      Column({ space: 2 }) {
        Text(title).fontSize(14).fontColor($r('sys.color.font_primary'))
        Text(hint).fontSize(12).fontColor($r('sys.color.font_tertiary'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.toggleValue(kind) })
        .onChange((isOn: boolean) => { this.setToggle(kind, isOn); })
    }.width('100%').padding({ top: 6, bottom: 6 })
  }

  @Builder
  groupTitle(icon: Resource, title: string) {
    Row({ space: 6 }) {
      SymbolGlyph(icon).fontSize(17).fontColor([$r('sys.color.font_secondary')])
      Text(title).fontSize(13).fontColor($r('sys.color.font_secondary'))
    }.width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text('设置').fontSize(26).fontWeight(700).fontColor($r('sys.color.font_primary')).width('100%')
          .margin({ bottom: 4 })

        // 服务器管理入口
        Column({ space: 6 }) {
          this.groupTitle($r('sys.symbol.cloud'), '服务器')
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.icloud')).fontSize(22).fontColor([$r('sys.color.brand')])
            Column({ space: 2 }) {
              Text('服务器管理').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary'))
              Text(this.serverCount > 0 ? `当前：${this.activeName} · 共 ${this.serverCount} 台` : '还没有服务器')
                .fontSize(12).fontColor($r('sys.color.font_secondary'))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
          }.width('100%').padding(12).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => this.onOpenServers())
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))

        // 全局后缀
        Column({ space: 8 }) {
          this.groupTitle($r('sys.symbol.list_checkmask'), '全局后缀配置（新建任务默认沿用）')
          Text('白名单后缀（逗号分隔）').fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          TextInput({ text: this.whitelistText, placeholder: 'mp4, mkv, avi ...' })
            .fontSize(14).height(42).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
            .onChange((value: string) => { this.whitelistText = value; })
          Text('黑名单后缀（优先级高于白名单）').fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          TextInput({ text: this.blacklistText, placeholder: 'tmp, part ...' })
            .fontSize(14).height(42).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
            .onChange((value: string) => { this.blacklistText = value; })
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(18).fontColor([$r('sys.color.font_on_primary')])
              Text('保存后缀配置').fontSize(14).fontColor($r('sys.color.font_on_primary'))
            }
          }.height(40).borderRadius(20)
            .backgroundColor($r('sys.color.brand'))
            .onClick(() => this.persist(true))
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))

        // 光感与互动（第四轮）
        Column({ space: 2 }) {
          this.groupTitle($r('sys.symbol.sun_max'), '光感与互动')
          this.toggleRow('motion', '动效', 'Dock 指示器滑动、按压回弹、切页弹跳；关闭后仅保留静态选中态')
          this.toggleRow('haptic', '触觉反馈', '切页/按压时的轻震动（设备支持时）；关闭后不震动')
          Text('低端设备（材质等级=流畅）或关闭动效时，沉浸光感材质自动降级为静态一层；功能不受影响。系统「减弱动效」开关无公开 API，暂以本开关代替。')
            .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%').padding({ top: 4 })
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))

        // 通知
        Column({ space: 2 }) {
          this.groupTitle($r('sys.symbol.bell'), '通知')
          Text(`通知权限：${this.notifyPermLabel}`).fontSize(12)
            .fontColor(this.notifyPermState === 'granted' ? '#2EA44F' : '#D98A2B').width('100%')
          Text(this.notifyResultLine).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          if (shouldShowNotificationGrantButton(this.notifyPermState)) {
            Column({ space: 6 }) {
              Text(isNotificationPermanentlyDenied(this.notifyPermState)
                ? '通知已被拒绝：可点下方「开启通知授权」再次拉起系统授权框，或去系统设置手动开启。'
                : '第一次打开 App（及升级后首次）且通知未授权时，会像其他软件一样主动弹出系统通知授权请求。')
                .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
              Button() {
                Row({ space: 4 }) {
                  SymbolGlyph($r('sys.symbol.bell')).fontSize(16).fontColor([$r('sys.color.brand')])
                  Text('开启通知授权').fontSize(13).fontColor($r('sys.color.brand'))
                }
              }.height(36).borderRadius(18).backgroundColor($r('sys.color.comp_background_secondary'))
                .onClick(() => { this.requestAuthorization(); })
            }.width('100%').padding(8).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
          }
          this.toggleRow('complete', '完成通知', '同步完成后发系统通知（成功 / 跳过 / 失败数）')
          this.toggleRow('fail', '失败通知', '有失败项或已停止时发系统通知；点开可重试失败项')
          this.toggleRow('progress', '进度通知（实况窗降级）', '运行中发同一条常驻进度通知：只在进度变化时更新（最小间隔 1.2 秒），内容不变不刷屏')
          this.toggleRow('sound', '声音 / 震动', '保留开关（当前版本通知跟随系统默认提醒）')
          if (this.notifyPermState === 'denied' || this.notifyPermState === 'hint') {
            Column({ space: 6 }) {
              Text('通知权限已关闭：同步进度不会显示在通知栏。点下方按钮去设置开启（不会反复弹系统授权框）。')
                .fontSize(12).fontColor('#D98A2B').width('100%')
              Button() {
                Row({ space: 4 }) {
                  SymbolGlyph($r('sys.symbol.bell')).fontSize(16).fontColor([$r('sys.color.brand')])
                  Text('去设置开启通知').fontSize(13).fontColor($r('sys.color.brand'))
                }
              }.height(36).borderRadius(18).backgroundColor($r('sys.color.comp_background_secondary'))
                .onClick(() => { this.openNotificationSettings(); })
            }.width('100%').padding(8).borderRadius(12).backgroundColor('#1FD98A2B')
          }
          Text('边界（如实）：App 被杀/划掉后通知不再更新（服务器继续传）；重开 App 会补发结果通知。不做后台常驻/保活。实况窗（Live View）需在 AppGallery Connect 申请场景权益（进度类型 PROGRESS）+ 调测设备白名单满 24 小时；本机无该权益，未接入，改为进度通知降级。')
            .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%').padding({ top: 4 })
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))

        // 桌面服务卡片
        Column({ space: 6 }) {
          this.groupTitle($r('sys.symbol.square_grid_2x2'), '桌面服务卡片')
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.square_grid_2x2')).fontSize(22).fontColor([$r('sys.color.brand')])
            Text('Moli List · 任务卡片（2×2 / 2×4）').fontSize(15).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
          }.width('100%')
          Text('添加：桌面空白处双指捏合（或长按空白）→ 服务卡片 → 找到「Moli List」→ 添加 2×2 或 2×4 卡片。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Text('配置：长按已添加的卡片 → 编辑，选择绑定的任务和点按行为（直接运行 / 打开并自动开始 / 仅打开任务）。卡片只在点右下角刷新按钮或打开 App 同步时更新，无自动后台刷新/定时兜底。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Text('点右下角刷新：只按「本次运行」的服务器任务状态更新进度（总数=本次下发数，不把历史复制任务算进来）。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Text(this.cardRefreshText)
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))

        // 操作日志导出
        Column({ space: 6 }) {
          this.groupTitle($r('sys.symbol.doc_text'), '操作日志')
          Text('把本机执行记录摘要复制成纯文本（不含 Token / 凭据），可粘贴到备忘录或发给开发者排查问题。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Button() {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(18).fontColor([$r('sys.color.brand')])
              Text('导出操作日志（复制）').fontSize(14).fontColor($r('sys.color.brand'))
            }
          }.height(40).borderRadius(20)
            .backgroundColor($r('sys.color.comp_background_secondary'))
            .onClick(() => this.exportLogs())
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))

        // 关于
        Column({ space: 6 }) {
          this.groupTitle($r('sys.symbol.info_circle'), '关于')
          Row({ space: 12 }) {
            Image($r('app.media.app_icon')).width(56).height(56).borderRadius(14)
              .accessibilityText('Moli List 应用图标')
            Column({ space: 2 }) {
              Text('Moli List').fontSize(18).fontWeight(700).fontColor($r('sys.color.font_primary'))
              Text('版本 0.3.6（versionCode 100020）· 包名 com.molisync.app').fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          }.width('100%').alignItems(VerticalAlign.Center)
          Text('这是一个把 OpenList 服务器上的目录单向同步到另一个目录的手机端监控/遥控器：递归比对、跳过已存在、提交复制、查看进度。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Text('监控型架构：真正复制数据的是 OpenList 服务器，手机只下指令、看进度，不搬运数据，也不需要常驻后台或重保活。App 被杀掉/划掉、手机重启都不影响服务器端复制任务。再次打开 App、进入作业详情或下拉刷新时，会主动向服务器查询 undone/done 任务，按本地保存的任务 ID 与源/目标路径重建进度。查看进度是只读的：打开 App、进任务列表、进详情、下拉刷新只查询 undone/done，绝不触发扫描、不重新提交、不取消服务器任务；只有你明确点「运行 / 继续 / 只重试失败」才会强制扫描，且运行前会先查服务器是否已有进行中任务。每次运行会先强制刷新源/目标目录、比对出全部待复制文件，然后按源/目标目录分组用 names[] 批量一次性下发给 OpenList 排队（并发由 OpenList 服务器端设置决定，手机端不再逐个控制提交节奏），下发完成后 App 只读监控服务器任务进度。暂停 = 取消服务器端未完成任务（已完成保留），继续 = 重新扫描比对后把剩余文件再次一次性下发；停止 = 取消全部未完成服务器任务并结束本次运行；暂停/停止都会二次确认。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          // 第二十轮：隐私政策入口（完整政策）+ 联系邮箱（点击复制）。
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(16).fontColor([$r('sys.color.brand')])
            Text('查看隐私政策（' + PRIVACY_POLICY_TITLE + '）').fontSize(13).fontColor($r('sys.color.brand')).layoutWeight(1)
            Text('隐私政策版本 ' + PRIVACY_POLICY_VERSION).fontSize(11).fontColor($r('sys.color.font_tertiary'))
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(24).fontColor([$r('sys.color.icon_tertiary')])
          }.width('100%').padding(10).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
            .accessibilityText('查看隐私政策')
            .onClick(() => { this.showPrivacyPolicy = true; })
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.info_circle')).fontSize(16).fontColor([$r('sys.color.brand')])
            Text('联系邮箱：' + PRIVACY_CONTACT_EMAIL).fontSize(13).fontColor($r('sys.color.font_primary')).layoutWeight(1)
            Text('点击复制').fontSize(11).fontColor($r('sys.color.font_tertiary'))
          }.width('100%').padding(10).borderRadius(12).backgroundColor($r('sys.color.comp_background_secondary'))
            .accessibilityText('联系邮箱 ' + PRIVACY_CONTACT_EMAIL)
            .onClick(() => { this.copyContactEmail(); })
          Text('隐私：Token 只存本机安全存储（HUKS / Asset Store），不写日志、不上传第三方、不随日志导出；界面默认掩码显示。')
          Text('权限：仅申请网络（INTERNET，访问你配置的 OpenList 服务器）与振动（VIBRATE，用于可关闭的轻触反馈）；不申请存储、相机、麦克风、位置、通讯录等权限。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Text('通知：运行中发常驻进度通知（任务名/百分比/已完成/总数/当前文件/平均与瞬时速度/预计完成），带暂停、停止按钮（与 App 内同样二次确认），点通知进详情；完成/失败另发结果通知。第一次打开 App（及升级后首次、通知未授权时）会主动弹出系统通知授权请求；授权后若有进行中任务会立刻补发进度通知。被拒后不再反复弹，可在设置页点「开启通知授权」再次拉起，或去系统设置开启。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
          Text('实况窗（Live View）未接入：官方「进度」场景（EVENT=PROGRESS）需在 AppGallery Connect 申请实况窗服务权益（正式权益要评审 7 个工作日；调测权益要加调测设备并等 Push Token 满 24 小时），本机没有该权益；且本地实况窗只在应用前台可创建、更新依赖应用进程存活，跨进程要用 Push Kit。→ 本版本用系统进度通知降级，并如实标注。')
            .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
          Text('深色模式：跟随系统（全页面 / Dock / 卡片 / 弹窗深浅两套配色，文字对比度达标；启动页深色背景同步，不白闪）。')
            .fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
        }.width('100%').padding(12).borderRadius(18).backgroundColor($r('sys.color.background_secondary'))
      }
      .width('100%').padding({ left: 14, right: 14, top: this.statusInset + 8, bottom: this.navInset + 100 })
    }
    .width('100%').height('100%').scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    .bindSheet($$this.showPrivacyPolicy, this.privacyPolicySheet(), {
      height: '82%',
      dragBar: true,
      showClose: false,
      onDisappear: () => { this.showPrivacyPolicy = false; }
    })
  }

  // 第二十轮：隐私政策全文（关于页入口 / 首次启动弹窗都指向这份文本）。
  @Builder
  privacyPolicySheet() {
    Column() {
      Row() {
        Text(PRIVACY_POLICY_TITLE).fontSize(17).fontWeight(700).fontColor($r('sys.color.font_primary')).layoutWeight(1)
        Text('版本 ' + PRIVACY_POLICY_VERSION).fontSize(11).fontColor($r('sys.color.font_tertiary'))
      }.width('100%').padding({ bottom: 8 })
      Scroll() {
        Column({ space: 10 }) {
          ForEach(PRIVACY_SECTIONS, (section: PrivacySection) => {
            Column({ space: 4 }) {
              Text(section.title).fontSize(14).fontWeight(600).fontColor($r('sys.color.font_primary')).width('100%')
              Text(section.body).fontSize(12).fontColor($r('sys.color.font_secondary')).width('100%')
            }.width('100%').alignItems(HorizontalAlign.Start)
          })
          Text('联系邮箱：' + PRIVACY_CONTACT_EMAIL).fontSize(12).fontColor($r('sys.color.brand')).width('100%')
            .onClick(() => { this.copyContactEmail(); })
        }.width('100%')
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
      Button('关闭').height(40).fontSize(14).fontColor($r('sys.color.brand'))
        .backgroundColor($r('sys.color.comp_background_secondary'))
        .onClick(() => { this.showPrivacyPolicy = false; })
    }
    .width('100%').height('100%').padding(16)
  }
}

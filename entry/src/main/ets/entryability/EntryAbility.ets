import { UIAbility, Want, Configuration } from '@kit.AbilityKit';
import { formInfo } from '@kit.FormKit';
import { display, window } from '@kit.ArkUI';
import { rpc } from '@kit.IPCKit';
import { runtime } from '../ui/Runtime';
import { isDarkColorMode, systemBarContentColor, paletteFor } from '../model/ThemeModel';
import { NOTIFY_PARAM_ACTION, NOTIFY_PARAM_TASK, NOTIFY_PARAM_RETRY, NOTIFY_PARAM_OPEN_TASK } from '../model/NotificationModel';

// Minimal Parcelable reply for the card "call" event (values are unused).
class EmptyParcelable implements rpc.Parcelable {
  marshalling(messageSequence: rpc.MessageSequence): boolean { return true; }
  unmarshalling(messageSequence: rpc.MessageSequence): boolean { return true; }
}

export default class EntryAbility extends UIAbility {
  private mainWindow?: window.Window;
  private insetsChanged: () => void = () => {};

  onForeground(): void {
    AppStorage.setOrCreate<boolean>('msForeground', true);
    // 第七轮：回到前台（例如 App 被划掉后重新打开）主动向服务器查询任务进度。
    // 第十七轮：同一次对账里，若发现有进行中任务但通知栏没有进度通知 → 立刻补发（同 id）。
    if (runtime.storeReady) runtime.onAppForeground().catch(() => {});
  }
  onBackground(): void { AppStorage.setOrCreate<boolean>('msForeground', false); }

  private consumeWant(want: Want): void {
    try {
      const params = want.parameters;
      if (params !== undefined) {
        const value = params['molisyncRecordId'];
        if (typeof value === 'string' && value.length > 0) {
          AppStorage.setOrCreate<string>('msOpenRecordId', value as string);
        }
        // 第十六轮：点进度通知进详情 / 通知内暂停、停止按钮 / 失败通知点开重试失败项。
        const openTask = params[NOTIFY_PARAM_OPEN_TASK];
        if (typeof openTask === 'string' && openTask.length > 0) {
          AppStorage.setOrCreate<string>('msOpenTaskId', openTask as string);
        }
        const action = params[NOTIFY_PARAM_ACTION];
        if (typeof action === 'string' && action.length > 0) {
          AppStorage.setOrCreate<string>('msNotifyAction', action as string);
          const actionTask = params[NOTIFY_PARAM_TASK];
          AppStorage.setOrCreate<string>('msNotifyTaskId', typeof actionTask === 'string' ? actionTask as string : '');
        }
        const retry = params[NOTIFY_PARAM_RETRY];
        if (retry === '1') {
          if (typeof value === 'string' && value.length > 0) {
            AppStorage.setOrCreate<string>('msRetryFailedRecord', value as string);
          } else if (typeof openTask === 'string' && openTask.length > 0) {
            AppStorage.setOrCreate<string>('msRetryFailedTaskId', openTask as string);
          }
        }
      }
    } catch (_) {}
    this.consumeCardWant(want);
  }

  // 第十六轮：深色模式跟随系统 —— 状态存 AppStorage，系统栏文字颜色与窗口背景跟着深浅色切换（不白闪）。
  private applyDarkMode(colorMode: number | undefined): boolean {
    const dark = isDarkColorMode(colorMode);
    AppStorage.setOrCreate<boolean>('msDarkMode', dark);
    return dark;
  }

  private applyWindowChrome(dark: boolean): void {
    const win = this.mainWindow;
    if (win === undefined) return;
    try {
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000', navigationBarColor: '#00000000',
        statusBarContentColor: systemBarContentColor(dark),
        navigationBarContentColor: systemBarContentColor(dark)
      }).catch(() => {});
    } catch (_) {}
    try { win.setWindowBackgroundColor(paletteFor(dark).pageBg); } catch (_) {}
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const dark = this.applyDarkMode(newConfig.colorMode);
    this.applyWindowChrome(dark);
  }

  // 卡片点击：postCardAction router 的 params 是 JSON 字符串；卡片扩展 startAbility
  // 时带来的则是直接参数。两种都接受；formConfigAbility（长按卡片 → 编辑）只带 formId。
  private consumeCardWant(want: Want): void {
    try {
      const params = want.parameters;
      if (params === undefined) return;
      let taskId = '';
      let action = '';
      const raw = params['params'];
      if (typeof raw === 'string' && (raw as string).length > 0) {
        try {
          const parsed = JSON.parse(raw as string) as Record<string, string>;
          const t = parsed['molisyncCardTaskId'];
          if (typeof t === 'string') taskId = t;
          const a = parsed['molisyncCardAction'];
          if (typeof a === 'string') action = a;
        } catch (_) {}
      }
      const dt = params['molisyncCardTaskId'];
      if (typeof dt === 'string' && (dt as string).length > 0) taskId = dt as string;
      const da = params['molisyncCardAction'];
      if (typeof da === 'string' && (da as string).length > 0) action = da as string;

      let formId = '';
      const keys: string[] = [formInfo.FormParam.IDENTITY_KEY, 'formId', 'cardId'];
      for (let i = 0; i < keys.length; i++) {
        const v = params[keys[i]];
        if (typeof v === 'string' && (v as string).length > 0) { formId = v as string; break; }
      }

      if (action.length > 0) {
        AppStorage.setOrCreate<string>('msCardTaskId', taskId);
        AppStorage.setOrCreate<string>('msCardFormId', formId);
        AppStorage.setOrCreate<string>('msCardAction', action);
      } else if (formId.length > 0) {
        AppStorage.setOrCreate<string>('msFormConfigId', formId);
      }
    } catch (_) {}
  }

  onCreate(want: Want): void {
    AppStorage.setOrCreate<boolean>('msForeground', true);
    this.applyDarkMode(this.context.config.colorMode);
    this.consumeWant(want);
    this.registerCardCallee();
  }

  // postCardAction 'call' 事件：卡片在桌面直接点「运行」→ 本 Ability 被拉到后台（不显示界面）
  // → 通过 callee 回调拿到 taskId 并入队。需要 KEEP_BACKGROUND_RUNNING 权限（已在 module.json5）。
  private registerCardCallee(): void {
    try {
      this.callee.on('molisyncRunTask', (data: rpc.MessageSequence): rpc.Parcelable => {
        this.handleCardCall(data);
        return new EmptyParcelable();
      });
    } catch (_) {}
  }

  private handleCardCall(data: rpc.MessageSequence): void {
    try {
      const raw = data.readString();
      let payload = raw;
      try {
        const outer = JSON.parse(raw) as Record<string, string>;
        const inner = outer['params'];
        if (typeof inner === 'string' && inner.length > 0) payload = inner;
      } catch (_) {}
      const parsed = JSON.parse(payload) as Record<string, string>;
      let taskId = '';
      const t = parsed['taskId'];
      if (typeof t === 'string') taskId = t;
      if (taskId.length === 0) {
        const t2 = parsed['molisyncCardTaskId'];
        if (typeof t2 === 'string') taskId = t2;
      }
      if (taskId.length === 0) return;
      this.startCardTask(taskId);
    } catch (_) {}
  }

  private startCardTask(taskId: string): void {
    runtime.context = this.context;
    if (runtime.storeReady) {
      this.enqueueCardTask(taskId);
      return;
    }
    runtime.store.init(this.context).then(() => {
      runtime.storeReady = true;
      this.enqueueCardTask(taskId);
    }).catch(() => {});
  }

  // 第十二轮：卡片（含旧版 call 路径）绝不再直接入队 ——
  // 只把 App 拉到该任务进度页，由 Index.requestCardRun 统一做服务器预检 + 防重复确认后才入队。
  private enqueueCardTask(taskId: string): void {
    const task = runtime.store.tasks.find((t) => t.id === taskId);
    if (task === undefined || !task.enabled) return;
    // 只带参数把 App 拉到前台（onNewWant → consumeCardWant 会写入 AppStorage），
    // 由 Index.requestCardRun 统一预检 + 确认；执行结果只走这一条路，避免重复弹确认。
    try {
      const want: Want = {
        bundleName: 'com.molisync.app', abilityName: 'EntryAbility',
        parameters: { molisyncCardAction: 'run', molisyncCardTaskId: taskId }
      };
      this.context.startAbility(want).catch(() => {});
    } catch (_) {}
  }

  onDestroy(): void {
    try { this.callee.off('molisyncRunTask'); } catch (_) {}
  }

  onNewWant(want: Want): void {
    this.consumeWant(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow().then(async (mainWindow: window.Window) => {
      this.mainWindow = mainWindow;
      const darkNow = isDarkColorMode(this.context.config.colorMode);
      this.applyDarkMode(this.context.config.colorMode);
      let fullscreen = false;
      try { await mainWindow.setWindowLayoutFullScreen(true); fullscreen = true; } catch (_) {}
      try {
        await mainWindow.setWindowSystemBarProperties({
          statusBarColor: '#00000000', navigationBarColor: '#00000000',
          statusBarContentColor: systemBarContentColor(darkNow),
          navigationBarContentColor: systemBarContentColor(darkNow)
        });
      } catch (_) {}
      try { await mainWindow.setWindowBackgroundColor(paletteFor(darkNow).pageBg); } catch (_) {}
      this.insetsChanged = (): void => {
        if (!fullscreen) return;
        try {
          const density = display.getDefaultDisplaySync().densityPixels || 1;
          const system = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
          const navigation = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
          const cutout = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
          AppStorage.setOrCreate<number>('msStatusInset', Math.max(system.topRect.height, cutout.topRect.height) / density);
          AppStorage.setOrCreate<number>('msNavInset', Math.max(system.bottomRect.height, navigation.bottomRect.height, cutout.bottomRect.height) / density);
          AppStorage.setOrCreate<number>('msLeftInset', Math.max(system.leftRect.width, navigation.leftRect.width, cutout.leftRect.width) / density);
          AppStorage.setOrCreate<number>('msRightInset', Math.max(system.rightRect.width, navigation.rightRect.width, cutout.rightRect.width) / density);
        } catch (_) {}
      };
      this.insetsChanged();
      try { mainWindow.on('avoidAreaChange', this.insetsChanged); } catch (_) {}
      await windowStage.loadContent('pages/Index');
    }).catch(() => { windowStage.loadContent('pages/Index'); });
  }

  onWindowStageDestroy(): void {
    try { this.mainWindow?.off('avoidAreaChange', this.insetsChanged); } catch (_) {}
    this.mainWindow = undefined;
  }
}

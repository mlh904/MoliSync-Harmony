// Persistent store for desktop service card (Form) bindings and live run state.
// Uses the synchronous preferences API so FormExtensionAbility callbacks (which
// must return within a few seconds) can read/write without awaiting.
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { SyncTask, ServerConfig, ServerTaskBinding, RunSnapshot, RunScope, CardRefreshDiag } from '../model/Models';
import {
  WidgetBinding, WidgetLiveView, WidgetTaskInput, WidgetProgressInput, WidgetCardData,
  WidgetRefreshInput, idleRefreshState,
  buildWidgetCard, normalizeDimension, upsertProgressEntry, clearProgressEntry
} from '../widget/WidgetModel';
import { CardRefreshSource } from '../widget/CardRefresh';

const BINDINGS_STORE: string = 'molisync_forms';
const LIVE_STORE: string = 'molisync_live';
const PROGRESS_STORE: string = 'molisync_cardprog';
const REFRESH_STORE: string = 'molisync_cardrefresh';
const APP_STORE: string = 'molisync_store';

interface CardProgressSnap {
  taskId: string;
  snapshot: RunSnapshot;
}

export class FormStore {
  private static bindingsPrefs(ctx: common.Context): preferences.Preferences {
    return preferences.getPreferencesSync(ctx, { name: BINDINGS_STORE });
  }

  private static livePrefs(ctx: common.Context): preferences.Preferences {
    return preferences.getPreferencesSync(ctx, { name: LIVE_STORE });
  }

  private static flush(prefs: preferences.Preferences): void {
    try {
      prefs.flush().catch(() => {});
    } catch (_) {}
  }

  static readBindings(ctx: common.Context): WidgetBinding[] {
    try {
      const prefs = FormStore.bindingsPrefs(ctx);
      const raw = prefs.getSync('bindings', '[]');
      if (typeof raw === 'string' && (raw as string).length > 0) {
        const parsed = JSON.parse(raw as string) as WidgetBinding[];
        if (Array.isArray(parsed)) return parsed;
      }
    } catch (_) {}
    return [];
  }

  private static writeBindings(ctx: common.Context, list: WidgetBinding[]): void {
    try {
      const prefs = FormStore.bindingsPrefs(ctx);
      prefs.putSync('bindings', JSON.stringify(list));
      FormStore.flush(prefs);
    } catch (_) {}
  }

  static findBinding(ctx: common.Context, formId: string): WidgetBinding | undefined {
    const list = FormStore.readBindings(ctx);
    for (const b of list) {
      if (b.formId === formId) return b;
    }
    return undefined;
  }

  /** Called from onAddForm: keeps an existing binding or creates a default one. */
  static ensureBinding(ctx: common.Context, formId: string, dimension: string): WidgetBinding {
    const list = FormStore.readBindings(ctx);
    for (const b of list) {
      if (b.formId === formId) return b;
    }
    const tasks = FormStore.readTasks(ctx);
    let defaultTaskId = '';
    for (const t of tasks) {
      if (t.enabled) { defaultTaskId = t.taskId; break; }
    }
    if (defaultTaskId.length === 0 && tasks.length > 0) defaultTaskId = tasks[0].taskId;
    const created: WidgetBinding = {
      formId: formId, taskId: defaultTaskId, behavior: 'autorun', dimension: normalizeDimension(dimension)
    };
    list.push(created);
    FormStore.writeBindings(ctx, list);
    return created;
  }

  static saveBinding(ctx: common.Context, formId: string, taskId: string, behavior: string): void {
    const list = FormStore.readBindings(ctx);
    let found = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].formId === formId) {
        const old = list[i];
        list[i] = {
          formId: formId, taskId: taskId, behavior: behavior,
          dimension: normalizeDimension(old.dimension)
        };
        found = true;
      }
    }
    if (!found) {
      list.push({ formId: formId, taskId: taskId, behavior: behavior, dimension: '2*2' });
    }
    FormStore.writeBindings(ctx, list);
  }

  static updateDimension(ctx: common.Context, formId: string, dimension: string): void {
    const list = FormStore.readBindings(ctx);
    for (let i = 0; i < list.length; i++) {
      if (list[i].formId === formId) {
        list[i] = {
          formId: formId, taskId: list[i].taskId, behavior: list[i].behavior,
          dimension: normalizeDimension(dimension)
        };
      }
    }
    FormStore.writeBindings(ctx, list);
  }

  static removeBinding(ctx: common.Context, formId: string): void {
    const list = FormStore.readBindings(ctx).filter((b: WidgetBinding): boolean => b.formId !== formId);
    FormStore.writeBindings(ctx, list);
  }

  static readLive(ctx: common.Context): WidgetLiveView[] {
    try {
      const prefs = FormStore.livePrefs(ctx);
      const raw = prefs.getSync('live', '[]');
      if (typeof raw === 'string' && (raw as string).length > 0) {
        const parsed = JSON.parse(raw as string) as WidgetLiveView[];
        if (Array.isArray(parsed)) return parsed;
      }
    } catch (_) {}
    return [];
  }

  private static writeLive(ctx: common.Context, list: WidgetLiveView[]): void {
    try {
      const prefs = FormStore.livePrefs(ctx);
      prefs.putSync('live', JSON.stringify(list));
      FormStore.flush(prefs);
    } catch (_) {}
  }

  static setLive(ctx: common.Context, live: WidgetLiveView): void {
    const list = FormStore.readLive(ctx);
    let replaced = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].taskId === live.taskId) { list[i] = live; replaced = true; }
    }
    if (!replaced) list.push(live);
    FormStore.writeLive(ctx, list);
  }

  static clearLive(ctx: common.Context, taskId: string): void {
    const list = FormStore.readLive(ctx).filter((l: WidgetLiveView): boolean => l.taskId !== taskId);
    FormStore.writeLive(ctx, list);
  }

  // ---- Round 12: server-reconciled progress the App wrote after querying OpenList ----

  static readProgress(ctx: common.Context): WidgetProgressInput[] {
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: PROGRESS_STORE });
      const raw = prefs.getSync('progress', '[]');
      if (typeof raw === 'string' && (raw as string).length > 0) {
        const parsed = JSON.parse(raw as string) as WidgetProgressInput[];
        if (Array.isArray(parsed)) return parsed;
      }
    } catch (_) {}
    return [];
  }

  private static writeProgress(ctx: common.Context, list: WidgetProgressInput[]): void {
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: PROGRESS_STORE });
      prefs.putSync('progress', JSON.stringify(list));
      FormStore.flush(prefs);
    } catch (_) {}
  }

  /** Called by the App after every server progress query (one entry per task). */
  static upsertProgress(ctx: common.Context, entry: WidgetProgressInput): void {
    try {
      FormStore.writeProgress(ctx, upsertProgressEntry(FormStore.readProgress(ctx), entry));
    } catch (_) {}
  }

  static clearProgress(ctx: common.Context, taskId: string): void {
    try {
      FormStore.writeProgress(ctx, clearProgressEntry(FormStore.readProgress(ctx), taskId));
    } catch (_) {}
  }

  /** Minimal task projection read straight from the app's preferences store. */
  static readTasks(ctx: common.Context): WidgetTaskInput[] {
    const out: WidgetTaskInput[] = [];
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: APP_STORE });
      const raw = prefs.getSync('tasks', '[]');
      if (typeof raw === 'string' && (raw as string).length > 0) {
        const tasks = JSON.parse(raw as string) as SyncTask[];
        if (Array.isArray(tasks)) {
          for (const t of tasks) {
            out.push({
              taskId: t.id, name: t.name, enabled: t.enabled,
              lastRunAt: t.lastRunAt, lastRunResult: t.lastRunResult
            });
          }
        }
      }
    } catch (_) {}
    return out;
  }

  // Round 12: every card shows ALL tasks —
  //   left  = the currently in-progress task's progress (or idle + last result)
  //   right = one compact row per sync task (name + status dot + run button)
  // ---- Round 13: manual refresh state (per-app, all cards show the same tasks) ----

  static readRefreshState(ctx: common.Context): WidgetRefreshInput {
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: REFRESH_STORE });
      const raw = prefs.getSync('state', '');
      if (typeof raw === 'string' && (raw as string).length > 0) {
        const parsed = JSON.parse(raw as string) as WidgetRefreshInput;
        if (parsed !== null && typeof parsed.state === 'string') return parsed;
      }
    } catch (_) {}
    return idleRefreshState();
  }

  static writeRefreshState(ctx: common.Context, state: WidgetRefreshInput): void {
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: REFRESH_STORE });
      prefs.putSync('state', JSON.stringify(state));
      FormStore.flush(prefs);
    } catch (_) {}
  }

  /** Read-only inputs the card process needs for the manual refresh (no token here). */
  static readRefreshSource(ctx: common.Context): CardRefreshSource {
    const source: CardRefreshSource = {
      tasks: [], servers: [], bindings: [], snapshots: new Map<string, RunSnapshot>(),
      scopes: new Map<string, RunScope>()
    };
    const scopes = new Map<string, RunScope>();
    try {
      // The App (UIAbility process) writes this store; drop our cached copy so the
      // card process reads the latest servers / tasks / bindings from disk.
      try { preferences.removePreferencesFromCacheSync(ctx, { name: APP_STORE }); } catch (_) {}
      const prefs = preferences.getPreferencesSync(ctx, { name: APP_STORE });
      const rawServers = prefs.getSync('servers', '[]');
      if (typeof rawServers === 'string' && (rawServers as string).length > 0) {
        const parsed = JSON.parse(rawServers as string) as ServerConfig[];
        if (Array.isArray(parsed)) source.servers = parsed;
      }
      const rawTasks = prefs.getSync('tasks', '[]');
      if (typeof rawTasks === 'string' && (rawTasks as string).length > 0) {
        const parsed = JSON.parse(rawTasks as string) as SyncTask[];
        if (Array.isArray(parsed)) source.tasks = parsed;
      }
      const rawBindings = prefs.getSync('serverTasks', '[]');
      if (typeof rawBindings === 'string' && (rawBindings as string).length > 0) {
        const parsed = JSON.parse(rawBindings as string) as ServerTaskBinding[];
        if (Array.isArray(parsed)) source.bindings = parsed;
      }
      const rawSnaps = prefs.getSync('progressSnaps', '[]');
      if (typeof rawSnaps === 'string' && (rawSnaps as string).length > 0) {
        const parsed = JSON.parse(rawSnaps as string) as CardProgressSnap[];
        if (Array.isArray(parsed)) {
          for (const e of parsed) {
            if (e !== null && typeof e.taskId === 'string' && e.snapshot !== undefined) {
              source.snapshots.set(e.taskId, e.snapshot);
            }
          }
        }
      }
      // 第十四轮：本次运行作用域（本次下发数 + 本次运行的服务器任务 ID 集合）。
      const rawScopes = prefs.getSync('runScopes', '[]');
      if (typeof rawScopes === 'string' && (rawScopes as string).length > 0) {
        const parsed = JSON.parse(rawScopes as string) as RunScope[];
        if (Array.isArray(parsed)) {
          for (const e of parsed) {
            if (e !== null && typeof e.taskId === 'string') scopes.set(e.taskId, e);
          }
        }
      }
    } catch (_) {}
    source.scopes = scopes;
    return source;
  }

  /** Write a full batch of fresh server entries (from the card's manual refresh). */
  static applyRefreshProgress(ctx: common.Context, fresh: WidgetProgressInput[]): void {
    try {
      const list = FormStore.readProgress(ctx);
      let merged = list.slice();
      for (const e of fresh) merged = upsertProgressEntry(merged, e);
      FormStore.writeProgress(ctx, merged);
      // 第十四轮：服务器对账进度比本机遗留的「实时快照」新 → 清掉旧 live，别让它挡住刚刷新的数字。
      for (const e of fresh) FormStore.clearLive(ctx, e.taskId);
    } catch (_) {}
  }

  // ---- 第十四轮：最近一次卡片手动刷新诊断（App 设置 / 操作日志可看；不记 token / 服务器地址） ----

  static readRefreshDiag(ctx: common.Context): CardRefreshDiag | null {
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: REFRESH_STORE });
      const raw = prefs.getSync('diag', '');
      if (typeof raw === 'string' && (raw as string).length > 0) {
        const parsed = JSON.parse(raw as string) as CardRefreshDiag;
        if (parsed !== null && typeof parsed.at === 'number') {
          const diag: CardRefreshDiag = {
            at: parsed.at,
            result: typeof parsed.result === 'string' ? parsed.result : '',
            reason: typeof parsed.reason === 'string' ? parsed.reason : '',
            count: typeof parsed.count === 'number' ? parsed.count : 0
          };
          return diag;
        }
      }
    } catch (_) {}
    return null;
  }

  static writeRefreshDiag(ctx: common.Context, diag: CardRefreshDiag): void {
    try {
      const prefs = preferences.getPreferencesSync(ctx, { name: REFRESH_STORE });
      prefs.putSync('diag', JSON.stringify(diag));
      FormStore.flush(prefs);
    } catch (_) {}
  }

  static buildCardData(ctx: common.Context, formId: string): WidgetCardData {
    const binding = FormStore.findBinding(ctx, formId);
    const dimension: string = binding !== undefined ? binding.dimension : '2*2';
    const tasks: WidgetTaskInput[] = FormStore.readTasks(ctx);
    const progress: WidgetProgressInput[] = FormStore.readProgress(ctx);
    const liveList: WidgetLiveView[] = FormStore.readLive(ctx);
    let live: WidgetLiveView | null = null;
    for (const l of liveList) {
      if (live === null || l.updatedAt >= live.updatedAt) live = l;
    }
    const refresh: WidgetRefreshInput = FormStore.readRefreshState(ctx);
    return buildWidgetCard({
      dimension: dimension, tasks: tasks, progress: progress, live: live, now: Date.now(), refresh: refresh
    });
  }
}

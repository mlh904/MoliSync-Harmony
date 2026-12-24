// Pushes task state changes to the desktop service cards bound to that task.
// Runs inside the UIAbility process; the FormExtensionAbility has its own
// onAddForm / onUpdateForm / onFormEvent entry points.
import { formBindingData, formProvider } from '@kit.FormKit';
import { common } from '@kit.AbilityKit';
import { FormStore } from '../data/FormStore';
import { WidgetBinding, WidgetCardData, WidgetLiveView, WidgetProgressInput } from '../widget/WidgetModel';

export class FormBridge {
  static async refreshForm(ctx: common.Context, formId: string): Promise<void> {
    try {
      const data: WidgetCardData = FormStore.buildCardData(ctx, formId);
      const binding = formBindingData.createFormBindingData(data);
      await formProvider.updateForm(formId, binding);
    } catch (_) {
      // A card that was removed by the desktop must never break the app flow.
    }
  }

  static async refreshTask(ctx: common.Context, taskId: string): Promise<void> {
    // Round 12: every card shows all tasks, so any task's change repaints all cards.
    await FormBridge.refreshAll(ctx);
  }

  static async refreshAll(ctx: common.Context): Promise<void> {
    const bindings: WidgetBinding[] = FormStore.readBindings(ctx);
    for (const b of bindings) await FormBridge.refreshForm(ctx, b.formId);
  }

  /** Called on run start / phase change / pause / resume (already throttled by caller). */
  static async publishLive(ctx: common.Context, taskId: string, phase: string, percent: number,
    currentFile: string, paused: boolean, synced: number = 0, total: number = 0, etaAt: number = 0,
    etaSeconds: number = -1): Promise<void> {
    const live: WidgetLiveView = {
      taskId: taskId, phase: phase, percent: Math.round(percent), currentFile: currentFile,
      paused: paused, updatedAt: Date.now(), synced: synced, total: total, etaAt: etaAt,
      etaSeconds: etaSeconds
    };
    FormStore.setLive(ctx, live);
    await FormBridge.refreshTask(ctx, taskId);
  }

  /** Called by the App after every server progress query (undone/done) for one task. */
  static recordProgress(ctx: common.Context, entry: WidgetProgressInput): void {
    FormStore.upsertProgress(ctx, entry);
    // 第十四轮：服务器对账进度比本机遗留的旧 live 新 → 清掉旧 live，别让它挡住刚刷新的数字。
    FormStore.clearLive(ctx, entry.taskId);
  }

  /** Repaint every card after a batch of server queries wrote new progress. */
  static async refreshAllAfterQuery(ctx: common.Context): Promise<void> {
    await FormBridge.refreshAll(ctx);
  }

  /** Called once a run ends (success / failed / stopped): clears the live badge and refreshes. */
  static async finishTask(ctx: common.Context, taskId: string): Promise<void> {
    FormStore.clearLive(ctx, taskId);
    FormStore.clearProgress(ctx, taskId);
    await FormBridge.refreshTask(ctx, taskId);
  }
}

// Desktop service card (Form) lifecycle.
// A FormExtensionAbility is short-lived (~10s after a lifecycle callback returns),
// so it only reads/writes the small card stores and repaints the card.
// Round 13: the card's bottom-right refresh button posts postCardAction
// { action: 'message' } → onFormEvent → read-only OpenList listTasks('undone'|
// 'done') → FormStore progress → formProvider.updateForm. It never starts the
// app (no router / call) and never enqueues a sync. No scheduled refresh:
// form_config.json has updateEnabled=false / updateDuration=0.
import { formBindingData, FormExtensionAbility, formInfo, formProvider } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FormStore } from '../data/FormStore';
import { PrivacyStore } from '../data/PrivacyStore';
import { needsPrivacyConsent } from '../model/PrivacyModel';
import { SecretStore } from '../data/SecretStore';
import { OpenListClient } from '../api/OpenListClient';
import { TaskInfo } from '../api/OpenListTypes';
import { CardRefreshDeps, performCardRefresh, classifyCardRefreshError } from '../widget/CardRefresh';
import {
  WidgetCardData, WidgetProgressInput, WidgetRefreshInput, cardRefreshShouldSkip,
  dimensionFromParam, normalizeDimension
} from '../widget/WidgetModel';

const TAG: string = 'MoliSyncForm';
const DOMAIN: number = 0x0000;

// Round 13: card-process deps. Token comes from system Asset Store (SecretStore);
// the HTTP client uses short timeouts because FormExtensionAbility lives ~10s.
class FormCardRefreshDeps implements CardRefreshDeps {
  tokenFor(credentialId: string): Promise<string> {
    return SecretStore.get(credentialId);
  }

  listTasks(address: string, token: string, action: string): Promise<TaskInfo[]> {
    const client = new OpenListClient(address, token, 3000, 4000);
    return client.listTasks(action);
  }
}

export default class EntryFormAbility extends FormExtensionAbility {
  private formIdOf(want: Want): string {
    try {
      const params = want.parameters;
      if (params === undefined) return '';
      const value = params[formInfo.FormParam.IDENTITY_KEY];
      if (typeof value === 'string' && (value as string).length > 0) return value as string;
    } catch (_) {}
    return '';
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    try {
      const formId = this.formIdOf(want);
      if (formId.length > 0) {
        let dim = '2*2';
        const params = want.parameters;
        if (params !== undefined) {
          const raw = params[formInfo.FormParam.DIMENSION_KEY];
          if (raw !== undefined) dim = normalizeDimension(dimensionFromParam(`${raw}`));
        }
        FormStore.ensureBinding(this.context, formId, dim);
        const data = FormStore.buildCardData(this.context, formId);
        return formBindingData.createFormBindingData(data);
      }
    } catch (err) {
      hilog.error(DOMAIN, TAG, `onAddForm failed: ${(err as BusinessError).message}`);
    }
    return formBindingData.createFormBindingData(new WidgetCardData());
  }

  onUpdateForm(formId: string): void {
    this.push(formId);
  }

  onFormEvent(formId: string, message: string): void {
    // Round 13: the bottom-right refresh button posts postCardAction { action: 'message' } —
    // that reaches THIS FormExtensionAbility only (no router / call → App is not opened).
    // It must never enqueue a sync: onFormEvent only queries OpenList read-only.
    let event = '';
    try {
      const parsed = JSON.parse(message) as Record<string, string>;
      const value = parsed['molisyncCardEvent'];
      if (typeof value === 'string') event = value;
    } catch (_) {}
    if (event === 'refresh') {
      this.startManualRefresh(formId);
      return;
    }
    this.push(formId);
  }

  // ---- Round 13: manual refresh (tap → query OpenList → updateForm) ----

  private startManualRefresh(formId: string): void {
    try {
      const now = Date.now();
      const state: WidgetRefreshInput = FormStore.readRefreshState(this.context);
      if (cardRefreshShouldSkip(state, now)) return; // 刷新中防连点：不再发第二次请求
      // 第二十轮：同意隐私说明前不联网 —— 卡片手动刷新同样要先读同一份同意版本。
      PrivacyStore.readConsentVersion(this.context).then((v: string): void => {
        if (needsPrivacyConsent(v)) {
          hilog.warn(DOMAIN, TAG, 'manual refresh blocked: privacy consent missing');
          return;
        }
        this.beginManualRefreshNow(formId, now);
      }).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, `privacy consent read failed: ${(err as BusinessError).message}`);
      });
    } catch (err) {
      hilog.error(DOMAIN, TAG, `startManualRefresh failed code=${EntryFormAbility.errCode(err)}`);
    }
  }

  private beginManualRefreshNow(formId: string, now: number): void {
    try {
      const started: WidgetRefreshInput = { state: 'refreshing', startedAt: now, finishedAt: 0 };
      FormStore.writeRefreshState(this.context, started); // 同步落盘：第二次点击立刻被挡住
      this.pushAll(formId); // 按钮立即变「刷新中…」并禁用
      this.completeManualRefresh().catch(() => {});
    } catch (err) {
      hilog.error(DOMAIN, TAG, `beginManualRefreshNow failed code=${EntryFormAbility.errCode(err)}`);
    }
  }

  private async completeManualRefresh(): Promise<void> {
    try {
      const source = FormStore.readRefreshSource(this.context);
      const deps: CardRefreshDeps = new FormCardRefreshDeps();
      const fresh: WidgetProgressInput[] = await performCardRefresh(source, deps, Date.now());
      const finishedAt = Date.now();
      if (fresh.length === 0) {
        // 第十四轮：查询成功但本次运行在服务器上找不到任何对应任务 → 「无任务」。
        // 保留旧进度，绝不把 snapshotAt 改成 now 冒充成功（那样只会改更新时间不改数据）。
        hilog.warn(DOMAIN, TAG, 'manual refresh result: no task for current run');
        const noTask: WidgetRefreshInput = {
          state: 'failed', startedAt: 0, finishedAt: finishedAt, reason: 'no_task', count: 0
        };
        FormStore.writeRefreshState(this.context, noTask);
        FormStore.writeRefreshDiag(this.context, { at: finishedAt, result: 'failed', reason: 'no_task', count: 0 });
        this.pushAll();
        return;
      }
      FormStore.applyRefreshProgress(this.context, fresh);
      const done: WidgetRefreshInput = {
        state: 'success', startedAt: 0, finishedAt: finishedAt, reason: '', count: fresh.length
      };
      FormStore.writeRefreshState(this.context, done);
      FormStore.writeRefreshDiag(this.context, { at: finishedAt, result: 'success', reason: '', count: fresh.length });
      this.pushAll();
    } catch (err) {
      // 失败：旧进度一条都不动，只记下失败时刻与原因分类 → 卡片显示「更新失败·连不上 / 登录失效 HH:mm」。
      const reason = classifyCardRefreshError(err);
      const finishedAt = Date.now();
      hilog.warn(DOMAIN, TAG, `manual refresh failed code=${EntryFormAbility.errCode(err)} reason=${reason}`);
      const failed: WidgetRefreshInput = {
        state: 'failed', startedAt: 0, finishedAt: finishedAt, reason: reason, count: 0
      };
      FormStore.writeRefreshState(this.context, failed);
      FormStore.writeRefreshDiag(this.context, { at: finishedAt, result: 'failed', reason: reason, count: 0 });
      this.pushAll();
    }
  }

  private pushAll(fallbackFormId: string = ''): void {
    try {
      const bindings = FormStore.readBindings(this.context);
      let pushed = false;
      for (const b of bindings) {
        this.push(b.formId);
        pushed = true;
      }
      if (!pushed && fallbackFormId.length > 0) this.push(fallbackFormId);
    } catch (_) {}
  }

  // Never log token / server address — only the numeric error code.
  private static errCode(err: Object): string {
    try {
      const code = (err as BusinessError).code;
      if (typeof code === 'number') return `${code}`;
    } catch (_) {}
    return 'unknown';
  }

  onRemoveForm(formId: string): void {
    try {
      FormStore.removeBinding(this.context, formId);
    } catch (_) {}
  }

  onAcquireFormState(want: Want): formInfo.FormState {
    return formInfo.FormState.READY;
  }

  onSizeChanged(formId: string, newDimension: formInfo.FormDimension, newRect: formInfo.Rect): void {
    try {
      FormStore.updateDimension(this.context, formId, normalizeDimension(dimensionFromParam(`${newDimension}`)));
      this.push(formId);
    } catch (_) {}
  }

  private push(formId: string): void {
    try {
      const data: WidgetCardData = FormStore.buildCardData(this.context, formId);
      const binding = formBindingData.createFormBindingData(data);
      formProvider.updateForm(formId, binding).catch((err: BusinessError) => {
        hilog.warn(DOMAIN, TAG, `updateForm failed: ${err.message}`);
      });
    } catch (err) {
      hilog.error(DOMAIN, TAG, `push failed: ${(err as BusinessError).message}`);
    }
  }
}

// 第二十轮：隐私同意状态的只读入口。
// UI 侧由 AppStore / Runtime 读写；桌面卡片（FormExtensionAbility，独立进程）在联网前
// 用它读取同一份 preferences 里的隐私同意版本，确保「同意前不联网」在卡片侧也生效。
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME: string = 'molisync_store';
const CONSENT_KEY: string = 'privacyConsentVersion';

export class PrivacyStore {
  static async readConsentVersion(context: common.Context): Promise<string> {
    try {
      const prefs = await preferences.getPreferences(context, { name: STORE_NAME });
      const value = await prefs.get(CONSENT_KEY, '') as string;
      return typeof value === 'string' ? value : '';
    } catch (_) {
      return '';
    }
  }
}

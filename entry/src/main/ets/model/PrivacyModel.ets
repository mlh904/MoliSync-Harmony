// 第二十轮：首次启动隐私说明 / 隐私政策文本 / 同意状态判定（纯逻辑，可 Node 单测）。
// 「同意前不联网不收集」：只有 storedVersion === PRIVACY_POLICY_VERSION 才允许联网。
export const PRIVACY_POLICY_VERSION: string = '2026-12-25';
export const PRIVACY_POLICY_TITLE: string = 'Moli List 隐私政策';
export const PRIVACY_CONTACT_EMAIL: string = 'Aa270970@163.com';

export interface PrivacySection {
  title: string;
  body: string;
}

// 首次启动弹窗里的要点（同意前展示）。
export const PRIVACY_CONSENT_SUMMARY: string[] = [
  '本应用不注册账号、不接入广告/统计/第三方 SDK，不收集设备标识符、位置、通讯录、相册、麦克风、相机等个人信息。',
  '你主动填写的 OpenList 服务器地址、账号 Token、同步任务与运行记录只保存在本机；Token 加密存放在系统资产存储（Asset Store / HUKS），不写日志、不随日志导出。',
  '点击「同意并继续」前，本应用不会联网，也不会收集或上传任何信息。同意后才会访问你自己配置的 OpenList 服务器（用于查询同步进度、提交复制任务、浏览目录、测试连接）；不会把数据发给开发者或任何第三方。',
  '权限只申请：网络（访问你配置的 OpenList 服务器）与振动（可关闭的轻触反馈）；不申请存储、相机、麦克风、位置、通讯录等权限。',
  '你可以在「设置 → 关于 → 隐私政策」查看完整政策，或通过邮箱 Aa270970@163.com 联系我们。'
];

export const PRIVACY_SECTIONS: PrivacySection[] = [
  {
    title: '一、我们是谁',
    body: 'Moli List（包名 com.molisync.app）是一款把你在 OpenList 上配置的目录单向同步到另一个目录的手机端监控/遥控工具。开发者联系邮箱：Aa270970@163.com。'
  },
  {
    title: '二、我们收集哪些信息',
    body: '本应用不注册账号，不接入广告、统计或第三方 SDK，不收集设备标识符、位置、通讯录、相册、麦克风、相机等信息。仅使用你主动在应用内填写的信息：OpenList 服务器地址、账号 Token、同步任务（源/目标目录、后缀过滤）和运行记录。它们只保存在本机。'
  },
  {
    title: '三、数据如何存储与保护',
    body: '服务器地址、任务配置、运行记录保存在本机应用私有存储（Preferences）；Token 加密保存在系统资产存储（Asset Store / HUKS），不写日志、不随日志导出，界面默认掩码显示。卸载应用即删除本机数据；也可在应用内删除服务器、任务或记录。'
  },
  {
    title: '四、网络访问与数据共享',
    body: '你点击「同意并继续」后，应用才会访问你在应用内配置的 OpenList 服务器（HTTP/HTTPS），用于查询任务进度、提交复制任务、浏览目录、测试连接。应用不会把任何数据发送到开发者的服务器或其他第三方，不出售、出租或向任何第三方共享你的个人信息。'
  },
  {
    title: '五、权限说明',
    body: '网络（ohos.permission.INTERNET）：连接你配置的 OpenList 服务器，查询同步进度并提交复制任务。振动（ohos.permission.VIBRATE）：切页/按压时的轻触反馈，可在设置中关闭。不申请存储、相机、麦克风、位置、通讯录等权限。'
  },
  {
    title: '六、你的权利',
    body: '你可随时在设置中修改或删除服务器与任务、关闭通知与触觉反馈；拒绝首次隐私说明时应用不会联网，可退出应用。如需查询、更正、删除你的个人信息，或撤回同意，请通过邮箱 Aa270970@163.com 联系我们，我们会在 15 个工作日内答复。'
  },
  {
    title: '七、未成年人',
    body: '本应用不面向 14 周岁以下儿童。如你为未成年人，请在监护人陪同下阅读并同意本政策。'
  },
  {
    title: '八、政策更新与联系方式',
    body: '本政策的更新会在应用内「设置 → 关于 → 隐私政策」公布；如有重大变更，会再次弹出说明请你重新确认。联系邮箱：Aa270970@163.com。'
  }
];

// 同意前（未同意 / 旧版本同意 / 从没同意过）都要弹首次隐私说明。
export function needsPrivacyConsent(storedVersion: string): boolean {
  return storedVersion !== PRIVACY_POLICY_VERSION;
}

// 只有同意当前版本的隐私说明才允许联网（同意前不联网）。
export function privacyAllowsNetwork(storedVersion: string): boolean {
  return storedVersion === PRIVACY_POLICY_VERSION;
}

export function privacyConsentActionLabel(): string {
  return '同意并继续';
}

export function privacyDeclineLabel(): string {
  return '不同意并退出';
}

export function contactEmailLine(): string {
  return `联系邮箱：${PRIVACY_CONTACT_EMAIL}`;
}

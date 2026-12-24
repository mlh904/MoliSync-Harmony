// Failure reason classification with one-line advice (ADDENDUM: 失败原因分类显示).

export interface FailureGuide {
  key: string;
  label: string;
  advice: string;
  color: string;
}

function guide(key: string, label: string, advice: string, color: string): FailureGuide {
  return { key: key, label: label, advice: advice, color: color };
}

export function classifyFailure(reason: string): FailureGuide {
  const text = reason.toLowerCase();
  if (text.indexOf('401') >= 0 || text.indexOf('token') >= 0 || text.indexOf('密钥') >= 0) {
    return guide('auth', '密钥失效 / 401', '请到 设置 → 服务器管理 重新填写 Token 后重试', '#E5484D');
  }
  if (text.indexOf('超时') >= 0 || text.indexOf('timeout') >= 0 || text.indexOf('timed out') >= 0) {
    return guide('network', '网络超时', '检查网络与服务器连通性，稍后重试', '#D98A2B');
  }
  if (text.indexOf('无法连接') >= 0 || text.indexOf('network') >= 0 || text.indexOf('econn') >= 0 ||
    text.indexOf('网络') >= 0 || text.indexOf('断开') >= 0) {
    return guide('network', '网络断开', '恢复网络后会自动继续；也可点「只重试失败项」', '#D98A2B');
  }
  if (text.indexOf('不存在') >= 0 || text.indexOf('not found') >= 0 || text.indexOf('not exist') >= 0) {
    return guide('sourceMissing', '源不存在', '确认源路径是否改名或已删除，编辑任务后重试', '#7A5AF8');
  }
  if (text.indexOf('403') >= 0 || text.indexOf('权限') >= 0 || text.indexOf('permission') >= 0 ||
    text.indexOf('denied') >= 0) {
    return guide('permission', '目标无权限', '检查目标目录的写入权限或 Token 对应账号的权限', '#E5484D');
  }
  if (text.indexOf('429') >= 0 || text.indexOf('busy') >= 0 || text.indexOf('限流') >= 0 ||
    text.indexOf('too many') >= 0) {
    return guide('busy', '服务器忙 / 限流', '稍等片刻再重试（并发由 OpenList 服务器端设置决定）', '#D98A2B');
  }
  return guide('other', '其他', '查看失败原因原文与原始日志，确认后重试', '#8A8F98');
}

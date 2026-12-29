// 操作日志导出：把本机执行记录整理成纯文本，永远不含 Token / 凭据。
import { RunRecord, CardRefreshDiag } from './Models';
import { formatDuration, formatTime } from './Format';

export const EXPORT_HEADER: string = 'Moli List · 操作日志导出';

function pad2(n: number): string {
  return n < 10 ? '0' + n : '' + n;
}

function stamp(ms: number): string {
  if (ms <= 0) return '--';
  const d = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}

/** 把任何疑似密钥串从导出的文本里抹掉（防御性，记录里本来就不存 Token）。 */
export function redactSecrets(text: string, secrets: string[]): string {
  let out = text;
  for (const secret of secrets) {
    if (secret !== undefined && secret.length >= 4) {
      out = out.split(secret).join('***');
    }
  }
  return out;
}

// 第十四轮：失败原因分类文案（与卡片一致：连不上 / 登录失效 / 无任务）。
export function cardRefreshReasonText(reason: string): string {
  if (reason === 'network') return '连不上';
  if (reason === 'auth') return '登录失效';
  if (reason === 'no_task') return '无任务';
  if (reason === 'unknown') return '未知原因';
  return '';
}

// 第十四轮：最近一次桌面卡片手动刷新的诊断行（只含时间与结果，不含 token / 服务器地址）。
export function cardRefreshDiagLine(diag: CardRefreshDiag | null): string {
  if (diag === null) return '最近一次桌面卡片手动刷新：暂无记录';
  const when = stamp(diag.at);
  if (diag.result === 'success') return `最近一次桌面卡片手动刷新：${when} 成功，更新 ${diag.count} 条`;
  const label = cardRefreshReasonText(diag.reason);
  return label.length > 0
    ? `最近一次桌面卡片手动刷新：${when} 失败（${label}）`
    : `最近一次桌面卡片手动刷新：${when} 失败`;
}

export function buildOperationLog(records: RunRecord[], appVersion: string,
  cardDiag: CardRefreshDiag | null = null): string {
  const lines: string[] = [];
  lines.push(EXPORT_HEADER);
  lines.push(`版本：${appVersion}`);
  lines.push(`导出时间：${stamp(Date.now())}`);
  lines.push('说明：本日志只包含本机执行摘要与明细，不含 Token、Cookie 等凭据。');
  lines.push(cardRefreshDiagLine(cardDiag));
  lines.push('');
  if (records.length === 0) {
    lines.push('（没有执行记录）');
    return lines.join('\n');
  }
  lines.push(`共 ${records.length} 条执行记录（新的在前）：`);
  for (const record of records) {
    lines.push(`- [${stamp(record.startedAt)}] 「${record.taskName}」 结果=${record.result} 总数=${record.total} 成功=${record.synced} 跳过=${record.skipped} 失败=${record.failed} 删除=${record.deleted} 用时=${formatDuration(record.durationMs)}`);
    for (const log of record.logs.slice(-200)) {
      lines.push(`    ${formatTime(log.time)} [${log.level}] ${log.text}`);
    }
  }
  return lines.join('\n');
}

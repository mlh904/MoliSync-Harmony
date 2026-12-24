// 第十二轮：运行前的防重复确认弹窗（任务列表的「运行」与桌面卡片运行按钮共用）。
// 服务器已有进行中复制任务时：默认只看进度（只读，不打断服务器复制）；
// 只有用户明确点「仍要续跑补提交」才会走 enqueue → 扫描比对 → 一次性补下发。
import { ServerInProgressProbe } from '../sync/ServerProgress';

export function confirmServerInProgress(taskName: string, probe: ServerInProgressProbe,
  onViewProgress: () => void, onContinue: () => void): void {
  AlertDialog.show({
    title: '服务器已有进行中任务',
    message: `「${taskName}」在 OpenList 服务器上还有 ${probe.unfinished} 个未完成的复制任务（${probe.percent}%${probe.currentFile.length > 0 ? ' · ' + probe.currentFile : ''}）。\n\n查看进度是只读的，不会打断服务器复制。默认只看进度，不重复提交；重复提交可能造成重复或冲突。`,
    autoCancel: true,
    primaryButton: { value: '只看进度', action: () => { onViewProgress(); } },
    secondaryButton: { value: '仍要续跑补提交', action: () => { onContinue(); } }
  });
}

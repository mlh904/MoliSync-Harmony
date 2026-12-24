// Small pure helpers shared by the UI components.
import { SyncTask, RunSnapshot } from '../model/Models';

// Task card state machine. `running`/`paused`/`stopping` come from the live runtime
// snapshot (single source of truth); the rest is persisted on the task itself so the
// card, record list and detail page agree after an app restart.
// 第十二轮：serverActive = 服务器对账结果（该任务在 OpenList 上还有进行中的复制任务）。
// 状态以服务器为准：服务器还在跑就显示「执行中」（哪怕本地上次结果是「已停止」）。
export function taskStatusKey(task: SyncTask, running: boolean, queued: boolean,
  paused: boolean = false, stopping: boolean = false, serverActive: boolean = false): string {
  if (running && stopping) return 'stopping';
  if (running && paused) return 'paused';
  if (running) return 'running';
  if (queued) return 'queued';
  if (serverActive) return 'server';
  if (!task.enabled) return 'disabled';
  if (task.lastRunResult === 'failed') return 'failed';
  if (task.lastRunResult === 'stopped') return 'stopped';
  return 'idle';
}

export function taskStatusLabel(task: SyncTask, running: boolean, queued: boolean,
  paused: boolean = false, stopping: boolean = false, serverActive: boolean = false): string {
  const key = taskStatusKey(task, running, queued, paused, stopping, serverActive);
  if (key === 'stopping') return '停止中…';
  if (key === 'paused') return '已暂停';
  if (key === 'running') return '执行中';
  if (key === 'server') return '执行中';
  if (key === 'queued') return '排队中';
  if (key === 'disabled') return '已停用';
  if (key === 'failed') return '上次失败';
  if (key === 'stopped') return '上次已停止';
  return '空闲';
}

export function taskStatusColor(key: string): string {
  if (key === 'stopping') return '#E5484D';
  if (key === 'paused') return '#D98A2B';
  if (key === 'running' || key === 'server') return '#3E7BFA';
  if (key === 'queued') return '#7A5AF8';
  if (key === 'failed') return '#E5484D';
  if (key === 'stopped') return '#D98A2B';
  if (key === 'disabled') return '#8A8F98';
  return '#2EA44F';
}

// 第十二轮：任务卡主按钮 —— 本机在跑或服务器有进行中任务 → 「查看进度」（直达详情）；
// 无进行中时主按钮才是「运行」。
export function taskPrimaryAction(running: boolean, serverActive: boolean): string {
  return running || serverActive ? 'progress' : 'run';
}

export function resultLabel(result: string): string {
  if (result === 'success') return '成功';
  if (result === 'failed') return '有失败';
  if (result === 'stopped') return '已停止';
  return '未完成';
}

export function resultColor(result: string): string {
  if (result === 'success') return '#2EA44F';
  if (result === 'failed') return '#E5484D';
  if (result === 'stopped') return '#D98A2B';
  return '#8A8F98';
}

export function itemStatusLabel(status: string): string {
  if (status === 'waiting') return '等待';
  if (status === 'copying') return '同步中';
  if (status === 'synced') return '完成';
  if (status === 'skipped') return '跳过';
  if (status === 'failed') return '失败';
  if (status === 'canceled') return '已取消';
  return status;
}

export function itemStatusColor(status: string): string {
  if (status === 'waiting') return '#8A8F98';
  if (status === 'copying') return '#3E7BFA';
  if (status === 'synced') return '#2EA44F';
  if (status === 'skipped') return '#7A5AF8';
  if (status === 'failed') return '#E5484D';
  return '#D98A2B';
}

export function phaseLabel(snap: RunSnapshot): string {
  // 第七轮：从服务器 undone/done 任务列表重建的监控快照（App 只是监控/遥控器）。
  if (snap.serverDriven) {
    if (snap.serverMissing) return '服务器无此任务（按任务 ID 与源/目标路径都没找到）';
    if (snap.phase === 'copying') return '服务器端同步中（App 仅监控，关掉 App 也会继续）';
    if (snap.phase === 'waiting') return '服务器端排队等待（App 仅监控）';
    if (snap.phase === 'finished') {
      if (snap.result === 'failed') return '服务器端已结束：有失败任务';
      if (snap.result === 'stopped') return '服务器端任务已取消';
      return '服务器端已完成';
    }
    return '服务器端任务进度';
  }
  if (snap.stopRequested && snap.active) return '正在停止（取消未完成的服务器端复制任务）…';
  if (snap.paused && snap.pauseState === 'pausing') return '正在暂停（取消未完成的服务器端复制任务）…';
  if (snap.paused && snap.pauseState === 'paused') return '已暂停（点「继续」重新刷新目录并续跑）';
  if (snap.phase === 'refreshing') {
    return `正在刷新${snap.scanSide.length > 0 ? snap.scanSide : ''}目录（绕过缓存）· 已发现 ${snap.scannedFiles} 个文件 / ${snap.scannedDirs} 个目录`;
  }
  if (snap.phase === 'scanning') return `正在扫描${snap.scanSide}目录 · 已发现 ${snap.scannedFiles} 个文件 / ${snap.scannedDirs} 个目录`;
  if (snap.phase === 'comparing') return '扫描完成，正在比对差异…';
  if (snap.phase === 'dispatching') return `正在把全部待复制文件一次性下发给 OpenList（${snap.dispatchDone + snap.dispatchFailed} / ${snap.dispatchTotal}）…`;
  if (snap.phase === 'copying') return '已全部下发 · 正在监控服务器端复制进度（可关掉 App，服务器自己排队传完）';
  if (snap.phase === 'retrying') return '正在自动重试失败项…';
  if (snap.phase === 'paused') return snap.pausedMessage.length > 0 ? snap.pausedMessage : '网络异常，等待恢复…';
  if (snap.phase === 'error') return `运行出错：${snap.error}`;
  if (snap.phase === 'finished') {
    if (snap.result === 'success') return '同步完成';
    if (snap.result === 'stopped') return '已手动停止';
    if (snap.result === 'failed') return '同步结束，有失败项';
    return '已结束';
  }
  if (snap.phase === 'idle') return '准备中…';
  return snap.phase;
}

export function shortTime(raw: string): string {
  if (raw.length === 0) return '';
  return raw.replace('T', ' ').slice(0, 16);
}

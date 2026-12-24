// OpenList / AList compatible data types and error categories.

export interface FsEntry {
  name: string;
  size: number;
  isDir: boolean;
  modified: string;
  created: string;
  provider: string;
}

export interface FsListResult {
  entries: FsEntry[];
  total: number;
  write: boolean;
  provider: string;
}

export interface TaskInfo {
  id: string;
  name: string;
  state: string;      // pending | running | succeeded | canceling | canceled | errored
  status: string;
  progress: number;   // 0..100
  totalBytes: number;
  error: string;
  startTime: string;  // 第七轮：服务器任务开始时间（RFC3339 原文，重开估算已用时间用；空 = 未知）
}

// kind: auth | network | timeout | parse | api | http
export class OpenListFailure extends Error {
  kind: string;
  code: number;

  constructor(kind: string, code: number, message: string) {
    super(message);
    this.kind = kind;
    this.code = code;
  }
}

export function isNetworkFailure(failure: OpenListFailure): boolean {
  return failure.kind === 'network' || failure.kind === 'timeout';
}

export function isNotFoundFailure(failure: OpenListFailure): boolean {
  if (failure.code === 404) return true;
  const message = failure.message.toLowerCase();
  return message.includes('not found') || message.includes('not exist') || message.includes('no such') ||
    message.includes('object not found') || message.includes('不存在');
}

export function isExistsFailure(failure: OpenListFailure): boolean {
  const message = failure.message.toLowerCase();
  return message.includes('exist') || message.includes('已存在') || message.includes('same name');
}

export function failureText(error: Object): string {
  const failure = error as OpenListFailure;
  if (failure instanceof OpenListFailure) return failure.message;
  if (error instanceof Error) return (error as Error).message;
  return `${error}`;
}

// The OpenList copy task `status` field is a free-form English sentence while the task
// runs ("getting src object", "getting src object link", "uploading", ...). The file
// detail row must show readable Chinese; the raw string stays in the log lines.
export function describeTaskStatus(status: string): string {
  const s = status.trim();
  const lower = s.toLowerCase();
  if (lower.length === 0) return '处理中';
  if (lower === 'getting src object') return '获取源文件信息';
  if (lower === 'getting src object link') return '获取源文件链接';
  if (lower === 'uploading' || lower === 'uploading...' || lower === 'downloading') return '传输中';
  if (lower.indexOf('src object is dir, listing') === 0) return '源是目录，正在列出文件';
  if (lower.indexOf('src object is dir, added') === 0) return '源是目录，已创建子任务';
  if (lower === 'pending' || lower === 'waiting' || lower === 'waiting_retry') return '排队中';
  if (lower === 'canceling' || lower === 'cancelling') return '正在取消';
  if (lower === 'retrying') return '正在重试';
  return `处理中（${s}）`;
}

// OpenList ships two task-state shapes depending on version:
//   - OpenList v4 / tache (Go enum -> JSON number): 0 pending, 1 running, 2 succeeded,
//     3 canceling, 4 canceled, 5 errored (will be retried), 6 failing, 7 failed,
//     8 waiting_retry, 9 before_retry.
//   - older AList (JSON string): pending / running / succeeded / canceling / canceled / errored.
// Normalise both to one small vocabulary the engine understands.
export function normalizeTaskState(raw: string): string {
  const s = raw.trim().toLowerCase();
  if (s === 'pending' || s === '0' || s === 'waiting_retry' || s === 'waitingretry' ||
    s === 'before_retry' || s === 'beforetry' || s === '8' || s === '9') return 'pending';
  if (s === 'running' || s === '1') return 'running';
  if (s === 'succeeded' || s === 'finished' || s === 'success' || s === '2') return 'succeeded';
  if (s === 'canceling' || s === 'cancelling' || s === '3') return 'canceling';
  if (s === 'canceled' || s === 'cancelled' || s === '4') return 'canceled';
  if (s === 'errored' || s === 'error' || s === '5' || s === 'failing' || s === '6' ||
    s === 'failed' || s === '7') return 'errored';
  return s;
}

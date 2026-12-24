import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util, url } from '@kit.ArkTS';
import { JsonNode } from '../data/JsonNode';
import { FsEntry, FsListResult, TaskInfo, OpenListFailure, isNotFoundFailure, normalizeTaskState } from './OpenListTypes';

interface FsListRequest {
  path: string;
  password: string;
  page: number;
  per_page: number;
  refresh: boolean;
}

interface PathRequest {
  path: string;
}

interface CopyRequest {
  src_dir: string;
  dst_dir: string;
  names: string[];
  overwrite: boolean;
  skip_existing: boolean;
  merge: boolean;
}

interface RemoveRequest {
  dir: string;
  names: string[];
}

interface HttpReply {
  status: number;
  text: string;
}

// Adds the default scheme when the user typed only "host:port". The caller writes the
// normalized value back into the editable field, so the user can still change http/https.
export function normalizeBaseAddress(input: string): string {
  let value = input.trim();
  if (value.length === 0) return '';
  const lower = value.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    value = 'http://' + value;
  }
  while (value.endsWith('/')) value = value.substring(0, value.length - 1);
  return value;
}

export function validateBaseAddress(address: string): string {
  const normalized = normalizeBaseAddress(address);
  if (normalized.length === 0) return '请填写服务器地址';
  let parsed: url.URL;
  try {
    parsed = new url.URL(normalized);
  } catch (_) {
    return '地址格式无效，请填写 IP:端口 或完整的 http(s) 地址';
  }
  if ((parsed.protocol !== 'http:' && parsed.protocol !== 'https:') || parsed.hostname.length === 0) {
    return '地址格式无效，请填写 IP:端口 或完整的 http(s) 地址';
  }
  if (parsed.username.length > 0 || parsed.password.length > 0 || parsed.search.length > 0 || parsed.hash.length > 0) {
    return '地址不能包含账号、密码、查询参数或锚点';
  }
  return '';
}

export function parseFsEntry(node: JsonNode): FsEntry {
  const entry: FsEntry = {
    name: node.get('name').text(''),
    size: node.get('size').number(0),
    isDir: node.get('is_dir').bool(false),
    modified: node.get('modified').text(''),
    created: node.get('created').text(''),
    provider: node.get('provider').text('')
  };
  return entry;
}

export function parseFsList(data: JsonNode): FsListResult {
  const content = data.get('content');
  let entries: FsEntry[] = [];
  if (content.isArray()) entries = content.list().map((item: JsonNode): FsEntry => parseFsEntry(item));
  const result: FsListResult = {
    entries: entries,
    total: data.get('total').number(entries.length),
    write: data.get('write').bool(true),
    provider: data.get('provider').text('')
  };
  return result;
}

export function parseTaskInfo(node: JsonNode): TaskInfo {
  const status = node.get('status').text('');
  let progress = node.get('progress').number(-1);
  if (progress < 0) {
    const cleaned = status.replace('%', '').trim();
    const parsed = Number(cleaned);
    progress = Number.isFinite(parsed) ? parsed : 0;
  }
  const info: TaskInfo = {
    id: node.get('id').text(''),
    name: node.get('name').text(''),
    state: normalizeTaskState(node.get('state').text('')),
    status: status,
    progress: progress,
    totalBytes: node.get('total_bytes').number(0),
    error: node.get('error').text(''),
    startTime: node.get('start_time').text('')
  };
  return info;
}

function parseCopyTasks(data: JsonNode): TaskInfo[] {
  if (data.isArray()) {
    return data.list().map((item: JsonNode): TaskInfo => parseTaskInfo(item)).filter((t: TaskInfo): boolean => t.id.length > 0);
  }
  if (data.isObject()) {
    const tasks = data.get('tasks');
    if (tasks.isArray()) {
      return tasks.list().map((item: JsonNode): TaskInfo => parseTaskInfo(item)).filter((t: TaskInfo): boolean => t.id.length > 0);
    }
    const single = data.get('task');
    if (single.isObject()) {
      const one = parseTaskInfo(single);
      if (one.id.length > 0) return [one];
    }
    if (data.get('id').text('').length > 0) return [parseTaskInfo(data)];
  }
  return [];
}

export class OpenListClient {
  private base: string;
  private token: string;
  private taskPrefix: string = '/api/task/copy';
  private taskPrefixResolved: boolean = false;
  private connectTimeoutMs: number;
  private readTimeoutMs: number;

  // Round 13: optional shorter timeouts for the desktop card process
  // (FormExtensionAbility lives ~10s per callback → 3s connect / 4s read).
  constructor(baseAddress: string, token: string,
    connectTimeoutMs: number = 12000, readTimeoutMs: number = 30000) {
    this.base = normalizeBaseAddress(baseAddress);
    this.token = token;
    this.connectTimeoutMs = connectTimeoutMs;
    this.readTimeoutMs = readTimeoutMs;
  }

  get baseAddress(): string { return this.base; }

  private async send(method: string, path: string, body: string): Promise<HttpReply> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Content-Type': 'application/json',
        'Authorization': this.token
      };
      const options: http.HttpRequestOptions = {
        method: method === 'GET' ? http.RequestMethod.GET : http.RequestMethod.POST,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: this.connectTimeoutMs,
        readTimeout: this.readTimeoutMs,
        usingCache: false
      };
      if (body.length > 0) options.extraData = body;
      const response = await client.request(this.base + path, options);
      const reply: HttpReply = {
        status: response.responseCode as number,
        text: typeof response.result === 'string' ? response.result as string : ''
      };
      return reply;
    } catch (error) {
      const failure = error as BusinessError;
      const message = failure.message ? failure.message : '网络请求失败';
      const lower = message.toLowerCase();
      if (failure.code === 2300028 || lower.includes('timeout') || lower.includes('timed out') || message.includes('超时')) {
        throw new OpenListFailure('timeout', 0, `请求超时：${message}`);
      }
      throw new OpenListFailure('network', 0, `无法连接服务器：${message}`);
    } finally {
      client.destroy();
    }
  }

  // Returns the envelope's "data" node. Never logs the token or request URL.
  private async call(method: string, path: string, body: string = ''): Promise<JsonNode> {
    const reply = await this.send(method, path, body);
    if (reply.status === 401) throw new OpenListFailure('auth', 401, 'Token 密钥无效或已过期 (401)');
    if (reply.status < 200 || reply.status >= 300) {
      throw new OpenListFailure('http', reply.status, `服务器返回 HTTP ${reply.status}`);
    }
    let root: JsonNode;
    try {
      root = JsonNode.parse(reply.text);
    } catch (_) {
      throw new OpenListFailure('parse', 0, '返回内容不是有效 JSON，请确认地址指向 OpenList 服务');
    }
    if (!root.isObject()) {
      throw new OpenListFailure('parse', 0, '返回内容不是 OpenList JSON 对象，请确认服务地址');
    }
    const code = root.get('code').number(200);
    if (code === 200) return root.get('data');
    let message = root.get('message').text('');
    if (message.length === 0) message = root.get('msg').text('');
    if (message.length === 0) message = `接口返回 code ${code}`;
    if (code === 401) throw new OpenListFailure('auth', 401, `Token 密钥无效或已过期：${message}`);
    if (code === 403) throw new OpenListFailure('api', 403, `没有权限：${message}`);
    throw new OpenListFailure('api', code, message);
  }

  // `refresh` maps to OpenList's /api/fs/list `refresh` flag: true forces the server to
  // bypass its directory cache and re-read the storage. The app also sends no-cache HTTP
  // headers; combining both is what "强制刷新" means here.
  async listDir(path: string, page: number = 1, perPage: number = 200, refresh: boolean = false): Promise<FsListResult> {
    const payload: FsListRequest = {
      path: path, password: '', page: page, per_page: perPage, refresh: refresh
    };
    const data = await this.call('POST', '/api/fs/list', JSON.stringify(payload));
    return parseFsList(data);
  }

  async getInfo(path: string): Promise<FsEntry> {
    const payload: PathRequest = { path: path };
    const data = await this.call('POST', '/api/fs/get', JSON.stringify(payload));
    return parseFsEntry(data);
  }

  async mkdir(path: string): Promise<void> {
    const payload: PathRequest = { path: path };
    await this.call('POST', '/api/fs/mkdir', JSON.stringify(payload));
  }

  async copy(srcDir: string, dstDir: string, names: string[], overwrite: boolean): Promise<TaskInfo[]> {
    const payload: CopyRequest = {
      src_dir: srcDir, dst_dir: dstDir, names: names,
      overwrite: overwrite, skip_existing: false, merge: false
    };
    const data = await this.call('POST', '/api/fs/copy', JSON.stringify(payload));
    return parseCopyTasks(data);
  }

  async remove(dir: string, names: string[]): Promise<void> {
    const payload: RemoveRequest = { dir: dir, names: names };
    await this.call('POST', '/api/fs/remove', JSON.stringify(payload));
  }

  // /api/task/copy/* is the current OpenList route; older builds expose /api/admin/task/copy/*.
  private async taskCall(method: string, action: string, query: string, body: string = ''): Promise<JsonNode> {
    if (!this.taskPrefixResolved) {
      try {
        const data = await this.call(method, `/api/task/copy/${action}${query}`, body);
        this.taskPrefixResolved = true;
        return data;
      } catch (error) {
        const failure = error as OpenListFailure;
        if (failure instanceof OpenListFailure && (failure.code === 404 || isNotFoundFailure(failure))) {
          this.taskPrefix = '/api/admin/task/copy';
          this.taskPrefixResolved = true;
          return await this.call(method, `${this.taskPrefix}/${action}${query}`, body);
        }
        throw failure;
      }
    }
    return await this.call(method, `${this.taskPrefix}/${action}${query}`, body);
  }

  // undone / done 接口的 data 在不同版本里可能是：裸数组、{list:[...]}、{tasks:[...]}、null。
  async listTasks(action: string): Promise<TaskInfo[]> {
    const data = await this.taskCall('GET', action, '');
    if (data.isArray()) {
      return data.list().map((item: JsonNode): TaskInfo => parseTaskInfo(item)).filter((t: TaskInfo): boolean => t.id.length > 0);
    }
    const viaList = data.get('list');
    if (viaList.isArray()) {
      return viaList.list().map((item: JsonNode): TaskInfo => parseTaskInfo(item)).filter((t: TaskInfo): boolean => t.id.length > 0);
    }
    const viaTasks = data.get('tasks');
    if (viaTasks.isArray()) {
      return viaTasks.list().map((item: JsonNode): TaskInfo => parseTaskInfo(item)).filter((t: TaskInfo): boolean => t.id.length > 0);
    }
    return [];
  }

  async taskInfo(tid: string): Promise<TaskInfo | null> {
    const data = await this.taskCall('POST', 'info', `?tid=${encodeURIComponent(tid)}`);
    if (data.isArray()) {
      const items = data.list();
      return items.length > 0 ? parseTaskInfo(items[0]) : null;
    }
    if (data.isObject()) return parseTaskInfo(data);
    return null;
  }

  // Official route: POST /api/task/copy/cancel?tid=<id> (older builds: /api/admin/task/copy/cancel).
  // The response is `{code, message, data:null}` on success; some builds put the cancelled
  // task id in `data` (string/array/object), some return `data:null`. We never assume a shape:
  // anything 2xx / code 200 counts as accepted. A "task not found" means the task already
  // finished and was swept away, which is also fine for the caller (nothing left to cancel).
  async cancelTask(tid: string): Promise<void> {
    try {
      await this.taskCall('POST', 'cancel', `?tid=${encodeURIComponent(tid)}`);
    } catch (error) {
      const failure = error as OpenListFailure;
      if (failure instanceof OpenListFailure && isNotFoundFailure(failure)) return;
      throw failure;
    }
  }

  async retryTask(tid: string): Promise<void> {
    await this.taskCall('POST', 'retry', `?tid=${encodeURIComponent(tid)}`);
  }

  async cancelTasks(ids: string[]): Promise<void> {
    await this.taskCall('POST', 'cancel_some', '', JSON.stringify(ids));
  }

  async testConnection(): Promise<FsListResult> {
    return await this.listDir('/', 1, 1);
  }
}

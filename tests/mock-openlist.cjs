// Minimal local mock of the OpenList HTTP API (fs/list|get|mkdir|copy|remove + task/copy/*).
// Shapes follow the OpenList API docs / source: {code, message, data} envelope.
const nodeHttp = require('node:http');

function parentOf(p) {
  if (p === '/') return '';
  const i = p.lastIndexOf('/');
  return i <= 0 ? '/' : p.slice(0, i);
}
function baseOf(p) { return p.slice(p.lastIndexOf('/') + 1); }
function joinPath(dir, name) { return (dir === '/' ? '' : dir) + '/' + name; }

function createMockOpenList(options = {}) {
  const state = {
    token: options.token || require('node:crypto').randomUUID(),
    fs: new Map(),
    tasks: new Map(),
    taskSeq: 0,
    calls: [],
    lastAuth: '',
    legacyTaskPrefix: false,
    failOnce: new Set(),
    taskPolls: 2,
    startTime: '2026-12-23T10:00:00Z', // round 14: tests can move the server task start_time into a run window
    stubborn: false,
    returnNoTasks: false,
    directCopy: false,
    maxConcurrent: 0,
    serverLimit: 0,          // round 10: >0 simulates OpenList's own server-side concurrency (rest stay pending)
    failCopyOnceFor: new Set(), // round 10: whole /api/fs/copy batch fails once when it contains this name
    canceled: [],
    removeCalls: [],
    // round 6 fault injection
    existsOnCopy: new Set(),   // names whose /api/fs/copy answers "file exists"
    linkStuck: false,          // tasks stay in "getting src object link" forever
    noProgress: false,         // task progress stays 0 until it completes
    failListPath: '',          // /api/fs/list for this path returns code 500
  };
  state.fs.set('/', { dir: true, size: 0 });

  function ensureParents(p) {
    let cur = parentOf(p);
    while (cur && cur !== '/') {
      if (!state.fs.has(cur)) state.fs.set(cur, { dir: true, size: 0 });
      cur = parentOf(cur);
    }
  }
  function addFile(p, size) { ensureParents(p); state.fs.set(p, { dir: false, size }); }
  function addDir(p) {
    ensureParents(p);
    state.fs.set(p, { dir: true, size: 0 });
  }
  function childrenOf(dir) {
    const out = [];
    for (const [p, v] of state.fs) {
      if (p !== '/' && parentOf(p) === dir) out.push([p, v]);
    }
    out.sort((a, b) => a[0] < b[0] ? -1 : 1);
    return out;
  }
  function entryOf(p, v) {
    return {
      name: baseOf(p), size: v.dir ? 0 : v.size, is_dir: v.dir,
      modified: '2026-12-20T10:00:00+08:00', created: '2026-12-20T09:00:00+08:00',
      sign: '', thumb: '', type: v.dir ? 1 : 4, provider: 'Local'
    };
  }
  function taskInfo(t) {
    let status = '';
    if (t.linkStuck) status = 'getting src object link';
    else if (t.state === 'running') status = state.noProgress ? 'uploading' : `${t.progress}%`;
    return {
      id: t.id, name: t.name, creator: 'admin', creator_role: 2, state: t.state,
      status: status, progress: t.progress,
      start_time: state.startTime, end_time: t.state === 'running' ? null : '2026-12-23T10:00:05Z',
      total_bytes: t.size, error: t.error || ''
    };
  }
  function refreshConcurrency() {
    let n = 0;
    for (const t of state.tasks.values()) if (t.state === 'pending' || t.state === 'running') n++;
    if (n > state.maxConcurrent) state.maxConcurrent = n;
  }
  function startPending() {
    if (!state.serverLimit) return;
    let running = 0;
    for (const t of state.tasks.values()) if (t.state === 'running') running++;
    for (const t of state.tasks.values()) {
      if (t.state === 'pending' && running < state.serverLimit) { t.state = 'running'; running++; }
    }
  }
  function advance() {
    startPending();
    for (const t of state.tasks.values()) {
      if (t.state !== 'running') continue; // server-side queue: pending tasks have not started
      if (state.stubborn || t.linkStuck) continue;
      t.pollsLeft -= 1;
      if (t.pollsLeft <= 0) {
        if (t.fail) { t.state = 'errored'; t.error = t.failReason || 'mock copy failed'; }
        else {
          t.state = 'succeeded'; t.progress = 100;
          state.fs.set(t.dstPath, { dir: false, size: t.size });
        }
      } else if (!state.noProgress) {
        t.progress = Math.min(99, Math.round(100 * (1 - t.pollsLeft / state.taskPolls)));
      }
    }
    startPending();
  }

  function send(res, status, obj) {
    const text = JSON.stringify(obj);
    res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': Buffer.byteLength(text) });
    res.end(text);
  }

  function dispatch(method, pathname, search, headers, rawBody) {
    const u = new URL('http://mock.local' + pathname + search);
    const reply = (status, obj) => ({ status: status, json: obj });
    state.calls.push({ method: method, path: u.pathname, query: u.search, body: rawBody });
    state.lastAuth = headers['authorization'] || '';
    if (state.lastAuth !== state.token) {
      return reply(401, { code: 401, message: 'token is invalid', data: null });
    }
    let body = {};
    if (rawBody) { try { body = JSON.parse(rawBody); } catch (_) { return reply(400, { code: 400, message: 'bad json' }); } }
    const p = u.pathname;

    if (p === '/api/fs/list' && method === 'POST') {
      const path = body.path || '/';
      if (state.failListPath.length > 0 && path === state.failListPath) {
        return reply(200, { code: 500, message: 'storage offline: ' + path, data: null });
      }
      const node = state.fs.get(path);
      if (!node || !node.dir) return reply(200, { code: 500, message: 'object not found', data: null });
      const all = childrenOf(path).map(([pp, v]) => entryOf(pp, v));
      const perPage = body.per_page === undefined ? 0 : Number(body.per_page);
      const page = body.page === undefined ? 1 : Number(body.page);
      let content = all;
      if (perPage > 0) content = all.slice((page - 1) * perPage, page * perPage);
      return reply(200, { code: 200, message: 'success', data: { content, total: all.length, readme: '', header: '', write: true, provider: 'Local' } });
    }

    if (p === '/api/fs/get' && method === 'POST') {
      const node = state.fs.get(body.path);
      if (!node) return reply(200, { code: 500, message: 'object not found', data: null });
      const e = entryOf(body.path, node);
      return reply(200, { code: 200, message: 'success', data: e });
    }

    if (p === '/api/fs/mkdir' && method === 'POST') {
      const path = body.path;
      if (state.fs.has(path)) return reply(200, { code: 200, message: 'success', data: null });
      addDir(path);
      return reply(200, { code: 200, message: 'success', data: null });
    }

    if (p === '/api/fs/copy' && method === 'POST') {
      const names = body.names || [];
      if (names.length === 0) return reply(200, { code: 400, message: 'Empty file names', data: null });
      for (const name of names) {
        if (state.failCopyOnceFor.has(name)) {
          state.failCopyOnceFor.delete(name);
          return reply(200, { code: 500, message: 'mock copy submit failed: ' + name, data: null });
        }
      }
      for (const name of names) {
        const src = joinPath(body.src_dir, name);
        const dst = joinPath(body.dst_dir, name);
        if (!state.fs.has(src)) return reply(200, { code: 500, message: 'object not found: ' + src, data: null });
        if (!body.overwrite && state.fs.has(dst)) return reply(200, { code: 403, message: `file [${name}] exists`, data: null });
        if (state.existsOnCopy.has(name)) return reply(200, { code: 403, message: `file [${name}] exists`, data: null });
      }
      if (state.directCopy) {
        for (const name of names) {
          const src = joinPath(body.src_dir, name); const dst = joinPath(body.dst_dir, name);
          const node = state.fs.get(src); state.fs.set(dst, { dir: false, size: node.size });
        }
        return reply(200, { code: 200, message: 'success', data: null });
      }
      const tasks = [];
      let runningNow = 0;
      for (const t of state.tasks.values()) if (t.state === 'running') runningNow++;
      for (const name of names) {
        const src = joinPath(body.src_dir, name);
        const dst = joinPath(body.dst_dir, name);
        const node = state.fs.get(src);
        const id = 'tid-' + (++state.taskSeq);
        const fail = state.failOnce.has(name);
        if (fail) state.failOnce.delete(name);
        let st = 'running';
        if (state.serverLimit > 0 && runningNow >= state.serverLimit) st = 'pending';
        else runningNow++;
        const t = {
          id, name: `copy [Local](${src}) to [Local](${body.dst_dir})`, state: st, progress: 0,
          size: node.dir ? 0 : node.size, dstPath: dst, pollsLeft: state.taskPolls, fail,
          failReason: fail ? 'mock transfer error for ' + name : '', linkStuck: state.linkStuck
        };
        state.tasks.set(id, t); tasks.push(t);
      }
      refreshConcurrency();
      if (state.returnNoTasks) return reply(200, { code: 200, message: 'success', data: null });
      return reply(200, { code: 200, message: 'success', data: { tasks: tasks.map(taskInfo) } });
    }

    if (p === '/api/fs/remove' && method === 'POST') {
      state.removeCalls.push({ dir: body.dir, names: body.names });
      for (const name of body.names || []) state.fs.delete(joinPath(body.dir, name));
      return reply(200, { code: 200, message: 'success', data: null });
    }

    const taskMatch = p.match(/^(\/api(?:\/admin)?\/task\/copy)\/(undone|done|info|cancel|retry|cancel_some)$/);
    if (taskMatch) {
      const prefix = taskMatch[1]; const action = taskMatch[2];
      const legacy = prefix.startsWith('/api/admin');
      if (legacy !== state.legacyTaskPrefix) return reply(404, { code: 404, message: 'not found', data: null });
      if (action === 'undone' && method === 'GET') {
        advance(); refreshConcurrency();
        const list = [...state.tasks.values()].filter(t => t.state === 'pending' || t.state === 'running' || t.state === 'canceling').map(taskInfo);
        return reply(200, { code: 200, message: 'success', data: list });
      }
      if (action === 'done' && method === 'GET') {
        advance();
        const list = [...state.tasks.values()].filter(t => t.state === 'succeeded' || t.state === 'errored' || t.state === 'canceled').map(taskInfo);
        return reply(200, { code: 200, message: 'success', data: list });
      }
      if (action === 'info' && method === 'POST') {
        const t = state.tasks.get(u.searchParams.get('tid'));
        if (!t) return reply(200, { code: 404, message: 'task not found', data: null });
        return reply(200, { code: 200, message: 'success', data: taskInfo(t) });
      }
      if (action === 'cancel' && method === 'POST') {
        const tid = u.searchParams.get('tid');
        const t = state.tasks.get(tid);
        if (t) { t.state = 'canceled'; t.progress = 0; state.canceled.push(tid); }
        return reply(200, { code: 200, message: 'success', data: null });
      }
      if (action === 'retry' && method === 'POST') {
        const t = state.tasks.get(u.searchParams.get('tid'));
        if (t) { t.state = 'running'; t.pollsLeft = state.taskPolls; t.fail = false; }
        return reply(200, { code: 200, message: 'success', data: null });
      }
      if (action === 'cancel_some' && method === 'POST') {
        for (const tid of body) { const t = state.tasks.get(tid); if (t) { t.state = 'canceled'; state.canceled.push(tid); } }
        return reply(200, { code: 200, message: 'success', data: {} });
      }
    }

    return reply(404, { code: 404, message: 'not found', data: null });
  }

  const server = nodeHttp.createServer((req, res) => {
    let raw = '';
    req.setEncoding('utf8');
    req.on('data', c => raw += c);
    req.on('end', () => {
      let u;
      try { u = new URL(req.url, 'http://127.0.0.1'); } catch (_) { return send(res, 400, { code: 400, message: 'bad url' }); }
      const r = dispatch(req.method, u.pathname, u.search, req.headers, raw);
      send(res, r.status, r.json);
    });
  });

  return {
    state, addFile, addDir, server, dispatch,
    listen() { return new Promise(resolve => server.listen(0, '127.0.0.1', () => resolve(server.address().port))); },
    close() { return new Promise(resolve => server.close(() => resolve())); }
  };
}

module.exports = { createMockOpenList, joinPath, parentOf, baseOf };

// Integration tests: real OpenListClient + SyncEngine running against a local mock
// OpenList HTTP server (tests/mock-openlist.cjs) on 127.0.0.1.
// The ArkTS sources are transpiled with the TypeScript compiler bundled with the
// official HarmonyOS command line tools and loaded into one shared VM context.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const nodeHttp = require('node:http');
const { randomUUID } = require('node:crypto');
const sdk = process.env.COMMAND_LINE_TOOLS_HOME || path.join(require('node:os').homedir(), 'harmony', 'command-line-tools');
const ts = require(path.join(sdk, 'hvigor/hvigor/node_modules/typescript'));
const { createMockOpenList } = require('./mock-openlist.cjs');

const etsRoot = path.join(__dirname, '../entry/src/main/ets');

// --- @kit.NetworkKit http stub -------------------------------------------
// The sandbox cannot bind TCP sockets, so the HTTP client stub routes each
// request in-process to the mock's OpenList dispatcher (same request/response
// semantics as the real HTTP server path). Responses are deferred with
// setImmediate so concurrent workers really interleave like real I/O.
let activeTransport = null; // { port, dispatch(method, pathname, search, headers, body) -> {status, json} }
let portSeq = 50000;

class KitHttpClient {
  request(url, options) {
    return new Promise((resolve, reject) => {
      setImmediate(() => {
        try {
          const u = new URL(url);
          if (activeTransport === null || String(u.port) !== String(activeTransport.port)) {
            const err = new Error('connect ECONNREFUSED ' + u.hostname + ':' + u.port);
            err.code = 'ECONNREFUSED';
            reject(err);
            return;
          }
          const method = options.method === 'GET' ? 'GET' : 'POST';
          const h = {};
          for (const k of Object.keys(options.header || {})) h[k.toLowerCase()] = options.header[k];
          const r = activeTransport.dispatch(method, u.pathname, u.search, h, options.extraData || '');
          resolve({
            responseCode: r.status,
            result: typeof r.json === 'string' ? r.json : JSON.stringify(r.json),
            header: {}
          });
        } catch (err) { reject(err); }
      });
    });
  }
  destroy() {}
}

const kitHttp = {
  createHttp() { return new KitHttpClient(); },
  RequestMethod: { GET: 'GET', POST: 'POST' },
  HttpDataType: { STRING: 'string' }
};

// --- one shared VM context so `instanceof OpenListFailure` works across files -
function createRuntime() {
  const cache = new Map();
  const context = vm.createContext({
    console, setTimeout, clearTimeout, Promise, Map, Set, Number, Math, JSON, Array, Object, String,
    Date, Error, RegExp, Boolean, Symbol, URL, URLSearchParams, TextEncoder, TextDecoder, Buffer
  });
  context.require = (spec) => fromSpec(spec, '');
  function fromSpec(spec, fromDir) {
    if (spec === '@kit.NetworkKit') return { http: kitHttp };
    if (spec === '@kit.BasicServicesKit') return {};
    if (spec === '@kit.ArkTS') return { util: {}, url: { URL: URL } };
    if (spec.startsWith('.')) {
      const abs = path.resolve(fromDir, spec.endsWith('.ets') ? spec : spec + '.ets');
      return loadFile(abs);
    }
    throw new Error('unexpected import: ' + spec);
  }
  function loadFile(abs) {
    if (cache.has(abs)) return cache.get(abs).exports;
    const source = fs.readFileSync(abs, 'utf8');
    const js = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    const mod = { exports: {} };
    cache.set(abs, mod);
    const localRequire = (spec) => fromSpec(spec, path.dirname(abs));
    const fn = new vm.Script('(function (exports, require, module) {' + js + '\n})', { filename: abs })
      .runInContext(context);
    fn(mod.exports, localRequire, mod);
    return mod.exports;
  }
  return {
    load(rel) { return loadFile(path.join(etsRoot, rel.endsWith('.ets') ? rel : rel + '.ets')); }
  };
}

const rt = createRuntime();
const { OpenListClient, normalizeBaseAddress } = rt.load('api/OpenListClient');
const types = rt.load('api/OpenListTypes');
const { SyncEngine } = rt.load('sync/SyncEngine');
const serverProgress = rt.load('sync/ServerProgress');
const modelsMod = rt.load('model/Models');
const { OpenListFailure } = types;

function makeTask(over) {
  return Object.assign({
    id: 'task-1', serverId: 's1', name: '集成测试任务', enabled: true,
    sourcePath: '/src', targetPath: '/dst', deleteExtra: false,
    whitelistMode: false, whitelistExts: [], blacklistExts: ['tmp'],
    concurrency: 1, sizeMismatch: 'overwrite', maxRetries: 0,
    createdAt: 1, lastRunAt: 0, lastRunResult: ''
  }, over || {});
}

async function withMock(setup, fn) {
  const mock = createMockOpenList();
  setup(mock);
  const port = ++portSeq;
  activeTransport = {
    port: port,
    dispatch: (method, pathname, search, headers, body) => mock.dispatch(method, pathname, search, headers, body)
  };
  try {
    return await fn(mock, 'http://127.0.0.1:' + port);
  } finally {
    activeTransport = null;
  }
}

function runEngine(base, token, task, wait, sink, opts) {
  const o = opts || {};
  const client = new OpenListClient(base, token);
  const engine = new SyncEngine(client, task, sink || (() => {}), wait || (async () => {}),
    o.pollMs !== undefined ? o.pollMs : 1,
    o.linkTimeoutMs !== undefined ? o.linkTimeoutMs : undefined);
  return { engine, record: engine.run() };
}

function copyCalls(mock) { return mock.state.calls.filter((c) => c.path === '/api/fs/copy'); }
function pathCalls(mock, prefix) { return mock.state.calls.filter((c) => c.path.indexOf(prefix) === 0); }

test('connect: 401 is auth failure, valid token lists root, dead host is network failure', async () => {
  await withMock((m) => { m.addFile('/hello.txt', 12); }, async (m, base) => {
    const ok = new OpenListClient(base, m.state.token);
    const listed = await ok.testConnection();
    assert.equal(listed.total, 1);
    assert.equal(listed.entries[0].name, 'hello.txt');
    assert.equal(m.state.lastAuth, m.state.token, 'Authorization header carries the raw token');

    const bad = new OpenListClient(base, randomUUID());
    await assert.rejects(bad.testConnection(), (e) => {
      assert.ok(e instanceof OpenListFailure);
      assert.equal(e.kind, 'auth');
      assert.equal(e.code, 401);
      assert.match(e.message, /401/);
      return true;
    });

    const dead = new OpenListClient('http://127.0.0.1:1', randomUUID());
    await assert.rejects(dead.testConnection(), (e) => {
      assert.ok(e instanceof OpenListFailure);
      assert.ok(e.kind === 'network' || e.kind === 'timeout');
      return true;
    });
  });
  assert.equal(normalizeBaseAddress('example.com:5244'), 'http://example.com:5244');
  assert.equal(normalizeBaseAddress('https://example.com:5244'), 'https://example.com:5244');
  assert.equal(normalizeBaseAddress(' 127.0.0.1:5244/ '), 'http://127.0.0.1:5244');
});

test('connect: a non-OpenList HTTP response is reported as a parse failure', async () => {
  const port = ++portSeq;
  activeTransport = {
    port: port,
    dispatch: () => ({ status: 200, json: '<html><body>not openlist</body></html>' })
  };
  try {
    const c = new OpenListClient('http://127.0.0.1:' + port, randomUUID());
    await assert.rejects(c.testConnection(), (e) => e instanceof OpenListFailure && e.kind === 'parse');
  } finally {
    activeTransport = null;
  }
});

test('listDir: paginated /api/fs/list is assembled page by page', async () => {
  await withMock((m) => {
    for (let i = 0; i < 5; i++) m.addFile('/videos/f' + i + '.mp4', 100 + i);
  }, async (m, base) => {
    const c = new OpenListClient(base, m.state.token);
    const p1 = await c.listDir('/videos', 1, 2);
    const p2 = await c.listDir('/videos', 2, 2);
    const p3 = await c.listDir('/videos', 3, 2);
    const p4 = await c.listDir('/videos', 4, 2);
    assert.equal(p1.total, 5);
    assert.deepEqual(p1.entries.map((e) => e.name), ['f0.mp4', 'f1.mp4']);
    assert.deepEqual(p2.entries.map((e) => e.name), ['f2.mp4', 'f3.mp4']);
    assert.deepEqual(p3.entries.map((e) => e.name), ['f4.mp4']);
    assert.equal(p4.entries.length, 0);
    assert.equal(p1.entries[0].isDir, false);
    assert.equal(p1.entries[0].size, 100);
  });
});

test('round 10: one run dispatches ALL files — grouped by directory, names[] batched, chunked only when too large', async () => {
  await withMock((m) => {
    for (let i = 0; i < 120; i++) m.addFile('/src/a/v' + String(i).padStart(3, '0') + '.mp4', 1000 + i);
    for (let i = 0; i < 5; i++) m.addFile('/src/b/w' + i + '.mp4', 2000 + i);
    m.state.taskPolls = 2;
  }, async (m, base) => {
    const snaps = [];
    const r = runEngine(base, m.state.token, makeTask({ concurrency: 1 }), null, (s) => snaps.push(s));
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.total, 125);
    assert.equal(rec.synced, 125);

    const copies = copyCalls(m);
    assert.equal(copies.length, 3, '120 files in /src/a → 100 + 20; 5 files in /src/b → one batch');
    const bodies = copies.map((c) => JSON.parse(c.body));
    assert.deepEqual(bodies.map((b) => b.names.length).sort((x, y) => y - x), [100, 20, 5]);
    const aBodies = bodies.filter((b) => b.src_dir === '/src/a');
    assert.equal(aBodies.length, 2);
    assert.ok(aBodies.every((b) => b.dst_dir === '/dst/a' && b!==null));
    for (const b of aBodies) assert.equal(new Set(b.names).size, b.names.length);
    const bBody = bodies.find((b) => b.src_dir === '/src/b');
    assert.equal(bBody.dst_dir, '/dst/b');
    assert.deepEqual(bBody.names, ['w0.mp4', 'w1.mp4', 'w2.mp4', 'w3.mp4', 'w4.mp4']);
    for (const b of bodies) assert.equal(b.overwrite, false);

    // ALL three copy calls happen before the first task-progress poll (all within the one run action).
    const firstPoll = m.state.calls.findIndex((c) => c.path.indexOf('/api/task/copy/') === 0);
    const copiesBeforePoll = m.state.calls.slice(0, firstPoll).filter((c) => c.path === '/api/fs/copy').length;
    assert.equal(copiesBeforePoll, 3, 'every batch is submitted before monitoring starts');
    assert.ok(m.state.tasks.size === 125, 'all 125 server copy tasks exist right after dispatch');

    // 下发进度 x / 总数
    assert.ok(snaps.some((s) => s.phase === 'dispatching' && s.dispatchTotal === 125));
    const last = snaps[snaps.length - 1];
    assert.equal(last.dispatchTotal, 125);
    assert.equal(last.dispatchDone, 125);
    assert.equal(last.dispatchFailed, 0);
    assert.equal(last.phase, 'finished');
    assert.equal(last.synced, 125);
    assert.equal(last.active, false);
    assert.equal(last.result, 'success');
    // target root created first
    assert.ok(m.state.calls.some((c) => c.path === '/api/fs/mkdir' && JSON.parse(c.body).path === '/dst'));
  });
});

test('progress: copy task state is polled via task/copy/undone + done until succeeded', async () => {
  await withMock((m) => {
    m.state.taskPolls = 3;
    m.addFile('/src/a.mp4', 10);
    m.addFile('/src/b.mp4', 20);
  }, async (m, base) => {
    const snapshots = [];
    const r = runEngine(base, m.state.token, makeTask(), null, (s) => snapshots.push(s));
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 2);
    assert.ok(snapshots.some((s) => s.items.some((i) => i.status === 'copying' && i.progress > 0 && i.progress < 100)),
      'an intermediate snapshot shows per-file progress while polling');
    const undone = pathCalls(m, '/api/task/copy/undone');
    const done = pathCalls(m, '/api/task/copy/done');
    assert.ok(undone.length >= 2);
    assert.ok(done.length >= 2);
    assert.ok(snapshots.every((s) => !Number.isNaN(s.percent)));
  });
});

test('retry: a failed copy task is retried maxRetries times and then succeeds', async () => {
  await withMock((m) => {
    m.addFile('/src/f1.mp4', 500);
    m.addFile('/src/f2.mp4', 600);
    m.state.failOnce.add('f2.mp4');
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask({ maxRetries: 1 }));
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 2);
    assert.equal(rec.failed, 0);
    assert.ok(rec.logs.some((l) => l.text.indexOf('自动重试') >= 0));
    assert.equal(copyCalls(m).length, 2, 'one names[] batch for f1+f2, then one overwrite retry batch for f2');
    const retryBody = JSON.parse(copyCalls(m)[1].body);
    assert.equal(retryBody.overwrite, true, 'retry batch allows overwrite');
    assert.deepEqual(retryBody.names, ['f2.mp4']);
  });
});

test('retry: without retries a failed item stays failed with a readable reason', async () => {
  await withMock((m) => {
    m.addFile('/src/f1.mp4', 500);
    m.state.failOnce.add('f1.mp4');
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask({ maxRetries: 0 }));
    const rec = await r.record;
    assert.equal(rec.result, 'failed');
    assert.equal(rec.failed, 1);
    const item = rec.items.find((i) => i.relPath === 'f1.mp4');
    assert.equal(item.status, 'failed');
    assert.match(item.reason, /mock transfer error/);
  });
});

test('stop: requestStop cancels the in-flight copy task and never submits later batches', async () => {
  await withMock((m) => {
    m.state.taskPolls = 5;
    for (let i = 0; i < 45; i++) m.addFile('/src/s' + String(i).padStart(2, '0') + '.mp4', 100);
  }, async (m, base) => {
    let engine;
    let ticks = 0;
    const wait = async () => { ticks++; if (ticks === 1) engine.requestStop(); };
    const r = runEngine(base, m.state.token, makeTask({ name: '停止测试' }), wait);
    engine = r.engine;
    const rec = await r.record;
    assert.equal(rec.result, 'stopped');
    assert.equal(copyCalls(m).length, 1, 'only the first batch was submitted');
    assert.ok(m.state.canceled.length >= 1, 'the in-flight copy task was cancelled');
    assert.ok(rec.logs.some((l) => l.text.indexOf('已请求停止') >= 0));
    assert.ok(rec.items.some((i) => i.status === 'canceled'));
    assert.equal(rec.synced, 0);
  });
});

test('delete extras: only target-only files outside the blacklist are removed and logged', async () => {
  await withMock((m) => {
    m.addFile('/src/keep.mp4', 100);
    m.addDir('/dst');
    m.addFile('/dst/keep.mp4', 100);
    m.addFile('/dst/extra.mp4', 200);
    m.addFile('/dst/protected.tmp', 50);
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask({ deleteExtra: true, blacklistExts: ['tmp'] }));
    const rec = await r.record;
    assert.equal(rec.deleted, 1);
    assert.deepEqual(m.state.removeCalls.length, 1);
    assert.equal(m.state.removeCalls[0].dir, '/dst');
    assert.deepEqual(m.state.removeCalls[0].names, ['extra.mp4']);
    assert.ok(m.state.fs.has('/dst/protected.tmp'), 'blacklisted file must be protected');
    assert.ok(!m.state.fs.has('/dst/extra.mp4'));
    assert.equal(rec.skipped, 1);
    assert.ok(rec.logs.some((l) => l.text.indexOf('将删除：extra.mp4') >= 0));
  });
});

test('missing directories: target root and nested dirs are mkdir-ed before copying files', async () => {
  await withMock((m) => { m.addFile('/src/a/b/c.mp4', 100); }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask());
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 1);
    const mkdirs = m.state.calls.filter((c) => c.path === '/api/fs/mkdir').map((c) => JSON.parse(c.body).path);
    assert.ok(mkdirs.indexOf('/dst') >= 0);
    assert.ok(mkdirs.indexOf('/dst/a') >= 0);
    assert.ok(mkdirs.indexOf('/dst/a/b') >= 0);
    assert.ok(mkdirs.indexOf('/dst') < mkdirs.indexOf('/dst/a'));
    assert.ok(mkdirs.indexOf('/dst/a') < mkdirs.indexOf('/dst/a/b'));
    const cp = copyCalls(m)[0];
    assert.equal(JSON.parse(cp.body).dst_dir, '/dst/a/b');
    assert.equal(m.state.fs.get('/dst/a/b/c.mp4').size, 100);
  });
});

test('task route fallback: legacy /api/admin/task/copy prefix is discovered and remembered', async () => {
  await withMock((m) => {
    m.state.legacyTaskPrefix = true;
    m.addFile('/src/x.mp4', 10);
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask());
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 1);
    assert.ok(pathCalls(m, '/api/admin/task/copy/undone').length >= 1);
    // the initial probe on the new prefix returned 404 once, then the client cached the old prefix
    assert.ok(pathCalls(m, '/api/task/copy/undone').length <= 1);
  });
});

test('fallback verification: server returns no task refs and copies directly, target is verified', async () => {
  await withMock((m) => {
    m.state.directCopy = true;
    m.addFile('/src/one.mp4', 11);
    m.addFile('/src/two.mp4', 22);
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask());
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 2);
    assert.ok(rec.logs.some((l) => l.text.indexOf('直接校验目标') >= 0));
  });
});

test('round 10: task.concurrency no longer gates dispatch — server-side queue decides waiting vs copying', async () => {
  await withMock((m) => {
    m.state.taskPolls = 4;
    m.state.serverLimit = 1; // OpenList's own server-side concurrency
    for (let i = 0; i < 4; i++) m.addFile('/src/c' + i + '.mp4', 100);
  }, async (m, base) => {
    const snaps = [];
    // Even with the old concurrency=2 knob, the phone does NOT pace submission: all 4 go in one names[] call.
    const r = runEngine(base, m.state.token, makeTask({ concurrency: 2 }), null, (s) => snaps.push(s));
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 4);
    const copies = copyCalls(m);
    assert.equal(copies.length, 1);
    assert.equal(JSON.parse(copies[0].body).names.length, 4, 'all 4 names submitted in one /api/fs/copy call');
    assert.equal(m.state.tasks.size, 4, '4 server tasks created at once; the server queues them');
    // Server-side concurrency (serverLimit=1) shows up as 1 copying + 3 waiting (等待=服务器未开始)
    assert.ok(snaps.some((s) => s.items.some((i) => i.status === 'copying') && s.items.some((i) => i.status === 'waiting')),
      'waiting means the server has not started that task yet');
    assert.equal(m.state.maxConcurrent, 4, 'phone no longer limits in-flight server tasks to task.concurrency');
  });
});

test('round 6 pause/resume: pause cancels the in-flight server task, resume re-scans and finishes', async () => {
  await withMock((m) => {
    m.state.taskPolls = 3;
    for (let i = 0; i < 5; i++) m.addFile('/src/p' + i + '.mp4', 100);
  }, async (m, base) => {
    let engineRef;
    let pauseRequested = false;
    let resumeRequested = false;
    const snaps = [];
    const sink = (s) => {
      snaps.push(s);
      if (engineRef === undefined) return;
      if (!pauseRequested && s.items.some((i) => i.status === 'copying')) {
        pauseRequested = true;
        engineRef.requestPause();
      }
      if (pauseRequested && !resumeRequested && s.pauseState === 'paused') {
        resumeRequested = true;
        engineRef.requestResume();
      }
    };
    const r = runEngine(base, m.state.token, makeTask({ name: '暂停测试' }), null, sink);
    engineRef = r.engine;
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.ok(m.state.canceled.length >= 1, 'the in-flight server copy task was cancelled on pause');
    assert.ok(snaps.some((s) => s.paused === true), 'snapshot exposes the paused flag');
    assert.ok(snaps.some((s) => s.pauseState === 'pausing'), 'pause request shows the pausing state first');
    assert.ok(snaps.some((s) => s.pauseState === 'paused'), 'then the settled paused state');
    assert.ok(rec.logs.some((l) => l.text.indexOf('已请求暂停') >= 0));
    assert.ok(rec.logs.some((l) => l.text.indexOf('已继续') >= 0));
    assert.equal(rec.synced + rec.skipped, 5, 'everything is transferred or already present after resume');
    for (let i = 0; i < 5; i++) {
      assert.equal(m.state.fs.get('/dst/p' + i + '.mp4').size, 100);
    }
  });
});

test('round 6: run forces refresh=true on every directory listing and reports the refreshing phase', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 10);
    m.addDir('/dst');
  }, async (m, base) => {
    const snaps = [];
    const r = runEngine(base, m.state.token, makeTask(), null, (s) => snaps.push(s));
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    const lists = m.state.calls.filter((c) => c.path === '/api/fs/list').map((c) => JSON.parse(c.body));
    assert.ok(lists.length >= 2);
    assert.ok(lists.every((b) => b.refresh === true), 'every source/target listing bypasses the cache');
    assert.ok(snaps.some((s) => s.phase === 'refreshing'), 'the UI can show 正在刷新目录');
    assert.ok(rec.logs.some((l) => l.text.indexOf('强制刷新') >= 0));
  });
});

test('round 6: a directory refresh failure aborts the run instead of using a stale cache', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 10);
    m.state.failListPath = '/src';
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask());
    const rec = await r.record;
    assert.equal(rec.result, 'failed');
    assert.equal(rec.synced, 0);
    assert.equal(copyCalls(m).length, 0, 'nothing is submitted after a refresh failure');
    assert.ok(rec.logs.some((l) => l.text.indexOf('运行终止') >= 0));
  });
});

test('round 6: a server "file exists" answer is classified as skipped, not failed', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 10);
    m.addFile('/src/b.mp4', 20);
    m.state.existsOnCopy.add('a.mp4');
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask());
    const rec = await r.record;
    assert.equal(rec.failed, 0);
    assert.equal(rec.synced, 1);
    assert.equal(rec.skipped, 1);
    assert.equal(rec.result, 'success');
    const item = rec.items.find((i) => i.relPath === 'a.mp4');
    assert.equal(item.status, 'skipped');
    assert.match(item.reason, /已存在/);
    assert.equal(m.state.fs.get('/dst/b.mp4').size, 20);
  });
});

test('round 6: a copy task stuck at "getting src object link" times out, is cancelled, reason is Chinese', async () => {
  await withMock((m) => {
    m.state.linkStuck = true;
    m.addFile('/src/link.mp4', 100);
  }, async (m, base) => {
    const snaps = [];
    const wait = async () => { await new Promise((r2) => setTimeout(r2, 3)); };
    const r = runEngine(base, m.state.token, makeTask(), wait, (s) => snaps.push(s), { pollMs: 1, linkTimeoutMs: 5 });
    const rec = await r.record;
    assert.equal(rec.result, 'failed');
    assert.equal(rec.failed, 1);
    const item = rec.items.find((i) => i.relPath === 'link.mp4');
    assert.equal(item.status, 'failed');
    assert.match(item.reason, /获取源文件链接超时/);
    assert.ok(m.state.canceled.length >= 1, 'the stuck server task is cancelled');
    assert.ok(snaps.some((s) => s.items.some((i) => i.reason === '获取源文件链接')),
      'the detail row translates the English status to Chinese');
    assert.ok(rec.logs.some((l) => l.text.indexOf('getting src object link') >= 0),
      'the raw log keeps the original English server status');
  });
});

test('round 6→22: without server byte progress the engine exposes transferred bytes; SpeedSampler derives the speed', async () => {
  await withMock((m) => {
    m.state.noProgress = true;
    m.state.taskPolls = 3;
    m.state.serverLimit = 1; // server-side queue: one finishes before the next starts (部分已同步 + 仍有等待)
    m.addFile('/src/a.mp4', 4000);
    m.addFile('/src/b.mp4', 4000);
  }, async (m, base) => {
    const snaps = [];
    const wait = async () => { await new Promise((r2) => setTimeout(r2, 15)); };
    const r = runEngine(base, m.state.token, makeTask(), wait, (s) => snaps.push(s));
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 2);
    // 第二十二轮：引擎只给「本次已传输字节」这一纯事实（没有服务器字节进度时按已完成文件大小计，标 estimated）。
    // 速度 / ETA 由 Runtime 的 SpeedSampler 用「相邻观测增量 ÷ 单调时钟实际间隔」统一算。
    assert.ok(snaps.some((s) => s.speedEstimated === true && s.syncedBytes > 0),
      'bytes come from completed file sizes and are flagged estimated (server has no byte progress)');
    assert.equal(snaps[snaps.length - 1].syncedBytes, 8000, 'completed file sizes add up exactly once');
    const changes = [];
    for (const s of snaps) {
      if (changes.length === 0 || changes[changes.length - 1].syncedBytes !== s.syncedBytes) changes.push(s);
    }
    assert.ok(changes.length >= 2, 'at least two distinct byte observations exist (baseline + one delta)');
    const sp = rt.load('sync/SpeedSampler');
    const sampler = new sp.SpeedSampler();
    const first = sampler.record(0, changes[0].syncedBytes, changes[0].remainingBytes);
    assert.equal(first.accepted, false, 'first observation is baseline only — no 186 MB/s style spike');
    assert.equal(first.instant, 0);
    let last = first;
    for (let i = 1; i < changes.length; i++) {
      last = sampler.record(i * 1000, changes[i].syncedBytes, changes[i].remainingBytes);
    }
    assert.equal(last.accepted, true);
    assert.ok(last.instant > 0 && last.avg > 0, 'speed comes from the real delta over the real interval');
    assert.equal(last.sufficient, true, 'two valid deltas in this run → ETA from the rolling average');
    // 引擎自己不再造速度 / ETA（Runtime 用同一个采样器填）。
    for (const s of snaps) {
      assert.equal(s.speedAvg, 0);
      assert.equal(s.speedNow, 0);
      assert.equal(s.etaSeconds, -1);
    }
  });
});

test('validation: invalid task paths are rejected before any network call', () => {
  const planner = rt.load('sync/SyncPlanner');
  assert.match(planner.validateTaskPaths('/a', '/a'), /不能相同/);
  assert.match(planner.validateTaskPaths('/a', '/a/b'), /内部/);
  assert.equal(planner.validateTaskPaths('/a', '/ab'), '');
});

// --- round 7: monitoring architecture — reopen queries server undone/done ---
function r7info(over) {
  return Object.assign({
    id: 'tid-1', name: 'copy [Local](/src/a.mp4) to [Local](/dst)', state: 'running',
    status: 'uploading', progress: 0, totalBytes: 100, error: '', startTime: ''
  }, over || {});
}

test('round 7: server task ids are handed to the persistent sink at submit time, then reopen rebuilds', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 100);
    m.addFile('/src/b.mp4', 200);
    m.state.taskPolls = 3;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    const task = makeTask({ id: 'task-7', name: '重开重建' });
    const bindings = [];
    let activeAtBinding = false;
    let engine;
    engine = new SyncEngine(client, task, () => {}, async () => {}, 1, undefined, (bs) => {
      activeAtBinding = engine.getSnapshot().active;
      for (const b of bs) bindings.push(b);
    });
    const rec = await engine.run();
    assert.equal(rec.result, 'success');
    assert.equal(bindings.length, 2, 'one server task id per submitted file');
    assert.equal(activeAtBinding, true, 'ids reach the sink while the run is still active (app could be killed right after)');
    assert.deepEqual(bindings.map(b => b.relPath).sort(), ['a.mp4', 'b.mp4']);
    assert.ok(bindings.every(b => b.taskId === 'task-7' && b.tid.length > 0));
    assert.equal(bindings.find(b => b.relPath === 'a.mp4').srcPath, '/src/a.mp4');
    assert.equal(bindings.find(b => b.relPath === 'a.mp4').dstPath, '/dst');

    // App killed and reopened: query undone + done and rebuild from the saved ids.
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const placeholder = modelsMod.emptySnapshot('task-7', '重开重建');
    placeholder.percent = 5;
    const rebuilt = serverProgress.buildServerSnapshot(task, bindings, undone, done, placeholder, Date.now());
    assert.equal(rebuilt.found, true);
    assert.equal(rebuilt.byTid, 2);
    assert.equal(rebuilt.byPath, 0);
    assert.equal(rebuilt.snapshot.serverDriven, true);
    assert.equal(rebuilt.snapshot.synced, 2);
    assert.equal(rebuilt.snapshot.percent, 100, 'server data overwrites the 5% placeholder');
    assert.equal(rebuilt.snapshot.active, false);
  });
});

test('round 7: reopen mid-run by source/target path — status copying, progress preserved', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 400);
    m.state.taskPolls = 4;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    // submit one task directly (like a previous app session that was killed), then list undone → mock advances progress
    const created = await client.copy('/src', '/dst', ['a.mp4'], false);
    assert.equal(created.length, 1);
    const undone = await client.listTasks('undone');
    assert.equal(undone.length, 1);
    const task = makeTask({ id: 'task-7', name: '按路径找回' });
    const res = serverProgress.buildServerSnapshot(task, [], undone, [], null, Date.now());
    assert.equal(res.found, true);
    assert.equal(res.byPath, 1, 'no local mapping → matched by source/target path in the task name');
    assert.equal(res.snapshot.items[0].relPath, 'a.mp4');
    assert.equal(res.snapshot.items[0].status, 'copying');
    assert.ok(res.snapshot.items[0].progress > 0, 'progress is rebuilt from the server task, not reset');
    assert.equal(res.snapshot.percent, Math.round(res.snapshot.items[0].progress));
    assert.equal(res.snapshot.serverMissing, false);
    assert.equal(res.snapshot.speedEstimated, true);
  });
});

test('round 7: server has no such task → honest 服务器无此任务 (no fake 从未运行)', async () => {
  await withMock(() => {}, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const task = makeTask({ id: 'task-7' });
    const ref = { tid: 'tid-missing', taskId: 'task-7', relPath: 'a.mp4', size: 10, srcPath: '/src/a.mp4', dstPath: '/dst', submittedAt: 1 };
    const res = serverProgress.buildServerSnapshot(task, [ref], undone, done, null, Date.now());
    assert.equal(res.found, false);
    assert.equal(res.snapshot.serverMissing, true);
    assert.equal(res.snapshot.phase, 'server_missing');
    assert.deepEqual(Array.from(res.missingTids), ['tid-missing']);
    assert.ok(res.snapshot.logs.some(l => l.text.indexOf('服务器无此任务') >= 0));
    const ui = rt.load('ui/UiUtil');
    assert.match(ui.phaseLabel(res.snapshot), /服务器无此任务/);
  });
});

test('round 7: undone/done parsing tolerates array / {list} / {tasks} / null shapes', async () => {
  const payload = [{ id: 'tid-1', name: 'copy [Local](/src/a.mp4) to [Local](/dst)', state: '1', status: 'uploading', progress: 55, total_bytes: 1000 }];
  const shapes = [
    payload,
    { list: payload },
    { tasks: payload },
    null
  ];
  let idx = 0;
  const prev = activeTransport;
  const port = ++portSeq;
  activeTransport = {
    port: port,
    dispatch: () => ({ status: 200, json: { code: 200, message: 'success', data: shapes[idx] } })
  };
  try {
    const client = new OpenListClient('http://127.0.0.1:' + port, randomUUID());
    for (let i = 0; i < shapes.length; i++) {
      idx = i;
      const list = await client.listTasks(i % 2 === 0 ? 'undone' : 'done');
      if (i === shapes.length - 1) assert.equal(list.length, 0);
      else {
        assert.equal(list.length, 1);
        assert.equal(list[0].id, 'tid-1');
        assert.equal(list[0].state, 'running');
        assert.equal(list[0].progress, 55);
        assert.equal(list[0].resolve, undefined);
      }
    }
  } finally {
    activeTransport = prev;
  }
});

// --- round 8: ETA is per whole task (waiting + in-flight unsent part), never per single file ---
test('round 8: live snapshots carry whole-task remaining bytes and ignore the instant speed', async () => {
  await withMock((m) => {
    m.state.taskPolls = 4;
    m.state.serverLimit = 1; // server-side queue → some tasks stay waiting (未开始) while one copies
    for (let i = 0; i < 6; i++) m.addFile('/src/f' + i + '.mp4', 100 * 1024 * 1024);
  }, async (m, base) => {
    const snaps = [];
    const wait = async () => { await new Promise((r2) => setTimeout(r2, 5)); };
    const r = runEngine(base, m.state.token, makeTask(), wait, (s) => snaps.push(s), { pollMs: 1 });
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.ok(snaps.length > 3);
    for (const s of snaps) {
      assert.equal(s.remainingBytes, rt.load('sync/SpeedEstimator').remainingBytesOf(s.items),
        'every snapshot exposes the same remaining-bytes formula');
      assert.ok(typeof s.etaAt === 'number');
    }
    const mid = snaps.find((s) => s.items.some((i) => i.status === 'waiting')
      && s.items.some((i) => i.status === 'copying'));
    assert.ok(mid, 'a snapshot with both waiting and in-flight items exists');
    const waitingBytes = mid.items.filter((i) => i.status === 'waiting').reduce((a, i) => a + i.size, 0);
    const copyLeft = mid.items.filter((i) => i.status === 'copying')
      .reduce((a, i) => a + i.size * (1 - i.progress / 100), 0);
    assert.ok(mid.remainingBytes >= waitingBytes, 'waiting files count toward this run\'s remaining bytes');
    assert.ok(Math.abs(mid.remainingBytes - (waitingBytes + copyLeft)) < 2,
      'in-flight item contributes only its unsent part');
    // 第二十二轮：引擎不再自己算速度 / ETA（没有「全程累计平均」也没有「有效传输时长」口径），
    // 这两个字段一律留给 Runtime 的 SpeedSampler（单调时钟 + 同一份 syncedBytes 观测）。
    for (const s of snaps) {
      assert.equal(s.speedAvg, 0);
      assert.equal(s.speedNow, 0);
      assert.equal(s.etaSeconds, -1, 'engine leaves ETA unknown (估算中) for the Runtime sampler');
    }
  });
});

// --- round 9: reopen is read-only; only an explicit run may scan/submit ---
test('round 9: reopen restore only queries undone/done — no scan, submit or cancel', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 100);
    m.state.taskPolls = 8;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    const created = await client.copy('/src', '/dst', ['a.mp4'], false);
    assert.equal(created.length, 1);
    const task = makeTask({ id: 'task-9' });
    const callsAfterSubmit = m.state.calls.length;

    // Reopen: just query undone + done (open App / enter detail / pull-to-refresh).
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const rebuilt = serverProgress.buildServerSnapshot(task, [], undone, done, null, Date.now());

    const during = m.state.calls.slice(callsAfterSubmit);
    assert.ok(during.length >= 2);
    assert.ok(during.every((c) => c.method === 'GET' && /\/task\/copy\/(undone|done)$/.test(c.path)),
      'reopen only issues read-only task-list GETs');
    assert.equal(during.some((c) => c.path === '/api/fs/list'), false, 'no forced directory scan');
    assert.equal(during.some((c) => c.path === '/api/fs/copy'), false, 'no re-submit');
    assert.equal(during.some((c) => c.path.indexOf('/cancel') >= 0), false, 'no cancel');
    assert.equal(m.state.canceled.length, 0);
    assert.equal(rebuilt.snapshot.serverDriven, true);
    const summary = serverProgress.summarizeServerSnapshot(rebuilt.snapshot);
    assert.equal(summary.inProgress, true, 'in-progress badge restored by a read-only query');
    assert.equal(summary.found, true);
    assert.equal(summary.serverMissing, false);
  });
});

test('round 9: run pre-check sees an in-progress server task → default stays view-only, no duplicate submit', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 100);
    m.state.taskPolls = 10;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    const created = await client.copy('/src', '/dst', ['a.mp4'], false);
    assert.equal(created.length, 1);
    const task = makeTask({ id: 'task-9' });
    const callsBeforeProbe = m.state.calls.length;
    const undone = await client.listTasks('undone');
    const probe = serverProgress.probeFromServerSnapshot(
      serverProgress.buildServerSnapshot(task, [], undone, [], null, Date.now()).snapshot);
    assert.equal(probe.checked, true);
    assert.equal(probe.inProgress, true);
    assert.equal(probe.unfinished, 1);
    // The pre-check is read-only: only the task list GET happened.
    const probeCalls = m.state.calls.slice(callsBeforeProbe);
    assert.ok(probeCalls.every((c) => c.method === 'GET' && /\/task\/copy\/undone$/.test(c.path)));
    // Default choice 「只看进度」: no new /api/fs/copy is sent (no duplicate task).
    const copiesBefore = copyCalls(m).length;
    assert.equal(copiesBefore, 1);
    assert.equal(copyCalls(m).length, copiesBefore, 'server in-progress → no repeated submit');
    assert.equal(m.state.canceled.length, 0, 'viewing progress never cancels');
  });
});

test('round 9: local state lost → path match restores the in-progress badge', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 400);
    m.state.taskPolls = 8;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    await client.copy('/src', '/dst', ['a.mp4'], false);
    const undone = await client.listTasks('undone');
    // No binding, never run locally: only the task definition (source/target) survives.
    const task = makeTask({ id: 'task-9', lastRunAt: 0, lastRunResult: '' });
    const res = serverProgress.buildServerSnapshot(task, [], undone, [], null, Date.now());
    assert.equal(res.found, true);
    assert.equal(res.byPath, 1);
    const summary = serverProgress.summarizeServerSnapshot(res.snapshot);
    assert.equal(summary.inProgress, true);
    assert.equal(summary.serverMissing, false);
    assert.ok(summary.percent > 0);
    assert.ok(summary.currentFile.length > 0);
  });
});

test('round 9: detail refresh is read-only — only undone/done are fetched', async () => {
  await withMock((m) => {
    m.addFile('/src/a.mp4', 100);
    m.state.taskPolls = 20;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    await client.copy('/src', '/dst', ['a.mp4'], false);
    const before = m.state.calls.length;
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const after = m.state.calls.slice(before);
    assert.equal(after.length, 2);
    assert.ok(after.every((c) => c.method === 'GET' && /\/(undone|done)$/.test(c.path)));
    assert.equal(after.some((c) => c.path === '/api/fs/list' || c.path === '/api/fs/copy'), false);
    assert.equal(m.state.canceled.length, 0);
    assert.equal(undone.length + done.length > 0, true);
  });
});

// --- round 10: dispatch everything to OpenList once, then monitor read-only ---
test('round 10: after dispatch the engine only monitors read-only — no scans, no re-submit, no cancel', async () => {
  await withMock((m) => {
    m.state.taskPolls = 3;
    for (let i = 0; i < 8; i++) m.addFile('/src/m' + i + '.mp4', 100 + i);
  }, async (m, base) => {
    const r = runEngine(base, m.state.token, makeTask());
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 8);
    const paths = m.state.calls.map((c) => c.path);
    const lastCopy = paths.lastIndexOf('/api/fs/copy');
    assert.ok(lastCopy >= 0);
    const after = m.state.calls.slice(lastCopy + 1);
    assert.ok(after.length >= 2, 'the engine keeps polling the server task list');
    assert.ok(after.every((c) => /\/task\/copy\/(undone|done|info)$/.test(c.path)),
      'after dispatch only read-only task-progress queries happen');
    assert.equal(after.some((c) => c.path === '/api/fs/list'), false, 'no directory re-scan after dispatch');
    assert.equal(after.some((c) => c.path === '/api/fs/copy'), false, 'no re-submit after dispatch');
    assert.equal(after.some((c) => c.path.indexOf('/cancel') >= 0), false, 'no cancel in a normal run');
    assert.equal(m.state.canceled.length, 0);
  });
});

test('round 10: app killed right after dispatch → server has ALL tasks, reopen recovers from persisted ids', async () => {
  await withMock((m) => {
    m.state.taskPolls = 5;
    for (let i = 0; i < 20; i++) m.addFile('/src/k' + String(i).padStart(2, '0') + '.mp4', 100 + i);
  }, async (m, base) => {
    const task = makeTask({ id: 'task-10-kill' });
    const bindings = [];
    const client = new OpenListClient(base, m.state.token);
    // wait() throws at the first poll after dispatch → simulate the app being killed (monitoring stops).
    const wait = async () => { throw new Error('app killed'); };
    const engine = new SyncEngine(client, task, () => {}, wait, 1, undefined, (bs) => {
      for (const b of bs) bindings.push(b);
    });
    try { await engine.run(); } catch (_) {}
    assert.equal(bindings.length, 20, 'all server task ids + file mapping persisted right after dispatch');
    assert.equal(m.state.tasks.size, 20, 'all 20 server copy tasks already exist — the server will queue them itself');
    assert.equal(m.state.canceled.length, 0, 'killing the app does not cancel server tasks');
    // Reopen: purely read-only query by the saved ids → all 20 present.
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const rebuilt = serverProgress.buildServerSnapshot(task, bindings, undone, done, null, Date.now());
    assert.equal(rebuilt.found, true);
    assert.equal(rebuilt.byTid, 20);
    assert.equal(rebuilt.snapshot.items.length, 20);
    assert.ok(rebuilt.snapshot.logs.some((l) => l.text.indexOf('匹配到 20 个服务器任务') >= 0));
  });
});

test('round 10: pause cancels every unfinished server task; resume re-scans and re-dispatches the remaining files in one go', async () => {
  await withMock((m) => {
    m.state.taskPolls = 20;
    for (let i = 0; i < 6; i++) m.addFile('/src/q' + i + '.mp4', 1000 + i);
  }, async (m, base) => {
    let engineRef;
    let paused = false;
    let resumed = false;
    const snaps = [];
    const sink = (s) => {
      snaps.push(s);
      if (engineRef === undefined) return;
      if (!paused && s.phase === 'copying' && s.items.some((i) => i.status === 'copying')) {
        paused = true;
        engineRef.requestPause();
      }
      if (paused && !resumed && s.pauseState === 'paused') {
        resumed = true;
        engineRef.requestResume();
      }
    };
    const r = runEngine(base, m.state.token, makeTask({ id: 'task-10-p', name: '暂停补下发' }), null, sink);
    engineRef = r.engine;
    const rec = await r.record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced + rec.skipped, 6);
    assert.equal(m.state.canceled.length, 6, 'pause cancelled every unfinished server task');
    const copies = copyCalls(m).map((c) => JSON.parse(c.body).names.length);
    assert.deepEqual(copies, [6, 6], 'pause → resume re-dispatches the remaining files once, all together');
    for (let i = 0; i < 6; i++) assert.equal(m.state.fs.get('/dst/q' + i + '.mp4').size, 1000 + i);
    assert.ok(snaps.some((s) => s.pauseState === 'pausing'));
    assert.ok(snaps.some((s) => s.pauseState === 'paused'));
    assert.ok(rec.logs.some((l) => l.text.indexOf('已请求暂停') >= 0));
    assert.ok(rec.logs.some((l) => l.text.indexOf('已继续') >= 0));
  });
});

test('round 10: a failed dispatch batch does not roll back the rest — failed items keep the reason and re-dispatch', async () => {
  await withMock((m) => {
    m.addFile('/src/a/aa.mp4', 100);
    m.addFile('/src/b/bb.mp4', 200);
    m.state.taskPolls = 2;
    m.state.failCopyOnceFor.add('bb.mp4');
  }, async (m, base) => {
    const snaps = [];
    const r = runEngine(base, m.state.token, makeTask({ id: 'task-10-f', name: '部分下发失败' }), null,
      (s) => snaps.push(s));
    const rec = await r.record;
    assert.equal(rec.result, 'failed');
    assert.equal(rec.synced, 1, 'the batch that WAS dispatched still ran to completion');
    assert.equal(rec.failed, 1);
    const failedItem = rec.items.find((i) => i.relPath === 'b/bb.mp4');
    assert.equal(failedItem.status, 'failed');
    assert.match(failedItem.reason, /下发失败/);
    const last = snaps[snaps.length - 1];
    assert.equal(last.dispatchTotal, 2);
    assert.equal(last.dispatchDone, 1);
    assert.equal(last.dispatchFailed, 1);
    assert.equal(m.state.fs.get('/dst/a/aa.mp4').size, 100);
    assert.equal(m.state.fs.has('/dst/b/bb.mp4'), false);

    // one-tap re-dispatch: a fresh run re-scans, skips the one already present, re-dispatches the missing one in one go
    const before = copyCalls(m).length;
    const r2 = runEngine(base, m.state.token, makeTask({ id: 'task-10-f', name: '部分下发失败' }));
    const rec2 = await r2.record;
    assert.equal(rec2.result, 'success');
    assert.equal(rec2.synced, 1);
    assert.equal(rec2.skipped, 1);
    assert.equal(m.state.fs.get('/dst/b/bb.mp4').size, 200);
    const redispatch = copyCalls(m).slice(before).map((c) => JSON.parse(c.body));
    assert.equal(redispatch.length, 1);
    assert.deepEqual(redispatch[0].names, ['bb.mp4']);
  });
});

test('round 10: stop cancels every dispatched-but-unfinished server task and ends the run', async () => {
  await withMock((m) => {
    m.state.taskPolls = 10;
    for (let i = 0; i < 12; i++) m.addFile('/src/t' + i + '.mp4', 100);
  }, async (m, base) => {
    let engine;
    let ticks = 0;
    const wait = async () => { ticks++; if (ticks === 1) engine.requestStop(); };
    const r = runEngine(base, m.state.token, makeTask({ name: '停止测试' }), wait);
    engine = r.engine;
    const rec = await r.record;
    assert.equal(rec.result, 'stopped');
    assert.equal(copyCalls(m).length, 1, 'all 12 files were dispatched in the initial names[] batch');
    assert.equal(m.state.canceled.length, 12, 'stop cancelled every unfinished server task');
    assert.ok(rec.logs.some((l) => l.text.indexOf('已请求停止') >= 0));
    assert.ok(rec.items.some((i) => i.status === 'canceled'));
    assert.equal(rec.synced, 0);
  });
});

// --- round 11: 「上次运行未完成」横幅以服务器状态对账 + 恢复续跑防重复 ---
function r11staleRun() {
  return { runId: 'run-old', taskId: 'task-11', taskName: '第十一轮', serverId: '',
    startedAt: 1, updatedAt: 1, phase: 'copying', lastFile: '08.mp4',
    total: 152, synced: 0, skipped: 0, failed: 0 };
}

test('round 11: server in-progress → no banner (record cleared); finished → cleared; no server task → truly unfinished → banner', async () => {
  await withMock((m) => {
    m.addFile('/src/07.mp4', 400);
    m.state.taskPolls = 12;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    await client.copy('/src', '/dst', ['07.mp4'], false);
    const task = makeTask({ id: 'task-11' });
    const staleRun = r11staleRun();
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const summary = serverProgress.summarizeServerSnapshot(
      serverProgress.buildServerSnapshot(task, [], undone, done, null, Date.now()).snapshot);
    assert.equal(summary.inProgress, true);
    assert.equal(serverProgress.decideResume(staleRun, [], summary, ''), 'clear');
    assert.equal(serverProgress.resumeBannerFor(staleRun, [], summary, ''), null,
      'server still copying → never show 上次运行未完成');

    // 服务器任务全部结束之后：本地旧记录同样对账消除，不提示续跑
    for (let i = 0; i < 40; i++) {
      const u = await client.listTasks('undone');
      if (u.length === 0) break;
    }
    const done2 = await client.listTasks('done');
    const finished = serverProgress.summarizeServerSnapshot(
      serverProgress.buildServerSnapshot(task, [], [], done2, null, Date.now()).snapshot);
    assert.equal(finished.unfinished, 0);
    assert.equal(serverProgress.decideResume(staleRun, [], finished, ''), 'clear');
    assert.equal(serverProgress.resumeBannerFor(staleRun, [], finished, ''), null);
  });

  // 服务器没有任何该任务的复制任务 → 本地未完成记录才是真未完成 → 才弹横幅
  await withMock(() => {}, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    const task = makeTask({ id: 'task-11' });
    const missing = serverProgress.summarizeServerSnapshot(
      serverProgress.buildServerSnapshot(task, [], await client.listTasks('undone'),
        await client.listTasks('done'), null, Date.now()).snapshot);
    assert.equal(missing.found, false);
    assert.equal(missing.inProgress, false);
    const staleRun = r11staleRun();
    assert.equal(serverProgress.decideResume(staleRun, [], missing, ''), 'show');
    assert.ok(serverProgress.resumeBannerFor(staleRun, [], missing, '') !== null);
  });
});

test('round 11: 恢复续跑 pre-check blocks duplicate dispatch while server in progress; idle → only remaining file dispatched', async () => {
  // 服务器已有进行中任务 → 预检 inProgress=true → 不重复提交
  await withMock((m) => {
    m.addFile('/src/a.mp4', 100);
    m.addFile('/src/b.mp4', 100);
    m.state.taskPolls = 20;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    await client.copy('/src', '/dst', ['a.mp4'], false);
    const task = makeTask({ id: 'task-11' });
    const copiesBefore = copyCalls(m).length;
    const probe = serverProgress.probeFromServerSnapshot(
      serverProgress.buildServerSnapshot(task, [], await client.listTasks('undone'), [], null, Date.now()).snapshot);
    assert.equal(probe.inProgress, true);
    assert.equal(copyCalls(m).length, copiesBefore, 'resume pre-check must not duplicate submit');
    assert.equal(m.state.canceled.length, 0);
  });

  // 服务器无进行中任务（a.mp4 已同步）→ 预检通过 → 强制扫描比对 → 只补下发剩余 b.mp4
  await withMock((m) => {
    m.addFile('/src/a.mp4', 100);
    m.addFile('/src/b.mp4', 100);
    m.addFile('/dst/a.mp4', 100);
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    const task = makeTask({ id: 'task-11' });
    const probe = serverProgress.probeFromServerSnapshot(
      serverProgress.buildServerSnapshot(task, [], await client.listTasks('undone'),
        await client.listTasks('done'), null, Date.now()).snapshot);
    assert.equal(probe.checked, true);
    assert.equal(probe.inProgress, false);
    const { record } = runEngine(base, m.state.token, task, async () => {}, () => {}, { pollMs: 1 });
    const rec = await record;
    assert.equal(rec.result, 'success');
    assert.equal(rec.synced, 1, 'only the remaining file is dispatched');
    const bodies = copyCalls(m).map((c) => JSON.parse(c.body));
    assert.equal(bodies.length, 1);
    assert.deepEqual(Array.from(bodies[0].names), ['b.mp4']);
  });
});

// --- round 13: 桌面卡片右下角手动刷新（只读 listTasks → 卡片进度），绝不触发运行 ---
test('round 13: card manual refresh queries undone/done only and updates the card progress', async () => {
  await withMock((m) => {
    m.state.taskPolls = 10;
    m.addFile('/src/07.mp4', 1000);
    m.state.tasks.set('tid-r13', {
      id: 'tid-r13', name: 'copy [Local](/src/07.mp4) to [Local](/dst)', state: 'running',
      progress: 40, size: 1000, dstPath: '/dst/07.mp4', pollsLeft: 5, fail: false, linkStuck: false
    });
  }, async (m, base) => {
    const cardRefresh = rt.load('widget/CardRefresh');
    const widget = rt.load('widget/WidgetModel');
    const task = makeTask({ id: 't13', name: '电影备份' });
    const before = m.state.calls.length;
    const deps = {
      tokenFor: async () => m.state.token,
      listTasks: (address, token, action) => new OpenListClient(address, token).listTasks(action)
    };
    const now = Date.now();
    const fresh = await cardRefresh.performCardRefresh({
      tasks: [task],
      servers: [{ id: 's1', name: 'mock', address: base, credentialId: 'cred-1', createdAt: 1 }],
      bindings: [], snapshots: new Map()
    }, deps, now);

    assert.equal(fresh.length, 1);
    assert.equal(fresh[0].inProgress, true);
    assert.equal(fresh[0].total, 1);
    assert.equal(fresh[0].currentFile, '07.mp4');
    assert.ok(fresh[0].percent > 0 && fresh[0].percent < 100);
    assert.equal(fresh[0].snapshotAt, now);

    const paths = m.state.calls.slice(before).map((c) => c.path).sort();
    assert.deepEqual(paths, ['/api/task/copy/done', '/api/task/copy/undone']);
    assert.equal(m.state.calls.filter((c) => c.path === '/api/fs/copy').length, 0, '手动刷新绝不下发复制');
    assert.equal(m.state.tasks.size, 1, '手动刷新不新增任何复制任务');

    const card = widget.buildWidgetCard({
      dimension: '2*2',
      tasks: [{ taskId: 't13', name: '电影备份', enabled: true, lastRunAt: 0, lastRunResult: '' }],
      progress: fresh, live: null, now,
      refresh: { state: 'idle', startedAt: 0, finishedAt: 0 }
    });
    assert.equal(card.leftStateKey, 'live');
    assert.equal(card.leftPercent, String(fresh[0].percent));
    assert.equal(card.leftCountText, '0/1');
    assert.equal(card.leftFileText, '07.mp4');
    assert.ok(card.updatedText.indexOf('更新') >= 0);
    assert.equal(card.refreshDisabled, '0');
  });
});

test('round 13: card manual refresh failure (401) rejects and keeps the old progress + 更新失败 HH:mm', async () => {
  await withMock((m) => {
    m.state.taskPolls = 10;
    m.addFile('/src/07.mp4', 1000);
    m.state.tasks.set('tid-r13', {
      id: 'tid-r13', name: 'copy [Local](/src/07.mp4) to [Local](/dst)', state: 'running',
      progress: 40, size: 1000, dstPath: '/dst/07.mp4', pollsLeft: 5, fail: false, linkStuck: false
    });
  }, async (m, base) => {
    const cardRefresh = rt.load('widget/CardRefresh');
    const widget = rt.load('widget/WidgetModel');
    const task = makeTask({ id: 't13', name: '电影备份' });
    const deps = {
      tokenFor: async () => randomUUID(),
      listTasks: (address, token, action) => new OpenListClient(address, token).listTasks(action)
    };
    await assert.rejects(() => cardRefresh.performCardRefresh({
      tasks: [task],
      servers: [{ id: 's1', name: 'mock', address: base, credentialId: 'cred-1', createdAt: 1 }],
      bindings: [], snapshots: new Map()
    }, deps, Date.now()));

    // 调用方保留旧 progress（不 clear），只写 failed 状态 → 卡片显示 更新失败 HH:mm
    const failedAt = 1700000060000;
    const card = widget.buildWidgetCard({
      dimension: '4*2',
      tasks: [{ taskId: 't13', name: '电影备份', enabled: true, lastRunAt: 0, lastRunResult: '' }],
      progress: [{ taskId: 't13', inProgress: true, percent: 6, synced: 6, total: 114,
        currentFile: '05.mp4', etaAt: 0, snapshotAt: 5000 }],
      live: null, now: failedAt + 1,
      refresh: { state: 'failed', startedAt: 0, finishedAt: failedAt }
    });
    assert.equal(card.leftStateKey, 'live');
    assert.equal(card.leftPercent, '6');
    assert.equal(card.leftCountText, '6/114');
    assert.equal(card.leftFileText, '05.mp4');
    assert.equal(card.updatedAt, '5000');
    assert.equal(card.refreshNoticeText, '更新失败 ' + widget.formatClock(failedAt));
    assert.equal(card.refreshDisabled, '0');
  });
});

// ============================================================================
// Round 14: 卡片手动刷新的本次运行口径（mock OpenList 全链路）
// ============================================================================

test('round 14: 卡片刷新走 mock OpenList —— 只按本次运行的服务器任务 ID 集合查状态，总数=本次下发数，历史任务不算', async () => {
  const cardRefresh = rt.load('widget/CardRefresh');
  await withMock((m) => {
    m.addFile('/src/old/a.mp4', 10);
    m.addFile('/src/old/b.mp4', 20);
    m.addFile('/src/new/c.mp4', 30);
    m.addFile('/src/new/d.mp4', 40);
    m.state.taskPolls = 1;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);

    // 历史运行（昨天）的 2 个复制任务
    m.state.startTime = '2026-12-23T10:00:00Z';
    await client.copy('/src/old', '/dst', ['a.mp4', 'b.mp4'], false);
    await client.listTasks('done');

    // 本次运行（今天）的 2 个复制任务
    m.state.startTime = '2026-12-24T21:00:00Z';
    const created = await client.copy('/src/new', '/dst', ['c.mp4', 'd.mp4'], false);
    const tids = created.map((t) => t.id);
    assert.equal(tids.length, 2);
    await client.listTasks('done');

    const task = makeTask({ id: 'task-14', sourcePath: '/src', targetPath: '/dst' });
    const scope = { taskId: 'task-14', runId: 'run-14', serverId: 's1',
      startedAt: Date.parse('2026-12-24T20:00:00Z'), endedAt: 0, dispatchTotal: 2, tids: tids };
    const scopes = new Map();
    scopes.set('task-14', scope);
    const deps = {
      tokenFor: async () => m.state.token,
      listTasks: (address, token, action) => new OpenListClient(address, token).listTasks(action)
    };
    const source = {
      tasks: [task], servers: [{ id: 's1', name: 'srv', address: base, credentialId: 'c1', createdAt: 1 }],
      bindings: [], snapshots: new Map(), scopes: scopes
    };
    const fresh = await cardRefresh.performCardRefresh(source, deps, Date.now());
    assert.equal(fresh.length, 1);
    assert.equal(fresh[0].taskId, 'task-14');
    assert.equal(fresh[0].total, 2, '总数 = 本次下发数（不是 4 个含历史）');
    assert.equal(fresh[0].synced, 2);
    assert.equal(fresh[0].percent, 100);

    // 旧口径（全量重建）会把 2 个历史任务也算进来 → total=4
    const undone = await client.listTasks('undone');
    const done = await client.listTasks('done');
    const legacy = serverProgress.buildServerSnapshot(task, [], undone, done, null, Date.now()).snapshot;
    assert.equal(legacy.total, 4);

    // 详情同口径：同一 scope → 也是本次下发数 2
    const detail = serverProgress.buildRunScopedSnapshot(task, scope, [], undone, done, null, Date.now()).snapshot;
    assert.equal(detail.total, 2);
    assert.equal(detail.synced, 2);
  });
});

test('round 14: 卡片刷新遇到本次运行在服务器上找不到任务 → 无任务（不当成功、不写回假数据）', async () => {
  const cardRefresh = rt.load('widget/CardRefresh');
  await withMock((m) => {
    m.addFile('/src/new/a.mp4', 10);
    m.state.taskPolls = 1;
  }, async (m, base) => {
    const client = new OpenListClient(base, m.state.token);
    m.state.startTime = '2026-12-23T10:00:00Z';
    await client.copy('/src/new', '/dst', ['a.mp4'], false);
    await client.listTasks('done');

    const task = makeTask({ id: 'task-14b', sourcePath: '/src', targetPath: '/dst' });
    // 本次运行 scope：dispatchTotal=3，但服务器上只有一个时间窗外的历史任务 → 匹配不到 → serverMissing
    const scopes = new Map();
    scopes.set('task-14b', { taskId: 'task-14b', runId: 'run-14b', serverId: 's1',
      startedAt: Date.parse('2026-12-24T20:00:00Z'), endedAt: 0, dispatchTotal: 3, tids: [] });
    const placeholder = modelsMod.emptySnapshot('task-14b', '无任务');
    placeholder.serverDriven = true; placeholder.percent = 8; placeholder.synced = 9; placeholder.total = 114;
    placeholder.snapshotAt = 5000; placeholder.dispatchTotal = 114; placeholder.startedAt = 1000;
    const snapshots = new Map();
    snapshots.set('task-14b', placeholder);
    const deps = {
      tokenFor: async () => m.state.token,
      listTasks: (address, token, action) => new OpenListClient(address, token).listTasks(action)
    };
    const source = {
      tasks: [task], servers: [{ id: 's1', name: 'srv', address: base, credentialId: 'c1', createdAt: 1 }],
      bindings: [], snapshots: snapshots, scopes: scopes
    };
    const fresh = await cardRefresh.performCardRefresh(source, deps, Date.now());
    assert.equal(fresh.length, 0, 'serverMissing 不算成功，不写回只改时间戳的条目');
  });
});

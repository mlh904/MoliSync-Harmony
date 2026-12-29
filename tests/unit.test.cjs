// Unit tests for the pure sync-comparison module (no ArkUI / network).
// Executed with the TypeScript compiler bundled in the official HarmonyOS command line tools.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { randomUUID } = require('node:crypto');
const sdk = process.env.COMMAND_LINE_TOOLS_HOME || path.join(require('node:os').homedir(), 'harmony', 'command-line-tools');
const ts = require(path.join(sdk, 'hvigor/hvigor/node_modules/typescript'));
const base = path.join(__dirname, '../entry/src/main/ets');

function load(file) {
  const absolute = path.resolve(base, file.endsWith('.ets') ? file : file + '.ets');
  const source = fs.readFileSync(absolute, 'utf8');
  const javascript = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
  }).outputText;
  const module = { exports: {} };
  const context = vm.createContext({
    exports: module.exports, module, Map, Set, Number, Math, JSON, Array, Object, String, Date, Error
  });
  new vm.Script(javascript, { filename: absolute }).runInContext(context);
  return module.exports;
}

const planner = load('sync/SyncPlanner');
// Values returned from the vm context use another realm's Array prototype; compare by value.
const J = v => JSON.parse(JSON.stringify(v));

const baseOptions = {
  whitelistMode: false, whitelistExts: [], blacklistExts: [], sizeMismatch: 'overwrite', deleteExtra: false
};
function options(patch = {}) { return Object.assign({}, baseOptions, patch); }
function f(relPath, size) { return { relPath, size }; }

test('path helpers normalise slashes, dots and extension casing', () => {
  assert.equal(planner.normalizeRelPath('/a//b/./c/../d.mp4'), 'a/b/d.mp4');
  assert.equal(planner.normalizeDirPath('a/b/'), '/a/b');
  assert.equal(planner.joinRoot('/src', 'x/y.mp4'), '/src/x/y.mp4');
  assert.equal(planner.joinRoot('/src', ''), '/src');
  assert.equal(planner.joinRoot('/', 'x'), '/x');
  assert.equal(planner.parentRel('a/b/c.txt'), 'a/b');
  assert.equal(planner.parentRel('c.txt'), '');
  assert.equal(planner.baseName('a/b/c.txt'), 'c.txt');
  assert.equal(planner.extOf('a/b/Movie.MP4'), 'mp4');
  assert.equal(planner.extOf('a/.hidden'), '');
  assert.equal(planner.extOf('a/noext'), '');
  assert.deepEqual(J(planner.normalizeExts(['.MP4', ' mp4 ', 'mkv', '', '..avi'])), ['mp4', 'mkv', 'avi']);
  assert.deepEqual(J(planner.splitExtText('mp4, mkv；avi  mp4')), ['mp4', 'mkv', 'avi']);
});

test('path validation rejects same path, target inside source, and root source', () => {
  assert.notEqual(planner.validateTaskPaths('/a', '/a'), '');
  assert.notEqual(planner.validateTaskPaths('/a', '/a/b'), '');
  assert.notEqual(planner.validateTaskPaths('/a/', '/a/b/'), '');
  assert.notEqual(planner.validateTaskPaths('/', '/backup'), '');
  assert.notEqual(planner.validateTaskPaths('', '/b'), '');
  assert.notEqual(planner.validateTaskPaths('/a', ''), '');
  assert.notEqual(planner.validateTaskPaths('  ', '/b'), '');
  assert.equal(planner.validateTaskPaths('/a', '/ab'), '');      // prefix boundary must not false-positive
  assert.equal(planner.validateTaskPaths('/a', '/b'), '');
  assert.equal(planner.validateTaskPaths('/a/', '/b/c/'), '');
});

test('new files are queued for copy, same-size files skipped', () => {
  const plan = planner.planSync(
    [f('new.mp4', 100), f('same.mp4', 200)],
    [f('same.mp4', 200)],
    options(), [], []);
  assert.equal(plan.copy.length, 1);
  assert.equal(plan.copy[0].relPath, 'new.mp4');
  assert.equal(plan.copy[0].overwrite, false);
  assert.equal(plan.skipped.length, 1);
  assert.equal(plan.skipped[0].relPath, 'same.mp4');
  assert.match(plan.skipped[0].reason, /大小一致/);
  assert.deepEqual(J(plan.deletes), []);
  assert.deepEqual(J(plan.missingDirs), []);
});

test('size mismatch can overwrite or skip based on task option', () => {
  const source = [f('a.mp4', 500)];
  const target = [f('a.mp4', 100)];
  const overwrite = planner.planSync(source, target, options({ sizeMismatch: 'overwrite' }), [], []);
  assert.equal(overwrite.copy.length, 1);
  assert.equal(overwrite.copy[0].overwrite, true);
  assert.match(overwrite.copy[0].reason, /覆盖/);
  assert.equal(overwrite.skipped.length, 0);

  const skip = planner.planSync(source, target, options({ sizeMismatch: 'skip' }), [], []);
  assert.equal(skip.copy.length, 0);
  assert.equal(skip.skipped.length, 1);
  assert.match(skip.skipped[0].reason, /大小不一致/);
});

test('whitelist mode only keeps listed suffixes; blacklist always wins', () => {
  const source = [f('a.mp4', 1), f('b.txt', 2), f('c.MKV', 3), f('noext', 4), f('d.tmp', 5)];
  const plan = planner.planSync(source, [], options({
    whitelistMode: true, whitelistExts: ['mp4', 'mkv'], blacklistExts: ['tmp']
  }), [], []);
  assert.deepEqual(J(plan.copy.map(e => e.relPath).sort()), ['a.mp4', 'c.MKV']);
  assert.deepEqual(J(plan.skipped.map(e => e.relPath).sort()), ['b.txt', 'd.tmp', 'noext']);
  const tmp = plan.skipped.find(e => e.relPath === 'd.tmp');
  assert.match(tmp.reason, /黑名单/);
  const noext = plan.skipped.find(e => e.relPath === 'noext');
  assert.match(noext.reason, /白名单/);
});

test('blacklist works without whitelist mode', () => {
  const plan = planner.planSync([f('a.mp4', 1), f('b.tmp', 2), f('c.part', 3)], [], options({
    blacklistExts: ['tmp', 'PART']
  }), [], []);
  assert.deepEqual(J(plan.copy.map(e => e.relPath)), ['a.mp4']);
  assert.deepEqual(J(plan.skipped.map(e => e.relPath).sort()), ['b.tmp', 'c.part']);
});

test('delete-extra list only removes target-only files and protects blacklisted ones', () => {
  const source = [f('keep.mp4', 10), f('filtered.txt', 5)];
  const target = [f('keep.mp4', 10), f('filtered.txt', 5), f('extra.mp4', 7), f('protected.tmp', 3), f('sub/extra2.mkv', 4)];
  const plan = planner.planSync(source, target, options({
    deleteExtra: true, whitelistMode: true, whitelistExts: ['mp4', 'mkv'], blacklistExts: ['tmp']
  }), ['sub'], ['sub']);
  // filtered.txt exists in the source, so it is not "extra".
  assert.deepEqual(J(plan.deletes.map(e => e.relPath)), ['extra.mp4', 'sub/extra2.mkv']);
  assert.deepEqual(J(plan.deletes.map(e => e.size)), [7, 4]);

  const off = planner.planSync(source, target, options({ deleteExtra: false, whitelistMode: true, whitelistExts: ['mp4', 'mkv'], blacklistExts: ['tmp'] }), ['sub'], ['sub']);
  assert.deepEqual(J(off.deletes), []);
});

test('missing directories are derived from source dirs and sorted parent-first', () => {
  const plan = planner.planSync([f('a/b/c.mp4', 1)], [], options(),
    ['a/b/c', 'a', 'a/b', 'existing', 'z'],
    ['existing']);
  assert.deepEqual(J(plan.missingDirs), ['a', 'z', 'a/b', 'a/b/c']);
});

test('batches group by directory, chunk names, and propagate the overwrite flag', () => {
  const entries = [];
  for (let i = 0; i < 5; i++) entries.push({ relPath: `dir/a${i}.mp4`, size: i, overwrite: i === 3, reason: '' });
  entries.push({ relPath: 'root.mp4', size: 1, overwrite: false, reason: '' });
  const batches = planner.buildCopyBatches(entries, '/src', '/dst', 2);
  assert.equal(batches.length, 4);
  const dirBatches = batches.filter(b => b.srcDir === '/src/dir');
  assert.equal(dirBatches.length, 3);
  assert.deepEqual(J(dirBatches.map(b => b.names.length)), [2, 2, 1]);
  assert.deepEqual(J(dirBatches[1].names), ['a2.mp4', 'a3.mp4']);
  assert.equal(dirBatches[0].overwrite, false);
  assert.equal(dirBatches[1].overwrite, true);   // a3 needs overwrite → whole chunk allows overwrite
  assert.equal(dirBatches[2].overwrite, false);
  const rootBatch = batches.find(b => b.srcDir === '/src');
  assert.deepEqual(J(rootBatch.names), ['root.mp4']);
  assert.equal(rootBatch.dstDir, '/dst');
});

// ---- Speed / ETA estimator (ADDENDUM: 速度与预计时间) ----
const speed = load('sync/SpeedEstimator');

test('speed estimator: average speed and ETA formulas', () => {
  assert.equal(speed.SpeedEstimator.averageSpeed(1000, 0, 0), 0);
  assert.equal(speed.SpeedEstimator.averageSpeed(1000, 0, 1000), 1000);
  assert.equal(speed.SpeedEstimator.etaSeconds(0, 5000), 0);
  assert.equal(speed.SpeedEstimator.etaSeconds(100000, 100), speed.ETA_UNKNOWN);   // below 1 KB/s -> unknown
  assert.equal(speed.SpeedEstimator.etaSeconds(100000, 5000), 20);
  assert.equal(speed.SpeedEstimator.etaSeconds(100000000000, 5000), speed.ETA_UNKNOWN); // implausible -> unknown
  assert.equal(speed.formatEta(speed.ETA_UNKNOWN), '估算中');
  assert.equal(speed.formatEta(0), '即将完成');
  assert.equal(speed.formatEta(45), '45 秒');
  assert.equal(speed.formatEta(90), '1 分 30 秒');
  assert.equal(speed.formatEta(3600), '1 小时 0 分');
});

test('speed estimator: transferred bytes = synced once + copying by percent; skipped never counted', () => {
  const items = [
    { status: 'synced', size: 1000, progress: 100 },
    { status: 'copying', size: 500, progress: 40 },   // 200
    { status: 'skipped', size: 999, progress: 0 },
    { status: 'waiting', size: 700, progress: 0 },
    { status: 'failed', size: 300, progress: 0 },
    { status: 'canceled', size: 100, progress: 0 }
  ];
  assert.equal(speed.transferredBytesOf(items), 1200);
  assert.equal(speed.transferredBytesOf([{ status: 'skipped', size: 500, progress: 100 }]), 0,
    '跳过文件绝不计入已传输字节');
  assert.equal(speed.transferredBytesOf([{ status: 'copying', size: 100, progress: 250 }]), 100);
  assert.equal(speed.transferredBytesOf([{ status: 'copying', size: 100, progress: -5 }]), 0);
  // 状态回退（copying → waiting）：整体重算，不累积、不重复
  assert.equal(speed.transferredBytesOf([{ status: 'waiting', size: 1000, progress: 0 }]), 0);
  // 跳过文件既不算「已传输」也不算「剩余」
  assert.equal(speed.remainingBytesOf([{ status: 'skipped', size: 500, progress: 0 }]), 0);
  // 函数别名同口径
  assert.equal(speed.etaSeconds(100000, 5000), 20);
});

// ---- TaskQueue (ADDENDUM: 队列) ----
const queueMod = load('sync/TaskQueue');

test('task queue: FIFO order, dedupe, cancel and reorder', () => {
  const q = new queueMod.TaskQueue();
  assert.equal(q.add('a'), true);
  assert.equal(q.add('a'), false);            // duplicate rejected
  assert.equal(q.add('b'), true);
  assert.equal(q.add('c'), true);
  assert.deepEqual(J(q.list()), ['a', 'b', 'c']);
  assert.equal(q.moveUp('a'), false);          // already first
  assert.equal(q.moveUp('c'), true);
  assert.deepEqual(J(q.list()), ['a', 'c', 'b']);
  assert.equal(q.moveDown('b'), false);        // already last
  assert.equal(q.moveDown('a'), true);
  assert.deepEqual(J(q.list()), ['c', 'a', 'b']);
  assert.equal(q.remove('a'), true);
  assert.equal(q.remove('zzz'), false);
  assert.deepEqual(J(q.list()), ['c', 'b']);
  assert.equal(q.shift(), 'c');
  assert.equal(q.size(), 1);
  assert.equal(q.shift(), 'b');
  assert.equal(q.shift(), '');                 // empty queue returns ''
  assert.equal(q.size(), 0);
});

// ---- Desktop service card display model (FORM) — round 12 改版 ----
const widget = load('widget/WidgetModel');

function wTask(patch = {}) {
  return Object.assign({ taskId: 't1', name: '电影备份', enabled: true, lastRunAt: 0, lastRunResult: '' }, patch);
}
function wProg(patch = {}) {
  return Object.assign({ taskId: 't1', inProgress: true, percent: 16, synced: 25, total: 164,
    currentFile: '07.mp4', etaAt: 0, snapshotAt: 5000 }, patch);
}
function wInput(patch = {}) {
  return Object.assign({ dimension: '2*2', tasks: [wTask()], progress: [], live: null, now: 6000 }, patch);
}

test('round 12: widget card left = in-progress progress, right = one row per task', () => {
  const card = widget.buildWidgetCard(wInput({
    tasks: [wTask(), wTask({ taskId: 't2', name: '照片备份', lastRunResult: 'success', lastRunAt: 1700000000000 })],
    progress: [wProg(), wProg({ taskId: 't2', inProgress: false, percent: 100, synced: 9, total: 9 })],
    now: 6000
  }));
  assert.equal(card.leftStateKey, 'live');
  assert.equal(card.leftTaskId, 't1');
  assert.equal(card.leftTitle, '电影备份');
  assert.equal(card.leftStateText, '服务器端同步中');
  assert.equal(card.leftPercent, '16');
  assert.equal(card.leftCountText, '25/164');
  assert.equal(card.leftFileText, '07.mp4');
  assert.equal(card.leftEtaText, '本次预计完成 估算中');
  assert.ok(card.leftHintText.includes('只读'));
  assert.equal(card.taskCount, '2');
  const rows = JSON.parse(card.taskRowsJson);
  assert.equal(rows.length, 2);
  assert.equal(rows[0].taskId, 't1');
  assert.equal(rows[0].stateKey, 'live');
  assert.equal(rows[0].stateText, '执行中');
  assert.equal(rows[0].percentText, '16%');
  assert.equal(rows[0].inProgress, true);
  assert.equal(rows[1].taskId, 't2');
  assert.equal(rows[1].inProgress, false);
  assert.equal(rows[1].stateKey, 'idle');
  assert.equal(rows[1].percentText, '');
  assert.equal(card.updatedAt, '5000');
  assert.ok(card.updatedText.includes('更新'));
});

test('round 12: widget card idle shows 空闲 + last result; ETA text; live wins and clamps; paused', () => {
  const idle = widget.buildWidgetCard(wInput({
    tasks: [wTask({ lastRunResult: 'success', lastRunAt: 1700000000000 })],
    progress: [wProg({ inProgress: false, percent: 100, synced: 164, total: 164 })], now: 6000
  }));
  assert.equal(idle.leftStateKey, 'idle');
  assert.equal(idle.leftTitle, '空闲');
  assert.equal(idle.leftStateText, '空闲');
  assert.ok(idle.leftResultText.startsWith('上次 成功'));
  assert.ok(idle.leftResultText.includes('-'));

  // 第十五轮：预计完成 = ETA 计算时刻 + 本次预计还需（与 App 详情 etaClock 同口径）；
  // 算不出（缺 etaSeconds / etaSeconds<=0）→ 估算中；不再用「即将完成」。
  const eta = widget.buildWidgetCard(wInput({
    progress: [wProg({ etaAt: 9000, etaSeconds: 120 }), wProg({ taskId: 'zzz' })], now: 6000
  }));
  assert.equal(eta.leftEtaText, '本次预计完成 ' + widget.formatClock(9000 + 120 * 1000));
  assert.equal(eta.leftEtaShortText, '预计 ' + widget.formatClock(9000 + 120 * 1000));
  const noSecs = widget.buildWidgetCard(wInput({ progress: [wProg({ etaAt: 9000 })], now: 6000 }));
  assert.equal(noSecs.leftEtaText, '本次预计完成 估算中');
  assert.equal(noSecs.leftEtaShortText, '预计 估算中');
  const past = widget.buildWidgetCard(wInput({ progress: [wProg({ etaAt: 5000, etaSeconds: 0.5 })], now: 6000 }));
  assert.equal(past.leftEtaText, '本次预计完成 ' + widget.formatClock(5000 + 500));
  assert.equal(past.leftEtaText.includes('即将完成'), false);

  // 本机实时快照优先于服务器摘要，且 percent 收口在 0..100；带了已完成/总数与 ETA
  const live = widget.buildWidgetCard(wInput({
    progress: [wProg()], now: 6000,
    live: { taskId: 't1', phase: 'copying', percent: 180, currentFile: 'a.mp4', paused: false,
      updatedAt: 7000, synced: 30, total: 164, etaAt: 9000, etaSeconds: 120 }
  }));
  assert.equal(live.leftStateKey, 'live');
  assert.equal(live.leftPercent, '100');
  assert.equal(live.leftCountText, '30/164');
  assert.equal(live.leftFileText, 'a.mp4');
  assert.equal(live.leftStateText, '同步中');
  assert.equal(live.leftEtaText, '本次预计完成 ' + widget.formatClock(9000 + 120 * 1000));
  assert.equal(live.leftEtaShortText, '预计 ' + widget.formatClock(9000 + 120 * 1000));
  assert.equal(live.updatedAt, '7000');
  // 缺 etaSeconds 的 live → 估算中
  const liveNoSecs = widget.buildWidgetCard(wInput({
    live: { taskId: 't1', phase: 'copying', percent: 10, currentFile: '', paused: false, updatedAt: 8000 }
  }));
  assert.equal(liveNoSecs.leftEtaText, '本次预计完成 估算中');

  // 别的任务的 live 不能污染当前卡片
  const other = widget.buildWidgetCard(wInput({
    live: { taskId: 'zzz', phase: 'copying', percent: 50, currentFile: '', paused: false, updatedAt: 1 }
  }));
  assert.equal(other.leftStateKey, 'idle');

  const paused = widget.buildWidgetCard(wInput({
    live: { taskId: 't1', phase: 'paused', percent: 60, currentFile: '', paused: true, updatedAt: 1 }
  }));
  assert.equal(paused.leftStateKey, 'paused');
  assert.equal(paused.leftStateText, '已暂停');
  assert.equal(paused.leftEtaText, '已暂停 · 点按查看详情');

  // 行状态点：停用 / 上次失败 / 上次已停止 / 暂停
  const rows = JSON.parse(widget.buildWidgetCard(wInput({
    tasks: [wTask({ taskId: 'a', enabled: false }), wTask({ taskId: 'b', lastRunResult: 'failed' }),
      wTask({ taskId: 'c', lastRunResult: 'stopped' })],
    live: { taskId: 'b', phase: 'paused', percent: 10, currentFile: '', paused: true, updatedAt: 1 }
  })).taskRowsJson);
  assert.equal(rows[0].stateKey, 'disabled');
  assert.equal(rows[1].stateKey, 'paused');
  assert.equal(rows[2].stateKey, 'stopped');
  assert.equal(rows[2].stateText, '上次已停止');
});

test('round 12→23: widget card sends every task in order for both sizes; empty tasks and progress merge', () => {
  const many = [];
  for (let i = 0; i < 5; i++) many.push(wTask({ taskId: 't' + i, name: '任务' + i }));
  const sq = widget.buildWidgetCard(wInput({ tasks: many, dimension: '2*2' }));
  assert.equal(sq.taskCount, '5');
  assert.deepEqual(JSON.parse(sq.taskRowsJson).map(row => row.taskId), many.map(task => task.taskId));
  const wide = widget.buildWidgetCard(wInput({ tasks: many, dimension: '4*2' }));
  assert.equal(wide.dimension, '2*4');
  assert.equal(wide.taskRowsJson, sq.taskRowsJson);

  const empty = widget.buildWidgetCard(wInput({ tasks: [], progress: [] }));
  assert.equal(empty.leftStateKey, 'idle');
  assert.equal(empty.leftTitle, '还没有同步任务');
  assert.equal(empty.taskCount, '0');
  assert.equal(empty.updatedText, '未更新');

  // 服务器查询结果按 taskId 覆盖 / 追加 / 清除
  let list = [];
  list = widget.upsertProgressEntry(list, wProg());
  list = widget.upsertProgressEntry(list, wProg({ taskId: 't2', percent: 5 }));
  assert.equal(list.length, 2);
  list = widget.upsertProgressEntry(list, wProg({ percent: 42, synced: 70 }));
  assert.equal(list.length, 2);
  assert.equal(list.find((p) => p.taskId === 't1').percent, 42);
  list = widget.clearProgressEntry(list, 't1');
  assert.equal(list.length, 1);
  assert.equal(list[0].taskId, 't2');
});

test('round 12: widget card dimensions cover 2x2 and the wide 4x2 (HarmonyOS 2*4)', () => {
  assert.equal(widget.normalizeDimension('2*2'), '2*2');
  assert.equal(widget.normalizeDimension('2*4'), '2*4');
  assert.equal(widget.normalizeDimension('4*2'), '2*4');
  assert.equal(widget.dimensionFromParam('2'), '2*2');   // FormDimension enum values
  assert.equal(widget.dimensionFromParam('3'), '2*4');
  assert.equal(widget.dimensionFromParam('1'), '1*2');
  assert.equal(widget.normalizeDimension('1*2'), '2*2');  // not declared -> fallback
  assert.equal(widget.normalizeDimension('garbage'), '2*2');
  assert.equal(widget.buildWidgetCard(wInput({ dimension: '4*2' })).dimension, '2*4');
});

test('round 12: widget card result labels, time formatting and live phase helpers', () => {
  assert.equal(widget.widgetResultLabel('success'), '成功');
  assert.equal(widget.widgetResultLabel('failed'), '失败');
  assert.equal(widget.widgetResultLabel('stopped'), '已停止');
  assert.equal(widget.widgetResultLabel(''), '未运行');
  assert.equal(widget.formatCardTime(0), '未运行');
  assert.ok(widget.formatCardTime(1700000000000).includes(':'));
  assert.equal(widget.isLivePhase('paused'), true);
  assert.equal(widget.isLivePhase('idle'), false);
  assert.equal(widget.clampPercent(16.4), 16);
  assert.equal(widget.clampPercent(180), 100);
  assert.equal(widget.clampPercent(-5), 0);
  assert.equal(widget.liveStateShort('scanning'), '正在扫描…');
  assert.equal(widget.liveStateShort('copying'), '同步中');
});

// --- round 3: tiny CommonJS loader that also resolves relative .ets imports ---
function loadTree(entryFile) {
  const cache = new Map();
  function loadOne(file) {
    const absolute = path.resolve(base, file.endsWith('.ets') ? file : file + '.ets');
    if (cache.has(absolute)) return cache.get(absolute).exports;
    const source = fs.readFileSync(absolute, 'utf8');
    const javascript = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    const module = { exports: {} };
    cache.set(absolute, module);
    const context = vm.createContext({
      exports: module.exports, module, Map, Set, Number, Math, JSON, Array, Object, String, Date, Error, console
    });
    const req = (spec) => {
      if (spec.startsWith('.')) return loadOne(path.resolve(path.dirname(absolute), spec));
      throw new Error('unsupported import: ' + spec);
    };
    const wrapper = vm.runInContext('(function (require, module, exports) {\n' + javascript + '\n})', context);
    wrapper(req, module, module.exports);
    return module.exports;
  }
  return loadOne(entryFile);
}

const draft = loadTree('model/TaskDraft');
const kinds = loadTree('model/FileKinds');
const logExport = loadTree('model/LogExport');

test('task draft: picker fills the matching path field (source / target), manual typing overrides, cancel keeps it', () => {
  const picked = draft.applyPickedPath('', '', 'source', '/夸克/日韩动漫');
  assert.equal(picked.sourcePath, '/夸克/日韩动漫');
  assert.equal(picked.targetPath, '');

  const both = draft.applyPickedPath('/夸克/日韩动漫', '', 'target', '/夸克/备份');
  assert.equal(both.sourcePath, '/夸克/日韩动漫');
  assert.equal(both.targetPath, '/夸克/备份');

  // 手动输入覆盖浏览选择，浏览选择也覆盖手动输入
  const typed = draft.applyTypedPath('/夸克/日韩动漫', '/夸克/备份', 'source', '/手动/输入');
  assert.equal(typed.sourcePath, '/手动/输入');
  const repicked = draft.applyPickedPath('/手动/输入', '/夸克/备份', 'source', '/夸克/日韩动漫');
  assert.equal(repicked.sourcePath, '/夸克/日韩动漫');

  // 取消选择不清空原路径
  const cancelled = draft.cancelPick('/夸克/日韩动漫', '/夸克/备份');
  assert.equal(cancelled.sourcePath, '/夸克/日韩动漫');
  assert.equal(cancelled.targetPath, '/夸克/备份');

  // 切换方向后两栏互换
  const swapped = draft.swapDraftPaths('/夸克/日韩动漫', '/夸克/备份');
  assert.equal(swapped.sourcePath, '/夸克/备份');
  assert.equal(swapped.targetPath, '/夸克/日韩动漫');
  // 未知 which 不改变任何值
  assert.equal(draft.applyPickedPath('a', 'b', 'bogus', 'c').sourcePath, 'a');
});

test('task draft: draftInputValue never renders "undefined"', () => {
  assert.equal(draft.draftInputValue('/夸克/日韩动漫'), '/夸克/日韩动漫');
  assert.equal(draft.draftInputValue(''), '');
  assert.equal(draft.draftInputValue(undefined), '');
});

test('file kinds: extension classification covers all browse categories', () => {
  assert.equal(kinds.fileKindOf('Movies', true), 'folder');
  assert.equal(kinds.fileKindOf('a.MP4', false), 'video');
  assert.equal(kinds.fileKindOf('b.jpg', false), 'image');
  assert.equal(kinds.fileKindOf('c.flac', false), 'audio');
  assert.equal(kinds.fileKindOf('d.pdf', false), 'doc');
  assert.equal(kinds.fileKindOf('e.zip', false), 'archive');
  assert.equal(kinds.fileKindOf('f.xyz', false), 'other');
  assert.equal(kinds.fileKindOf('noext', false), 'other');
  assert.equal(kinds.fileKindOf('.hidden', false), 'other');
  assert.equal(kinds.fileKindLabel('video'), '视频');
  assert.equal(kinds.matchesTypeFilter('video', 'all'), true);
  assert.equal(kinds.matchesTypeFilter('video', 'image'), false);
});

test('file kinds: search + type filter + sort (folders first)', () => {
  const entries = [
    { name: 'b.mp4', isDir: false, size: 300, modified: '2026-01-02' },
    { name: 'a.mp4', isDir: false, size: 100, modified: '2026-01-03' },
    { name: 'Zeta', isDir: true, size: 0, modified: '2026-01-01' },
    { name: 'alpha', isDir: true, size: 0, modified: '2026-01-04' },
    { name: 'x.jpg', isDir: false, size: 200, modified: '2026-01-05' }
  ];
  const byName = kinds.filterAndSortEntries(entries, '', 'all', 'name', true);
  assert.deepEqual(J(byName.map((e) => e.name)), ['alpha', 'Zeta', 'a.mp4', 'b.mp4', 'x.jpg']);
  const bySizeDesc = kinds.filterAndSortEntries(entries, '', 'all', 'size', false);
  assert.deepEqual(J(bySizeDesc.map((e) => e.name)), ['Zeta', 'alpha', 'b.mp4', 'x.jpg', 'a.mp4']); // 目录仍在前，组内大小倒序
  const videos = kinds.filterAndSortEntries(entries, '', 'video', 'name', true);
  assert.deepEqual(J(videos.map((e) => e.name)), ['a.mp4', 'b.mp4']);
  const searched = kinds.filterAndSortEntries(entries, 'ALP', 'all', 'name', true);
  assert.deepEqual(J(searched.map((e) => e.name)), ['alpha']);
  const byTime = kinds.filterAndSortEntries(entries, '', 'all', 'time', true);
  assert.equal(byTime[byTime.length - 1].name, 'x.jpg');
});

test('log export: plain text includes run summary and never contains token-like secrets', () => {
  const record = {
    id: 'r1', taskId: 't1', taskName: '电影 → NAS', serverId: 's1',
    startedAt: 1700000000000, endedAt: 1700000012000, durationMs: 12000,
    total: 3, synced: 2, skipped: 1, failed: 0, deleted: 0, result: 'success',
    items: [],
    logs: [{ time: 1700000000000, level: 'info', text: '开始扫描 源目录' }]
  };
  const text = logExport.buildOperationLog([record], '0.1.1');
  assert.ok(text.indexOf('Moli List · 操作日志导出') === 0);
  assert.ok(text.indexOf('电影 → NAS') >= 0);
  assert.ok(text.indexOf('结果=success') >= 0);
  assert.ok(text.indexOf('开始扫描 源目录') >= 0);
  assert.equal(/token\s*[:=]/i.test(text), false);
  const sample = randomUUID();
  const redacted = logExport.redactSecrets(`before ${sample} after`, [sample]);
  assert.equal(redacted.indexOf(sample), -1);
  assert.ok(redacted.indexOf('***') >= 0);
  assert.ok(logExport.buildOperationLog([], '0.1.1').indexOf('没有执行记录') >= 0);
});

test('task draft: duplicateTaskCopy makes an independent copy with a new id and cleared last-run', () => {
  const original = {
    id: 'old-id', serverId: 's1', name: '电影 → NAS', enabled: true,
    sourcePath: '/a', targetPath: '/b', deleteExtra: false, whitelistMode: true,
    whitelistExts: ['mp4'], blacklistExts: ['tmp'], concurrency: 2, sizeMismatch: 'skip',
    maxRetries: 2, createdAt: 1000, lastRunAt: 5000, lastRunResult: 'failed'
  };
  const copy = draft.duplicateTaskCopy(original, 'new-id', ' 副本', 9000);
  assert.equal(copy.id, 'new-id');
  assert.equal(copy.name, '电影 → NAS 副本');
  assert.equal(copy.createdAt, 9000);
  assert.equal(copy.lastRunAt, 0);
  assert.equal(copy.lastRunResult, '');
  assert.equal(copy.sourcePath, '/a');
  assert.equal(copy.targetPath, '/b');
  assert.equal(copy.concurrency, 2);
  assert.equal(copy.whitelistMode, true);
  copy.whitelistExts.push('mkv');
  assert.equal(original.whitelistExts.length, 1); // 深拷贝，不互相影响
  assert.equal(original.name, '电影 → NAS');
});

// --- round 4: Dock immersive-light policy / indicator geometry (pure logic) ---
const immersive = loadTree('model/ImmersiveModel');
const models = loadTree('model/Models');

test('immersive policy: full stack on by default when device supports it', () => {
  const p = immersive.resolveImmersivePolicy({
    motionEnabled: true, hapticEnabled: true, materialSupported: true, materialLevel: 1, reduceMotion: false
  });
  assert.equal(p.motion, true);
  assert.equal(p.haptic, true);
  assert.equal(p.interactive, true);
  assert.equal(p.material, true);
  assert.equal(p.degraded, '');
});

test('immersive policy: low-power material level keeps static material but drops interactivity', () => {
  const p = immersive.resolveImmersivePolicy({
    motionEnabled: true, hapticEnabled: true, materialSupported: true,
    materialLevel: immersive.MATERIAL_LEVEL_SMOOTH, reduceMotion: false
  });
  assert.equal(p.material, true);
  assert.equal(p.motion, true);
  assert.equal(p.interactive, false);
  assert.equal(p.degraded, 'low-power');
});

test('immersive policy: unsupported device / reduce motion / motion off degrade honestly', () => {
  const unsupported = immersive.resolveImmersivePolicy({
    motionEnabled: true, hapticEnabled: true, materialSupported: false, materialLevel: 0, reduceMotion: false
  });
  assert.equal(unsupported.material, false);
  assert.equal(unsupported.interactive, false);
  assert.equal(unsupported.degraded, 'device-unsupported');

  const reduced = immersive.resolveImmersivePolicy({
    motionEnabled: true, hapticEnabled: true, materialSupported: true, materialLevel: 0, reduceMotion: true
  });
  assert.equal(reduced.motion, false);
  assert.equal(reduced.haptic, false);
  assert.equal(reduced.interactive, false);
  assert.equal(reduced.material, true);
  assert.equal(reduced.degraded, 'reduce-motion');

  const off = immersive.resolveImmersivePolicy({
    motionEnabled: false, hapticEnabled: true, materialSupported: true, materialLevel: 0, reduceMotion: false
  });
  assert.equal(off.motion, false);
  assert.equal(off.interactive, false);
  assert.equal(off.haptic, true); // 触觉是独立开关
  assert.equal(off.degraded, 'motion-off');
});

test('round 5/18: Dock selected pill gone；官方 HDS HdsTabs 沉浸光感（无自绘黑灰团）', () => {
  const indexSrc = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  // no selected-pill builder, no gradient/border pill, no geometry helper left behind
  assert.equal(indexSrc.includes('dockIndicator'), false);
  assert.equal(indexSrc.includes('linearGradient'), false);
  assert.equal(indexSrc.includes('borderRadius(20)'), false);
  assert.equal(typeof immersive.dockIndicatorGeometry, 'undefined');
  // 第十八轮：改回鸿蒙官方 HDS 沉浸光感组件（HdsTabs + systemMaterialEffect + lightColor）；
  // 自绘的 radialGradient 指尖光晕 / buildDockMaterial / dockGlow 全部删掉（那是黑灰团来源）。
  assert.match(indexSrc, /import \{ HdsTabs, HdsTabsController, hdsMaterial \} from '@kit\.UIDesignKit'/);
  assert.match(indexSrc, /HdsTabs\(\{ index: this\.pageIndex, controller: this\.tabsController \}\)/);
  assert.equal(indexSrc.includes('radialGradient('), false, '不再自绘径向光晕');
  assert.equal(indexSrc.includes('buildDockMaterial('), false);
  assert.equal(indexSrc.includes('dockGlow()'), false);
  assert.equal(indexSrc.includes('uiMaterial'), false, '不自绘冒充官方材质');
  assert.match(indexSrc, /barFloatingStyle\(/);
  assert.match(indexSrc, /systemMaterialEffect: \{/);
  assert.match(indexSrc, /materialType: hdsMaterial\.MaterialType\.ADAPTIVE/);
  assert.match(indexSrc, /materialLevel: this\.dockMaterialLevel\(\)/);
  assert.match(indexSrc, /hdsMaterial\.MaterialType\.IMMERSIVE/);
  assert.match(indexSrc, /hdsMaterial\.MaterialLevel\.SMOOTH/);
  assert.match(indexSrc, /lightColor: \$r\('app\.color\.app_dock_glow'\)/, '光效颜色用明亮通透的浅色资源');
  assert.match(indexSrc, /barMode\(BarMode\.Fixed\)/);
  assert.match(indexSrc, /barOverlap\(true\)/);
  assert.match(indexSrc, /pressScaleFor\(/);
  assert.match(indexSrc, /symbolEffect\(new BounceSymbolEffect/);
  // selection is carried only by filled symbol + brand colour + bold label; unselected is grey outline
  assert.match(indexSrc, /iconActive/);
  assert.match(indexSrc, /sys\.color\.brand/);
  assert.match(indexSrc, /sys\.color\.icon_secondary/);
  assert.match(indexSrc, /fontWeight\(this\.pageIndex === index \? 600 : 400\)/);
  // 选中态没有药丸/胶囊底：dockItem 只有 SymbolGlyph + Text，没有背景/圆角块
  const dockItemBody = indexSrc.slice(indexSrc.indexOf('dockItem(index: number'), indexSrc.indexOf('build() {'));
  assert.equal(dockItemBody.includes('backgroundColor'), false, '选中项无药丸背景');
  assert.equal(dockItemBody.includes('borderRadius'), false, '选中项无胶囊圆角');
  // four fixed-width slots, every item takes the full slot and the same height -> no layout jump
  assert.match(indexSrc, /\.width\('100%'\)\.height\(52\)\.justifyContent\(FlexAlign\.Center\)/);
  assert.match(indexSrc, /textAlign\(TextAlign\.Center\)\.width\('100%'\)/);

  // 深浅两套 lightColor 都是明亮浅色（relativeLuminance 高）→ 绝无黑灰团
  const lightColor = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/element/color.json'), 'utf8'));
  const darkColor = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/dark/element/color.json'), 'utf8'));
  const glowLight = lightColor.color.find((c) => c.name === 'app_dock_glow').value;
  const glowDark = darkColor.color.find((c) => c.name === 'app_dock_glow').value;
  assert.ok(themeModel.relativeLuminance(glowLight) >= 0.9, '浅色光效是明亮高光');
  assert.ok(themeModel.relativeLuminance(glowDark) >= 0.5, '深色模式光效仍是明亮高光，不是暗团');
});

test('immersive feedback: glow falloff, press / bounce scale, bottom reserve', () => {
  assert.equal(immersive.glowIntensity(0, 72), 1);
  assert.equal(immersive.glowIntensity(36, 72), 0.5);
  assert.equal(immersive.glowIntensity(-36, 72), 0.5);
  assert.equal(immersive.glowIntensity(72, 72), 0);
  assert.equal(immersive.glowIntensity(100, 72), 0);
  assert.equal(immersive.glowIntensity(10, 0), 0);

  assert.equal(immersive.pressScaleFor(true, true), 0.94);
  assert.equal(immersive.pressScaleFor(false, true), 1);
  assert.equal(immersive.pressScaleFor(true, false), 1); // 动效关 → 不变形

  assert.equal(immersive.bounceScaleFor(true, true), 1.08);
  assert.equal(immersive.bounceScaleFor(false, true), 1);
  assert.equal(immersive.bounceScaleFor(true, false), 1);

  assert.equal(immersive.dockBottomReserve(28, 60, 36, 16), 140);
  assert.equal(immersive.dockBottomReserve(-1, 60, 36, 16), 112); // negative inset treated as 0
});

test('settings: motion and haptic flags default to true and survive normalization', () => {
  const d = models.defaultSettings();
  assert.equal(d.motionEnabled, true);
  assert.equal(d.hapticEnabled, true);
  const kept = models.normalizeSettings({ motionEnabled: false, hapticEnabled: false });
  assert.equal(kept.motionEnabled, false);
  assert.equal(kept.hapticEnabled, false);
  const filled = models.normalizeSettings({});
  assert.equal(filled.motionEnabled, true);
  assert.equal(filled.hapticEnabled, true);
});

// --- round 6: pause/stop state machine, status translation, refresh, writeback ---
const olTypes = load('api/OpenListTypes');
const uiUtil = loadTree('ui/UiUtil');

test('round 6: describeTaskStatus translates raw English copy-task status to Chinese', () => {
  assert.equal(olTypes.describeTaskStatus('getting src object link'), '获取源文件链接');
  assert.equal(olTypes.describeTaskStatus('getting src object'), '获取源文件信息');
  assert.equal(olTypes.describeTaskStatus('uploading'), '传输中');
  assert.equal(olTypes.describeTaskStatus('src object is dir, listing objs'), '源是目录，正在列出文件');
  assert.equal(olTypes.describeTaskStatus('src object is dir, added all copy tasks of objs'), '源是目录，已创建子任务');
  assert.equal(olTypes.describeTaskStatus(''), '处理中');
  assert.match(olTypes.describeTaskStatus('weird vendor state'), /处理中（weird vendor state）/);
  assert.equal(olTypes.describeTaskStatus('GETTING SRC OBJECT LINK'), '获取源文件链接');
});

test('round 6: normalizeTaskState accepts OpenList v4 numeric enum and legacy strings', () => {
  assert.equal(olTypes.normalizeTaskState('0'), 'pending');
  assert.equal(olTypes.normalizeTaskState('1'), 'running');
  assert.equal(olTypes.normalizeTaskState('2'), 'succeeded');
  assert.equal(olTypes.normalizeTaskState('3'), 'canceling');
  assert.equal(olTypes.normalizeTaskState('4'), 'canceled');
  assert.equal(olTypes.normalizeTaskState('5'), 'errored');
  assert.equal(olTypes.normalizeTaskState('6'), 'errored');
  assert.equal(olTypes.normalizeTaskState('7'), 'errored');
  assert.equal(olTypes.normalizeTaskState('8'), 'pending');
  assert.equal(olTypes.normalizeTaskState('9'), 'pending');
  assert.equal(olTypes.normalizeTaskState('succeeded'), 'succeeded');
  assert.equal(olTypes.normalizeTaskState('cancelling'), 'canceling');
  assert.equal(olTypes.normalizeTaskState('failed'), 'errored');
  assert.equal(olTypes.normalizeTaskState('waiting_retry'), 'pending');
  assert.equal(olTypes.normalizeTaskState('weird'), 'weird');
});

test('round 6: status buckets are exclusive — skipped is never double-counted in 其他', () => {
  const items = [];
  for (let i = 0; i < 71; i++) items.push({ relPath: 'w' + i, size: 1, status: 'waiting', reason: '', progress: 0, overwrite: false });
  for (let i = 0; i < 20; i++) items.push({ relPath: 'c' + i, size: 2, status: 'copying', reason: '', progress: 0, overwrite: false });
  for (let i = 0; i < 69; i++) items.push({ relPath: 's' + i, size: 3, status: 'skipped', reason: '', progress: 0, overwrite: false });
  const b = models.countStatusBuckets(items);
  assert.equal(b.waiting, 71);
  assert.equal(b.copying, 20);
  assert.equal(b.synced, 0);
  assert.equal(b.failed, 0);
  assert.equal(b.skipped, 69);
  assert.equal(b.waiting + b.copying + b.synced + b.failed + b.skipped, 160, 'five buckets add up to the total');
  // canceled items land in the failed bucket (recount already reports them as failed) — still once only
  const more = items.concat([{ relPath: 'x', size: 1, status: 'canceled', reason: '', progress: 0, overwrite: false }]);
  const b2 = models.countStatusBuckets(more);
  assert.equal(b2.failed, 1);
  assert.equal(b2.waiting + b2.copying + b2.synced + b2.failed + b2.skipped, more.length);
  assert.equal(models.bucketOfStatus('skipped'), 4);
  assert.equal(models.bucketOfStatus('canceled'), 3);
  assert.equal(models.bucketOfStatus('waiting'), 0);
  assert.equal(models.bucketOfStatus('copying'), 1);
  assert.equal(models.bucketOfStatus('synced'), 2);
  assert.equal(models.bucketOfStatus('failed'), 3);
});

test('round 6: task card state machine covers running / paused / stopping / queued / stopped / idle', () => {
  const base = { id: 't', serverId: 's', name: 'n', enabled: true, sourcePath: '/a', targetPath: '/b',
    deleteExtra: false, whitelistMode: false, whitelistExts: [], blacklistExts: [], concurrency: 1,
    sizeMismatch: 'skip', maxRetries: 0, createdAt: 1, lastRunAt: 0, lastRunResult: '' };
  assert.equal(uiUtil.taskStatusKey(base, false, false), 'idle');
  assert.equal(uiUtil.taskStatusLabel(base, false, false), '空闲');
  assert.equal(uiUtil.taskStatusKey(base, false, true), 'queued');
  assert.equal(uiUtil.taskStatusKey(base, true, false), 'running');
  assert.equal(uiUtil.taskStatusLabel(base, true, false), '执行中');
  assert.equal(uiUtil.taskStatusKey(base, true, false, true, false), 'paused');
  assert.equal(uiUtil.taskStatusLabel(base, true, false, true, false), '已暂停');
  assert.equal(uiUtil.taskStatusKey(base, true, false, false, true), 'stopping');
  assert.equal(uiUtil.taskStatusLabel(base, true, false, false, true), '停止中…');
  assert.equal(uiUtil.taskStatusKey(Object.assign({}, base, { lastRunResult: 'stopped' }), false, false), 'stopped');
  assert.equal(uiUtil.taskStatusLabel(Object.assign({}, base, { lastRunResult: 'stopped' }), false, false), '上次已停止');
  assert.equal(uiUtil.taskStatusKey(Object.assign({}, base, { lastRunResult: 'failed' }), false, false), 'failed');
  assert.equal(uiUtil.taskStatusKey(Object.assign({}, base, { enabled: false }), false, false), 'disabled');
  assert.notEqual(uiUtil.taskStatusColor('paused'), uiUtil.taskStatusColor('running'));
  assert.notEqual(uiUtil.taskStatusColor('stopping'), uiUtil.taskStatusColor('running'));
});

test('round 6: phaseLabel surfaces refreshing / pausing / stopping states', () => {
  const s = models.emptySnapshot('t', 'n');
  s.phase = 'refreshing'; s.scanSide = '源'; s.scannedFiles = 3; s.scannedDirs = 1;
  assert.match(uiUtil.phaseLabel(s), /正在刷新源目录/);
  s.scanSide = '目标';
  assert.match(uiUtil.phaseLabel(s), /正在刷新目标目录/);
  s.phase = 'copying'; s.paused = true; s.pauseState = 'pausing';
  assert.match(uiUtil.phaseLabel(s), /正在暂停/);
  s.pauseState = 'paused';
  assert.match(uiUtil.phaseLabel(s), /已暂停/);
  s.paused = false; s.pauseState = ''; s.stopRequested = true; s.active = true;
  assert.match(uiUtil.phaseLabel(s), /正在停止/);
});

test('round 6: pause/stop/resume buttons are bound and disabled while pending (source regression)', () => {
  const progress = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(progress, /runtime\.pauseActive\(\)/);
  assert.match(progress, /runtime\.resumeActive\(\)/);
  assert.match(progress, /this\.confirmStop\(\)/);
  assert.match(progress, /runtime\.stopActive\(\)/);
  // immediate visual feedback states + disable guard against double taps
  assert.match(progress, /'暂停中…'/);
  assert.match(progress, /'停止中…'/);
  assert.match(progress, /this\.snap\.stopRequested \? '停止中…' : '停止执行'/);
  assert.match(progress, /\.enabled\(!this\.snap\.stopRequested\)/);
  assert.match(progress, /\.enabled\(false\)/);
  assert.match(progress, /pauseState === 'pausing'/);
  // the snapshot throttle must never swallow a pause/stop transition
  assert.match(progress, /const critical = snapshot\.paused !== this\.snap\.paused/);
  assert.match(progress, /snapshot\.stopRequested !== this\.snap\.stopRequested/);
  // task card receives the live paused/stopping flags
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /runtime\.snapshot\.paused/);
  assert.match(tasks, /runtime\.snapshot\.stopRequested/);
  assert.match(tasks, /taskStatusLabel\(task, this\.runningId === task\.id, this\.queuePosition\(task\.id\) > 0,/);
});

test('round 10: one-pass dispatch (chunked names[]) + still forced refresh & link-stage timeout (source regression)', () => {
  const engine = fs.readFileSync(path.join(base, 'sync/SyncEngine.ets'), 'utf8');
  assert.match(engine, /buildCopyBatches\(plan\.copy, this\.task\.sourcePath, this\.task\.targetPath, COPY_CHUNK_SIZE\)/);
  assert.equal(/concurrency = Math\.floor\(this\.task\.concurrency\)/.test(engine), false,
    'phone no longer paces submission by task.concurrency');
  assert.match(engine, /private async dispatchAll\(batches: CopyBatch\[\]\)/);
  assert.match(engine, /private async dispatchBatch\(batch: CopyBatch\)/);
  assert.match(engine, /this\.snapshot\.dispatchTotal = countBatchFiles\(batches\)/);
  assert.match(engine, /this\.snapshot\.dispatchDone \+= resolvedCount/);
  assert.match(engine, /this\.snapshot\.dispatchFailed \+= names\.length/);
  assert.match(engine, /下发失败：\$\{message\}/);
  assert.match(engine, /info\.state === 'pending'/);
  assert.match(engine, /this\.client\.listDir\(path, page, 200, refresh\)/);
  assert.match(engine, /scanTree\(this\.task\.sourcePath, '源', false, true\)/);
  assert.match(engine, /scanTree\(this\.task\.targetPath, '目标', true, true\)/);
  assert.match(engine, /this\.snapshot\.phase = 'refreshing'/);
  assert.match(engine, /this\.client\.cancelTask\(tid\)/);
  assert.match(engine, /describeTaskStatus\(info\.status\)/);
  assert.match(engine, /linkTimeoutMs/);
  assert.match(engine, /获取源文件链接超时/);
  assert.match(engine, /isExistsFailure\(failure\)/);
  assert.match(engine, /服务器提示目标已存在，已跳过/);
  assert.match(engine, /speedEstimated/);
  assert.match(engine, /服务器端仍在传输（取消请求失败/);
  assert.match(engine, /if \(outcome === 'paused'\)/);
  assert.match(engine, /await this\.waitWhilePaused\(\)/);
});

test('round 6: browse page and folder picker offer button + pull-to-refresh with forced refresh', () => {
  const browse = fs.readFileSync(path.join(base, 'ui/BrowsePage.ets'), 'utf8');
  assert.match(browse, /Refresh\(\{ refreshing: \$\$this\.refreshing \}\)/);
  assert.match(browse, /\.onRefreshing\(\(\) => \{ this\.forceRefresh\(\); \}\)/);
  assert.match(browse, /private forceRefresh\(\)/);
  assert.match(browse, /this\.client\.listDir\(target, page, 200, force\)/);
  assert.match(browse, /\.accessibilityText\('强制刷新当前目录'\)/);
  const picker = fs.readFileSync(path.join(base, 'ui/FolderPicker.ets'), 'utf8');
  assert.match(picker, /Refresh\(\{ refreshing: \$\$this\.refreshing \}\)/);
  assert.match(picker, /\.onRefreshing\(\(\) => \{ this\.forceRefresh\(\); \}\)/);
  assert.match(picker, /private forceRefresh\(\)/);
  assert.match(picker, /this\.client\.listDir\(target, page, 200, force\)/);
  assert.match(picker, /\.accessibilityText\('强制刷新当前目录'\)/);
});

test('round 6: run start / finish writeback is wired (lastRunAt, record, activeRun, cards)', () => {
  const runtimeSrc = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtimeSrc, /markTaskRunStarted\(task\.id, this\.snapshot\.startedAt\)/);
  assert.match(runtimeSrc, /updateTaskRun\(task\.id, record\.startedAt, record\.result\)/);
  assert.match(runtimeSrc, /appendRecord\(record\)/);
  assert.match(runtimeSrc, /clearActiveRun\(\)/);
  assert.match(runtimeSrc, /this\.snapshot\.phase = 'refreshing'/);
  const store = fs.readFileSync(path.join(base, 'data/AppStore.ets'), 'utf8');
  assert.match(store, /async markTaskRunStarted\(taskId: string, startedAt: number\)/);
  assert.match(store, /copy\.lastRunAt = startedAt/);
  const widget = load('widget/WidgetModel');
  assert.equal(widget.isLivePhase('refreshing'), true);
  assert.equal(widget.liveStateText('refreshing', 0), '正在刷新目录…');
});

// --- round 7: monitoring architecture — reopen rebuilds progress from server tasks ---
const serverProgress = loadTree('sync/ServerProgress');

function r7task(over) {
  return Object.assign({
    id: 'task-7', serverId: 's1', name: '第七轮监控任务', enabled: true,
    sourcePath: '/src', targetPath: '/dst', deleteExtra: false,
    whitelistMode: false, whitelistExts: [], blacklistExts: [], concurrency: 1,
    sizeMismatch: 'overwrite', maxRetries: 0, createdAt: 1, lastRunAt: 0, lastRunResult: ''
  }, over || {});
}
function r7info(over) {
  return Object.assign({
    id: 'tid-1', name: 'copy [Local](/src/a.mp4) to [Local](/dst)', state: 'running',
    status: 'uploading', progress: 0, totalBytes: 100, error: '', startTime: ''
  }, over || {});
}
function r7binding(over) {
  return Object.assign({
    tid: 'tid-x', taskId: 'task-7', relPath: 'a.mp4', size: 100,
    srcPath: '/src/a.mp4', dstPath: '/dst', submittedAt: 1
  }, over || {});
}

test('round 7: parseCopyTaskName tolerates official bracket names and plain names', () => {
  assert.deepEqual(J(serverProgress.parseCopyTaskName('copy [Local](/src/a.mp4) to [Local](/dst)')),
    { srcPath: '/src/a.mp4', dstPath: '/dst' });
  assert.deepEqual(J(serverProgress.parseCopyTaskName('copy [OSS]( /src/sub/b.mkv ) to [Local](/dst/sub)')),
    { srcPath: '/src/sub/b.mkv', dstPath: '/dst/sub' });
  assert.deepEqual(J(serverProgress.parseCopyTaskName('copy /src/a.mp4 to /dst')),
    { srcPath: '/src/a.mp4', dstPath: '/dst' });
  assert.equal(serverProgress.parseCopyTaskName('something else'), null);
  assert.equal(serverProgress.parseCopyTaskName(''), null);
});

test('round 7: server tasks match by saved task id first, then by source/target path', () => {
  const task = r7task();
  const refs = [r7binding({ tid: 'tid-1', relPath: 'a.mp4' })];
  const undone = [r7info({ id: 'tid-1', state: 'running', progress: 30 })];
  const done = [
    r7info({ id: 'tid-2', name: 'copy [Local](/src/sub/b.mp4) to [Local](/dst/sub)', state: 'succeeded', progress: 100 }),
    r7info({ id: 'tid-3', name: 'copy [Local](/other/x.mp4) to [Local](/dst)', state: 'succeeded' })
  ];
  const matches = serverProgress.matchServerTasks(task, refs, undone, done);
  assert.equal(matches.length, 2);
  const byId = matches.find(m => m.info.id === 'tid-1');
  assert.equal(byId.by, 'id');
  assert.equal(byId.relPath, 'a.mp4');
  const byPath = matches.find(m => m.info.id === 'tid-2');
  assert.equal(byPath.by, 'path');
  assert.equal(byPath.relPath, 'sub/b.mp4');
  assert.equal(matches.some(m => m.info.id === 'tid-3'), false, 'a task outside source/target is not matched');
});

test('round 7: rebuild from server undone/done → statuses, percent, estimated speed/eta, never zeroed', () => {
  const now = 1700000010000;
  const task = r7task({ lastRunAt: now - 10000 });
  const refs = [r7binding({ tid: 'tid-1' }), r7binding({ tid: 'tid-2', relPath: 'b.mp4' }),
    r7binding({ tid: 'tid-3', relPath: 'c.mp4' }), r7binding({ tid: 'tid-4', relPath: 'd.mp4' })];
  const undone = [
    r7info({ id: 'tid-1', state: 'running', progress: 40 }),
    r7info({ id: 'tid-3', state: 'pending', progress: 0, status: '' })
  ];
  const done = [
    r7info({ id: 'tid-2', state: 'succeeded', progress: 100 }),
    r7info({ id: 'tid-4', state: 'errored', progress: 0, error: 'disk full' })
  ];
  const res = serverProgress.buildServerSnapshot(task, refs, undone, done, null, now);
  const s = res.snapshot;
  assert.equal(res.found, true);
  assert.equal(res.byTid, 4);
  assert.equal(s.serverDriven, true);
  assert.equal(s.serverMissing, false);
  assert.equal(s.active, false);
  assert.equal(s.total, 4);
  assert.equal(s.synced, 1);
  assert.equal(s.failed, 1);
  assert.equal(s.items.find(i => i.relPath === 'a.mp4').status, 'copying');
  assert.equal(s.items.find(i => i.relPath === 'c.mp4').status, 'waiting');
  assert.equal(s.items.find(i => i.relPath === 'd.mp4').reason, 'disk full');
  assert.ok(s.percent > 0, 'reopened detail is not reset to zero');
  assert.ok(s.percent < 100);
  assert.equal(s.speedEstimated, true, 'reopen speed is an estimate and must be labelled');
  assert.equal(s.speedAvg, 0, '第二十二轮：构建快照不再拿「已传字节÷已用时间」的累计平均当速度（会被首点污染）');
  assert.equal(s.speedNow, 0);
  assert.equal(s.etaSeconds, speed.ETA_UNKNOWN, '重开后第一次观测只当基线 → 估算中，等 SpeedSampler 采样');
  assert.equal(s.currentFile, 'a.mp4');
  assert.equal(s.currentProgress, 40);
  assert.equal(s.phase, 'copying');
});

test('round 7: records lost → recover by source/target path; nothing found → 服务器无此任务 honestly', () => {
  const task = r7task();
  const done = [
    r7info({ id: 'tid-9', name: 'copy [Local](/src/a.mp4) to [Local](/dst)', state: 'succeeded', progress: 100 }),
    r7info({ id: 'tid-10', name: 'copy [Local](/src/sub/b.mkv) to [Local](/dst/sub)', state: 'succeeded', progress: 100 })
  ];
  const found = serverProgress.buildServerSnapshot(task, [], [], done, null, 1700000020000);
  assert.equal(found.found, true);
  assert.equal(found.byPath, 2, 'no local task id mapping → recovered by path');
  assert.equal(found.byTid, 0);
  assert.equal(found.discovered.length, 2, 'path matches become saved task-id mappings');
  assert.deepEqual(J(found.snapshot.items.map(i => i.relPath).sort()), ['a.mp4', 'sub/b.mkv']);
  assert.equal(found.snapshot.percent, 100);

  const placeholder = models.emptySnapshot('task-7', '第七轮监控任务');
  placeholder.percent = 42;
  placeholder.total = 2;
  const missing = serverProgress.buildServerSnapshot(task, [], [], [], placeholder, 1700000030000);
  assert.equal(missing.found, false);
  assert.equal(missing.snapshot.serverMissing, true);
  assert.equal(missing.snapshot.phase, 'server_missing');
  assert.equal(missing.snapshot.serverDriven, true);
  assert.match(missing.snapshot.logs[0].text, /服务器无此任务/);
  assert.match(uiUtil.phaseLabel(missing.snapshot), /服务器无此任务/);
  assert.equal(missing.snapshot.percent, 42, 'the old local snapshot is kept only as a labelled placeholder');
});

test('round 7: snapshot order — placeholder first, server result always overwrites it', () => {
  const placeholder = models.emptySnapshot('task-7', '第七轮监控任务');
  placeholder.percent = 88;
  placeholder.synced = 7;
  placeholder.total = 8;
  const beforeQuery = serverProgress.pickVisibleSnapshot(placeholder, null);
  assert.equal(beforeQuery.percent, 88, 'opening shows the last snapshot as a placeholder');
  const done = [r7info({ id: 'tid-1', name: 'copy [Local](/src/a.mp4) to [Local](/dst)', state: 'running', progress: 10 })];
  const built = serverProgress.buildServerSnapshot(r7task(), [], [], done, placeholder, 1700000040000).snapshot;
  assert.notEqual(built.percent, 88, 'server data does not inherit the placeholder numbers');
  const afterQuery = serverProgress.pickVisibleSnapshot(placeholder, built);
  assert.equal(afterQuery.serverDriven, true);
  assert.equal(afterQuery.percent, built.percent, 'the server result overrides the snapshot (even when lower)');
  assert.equal(afterQuery.percent, 10);
});

test('round 7: compactSnapshot keeps the local placeholder bounded', () => {
  const s = models.emptySnapshot('t', 'n');
  for (let i = 0; i < 200; i++) s.items.push({ relPath: 'f' + i, size: i, status: 'waiting', reason: '', progress: 0, overwrite: false });
  for (let i = 0; i < 50; i++) s.logs.push({ time: i, level: 'info', text: 'l' + i });
  const c = models.compactSnapshot(s);
  assert.equal(c.items.length, 120);
  assert.equal(c.logs.length, 30);
  assert.equal(models.emptySnapshot('a', 'b').serverDriven, false);
  assert.equal(models.emptySnapshot('a', 'b').serverMissing, false);
  assert.equal(models.emptySnapshot('a', 'b').snapshotAt, 0);
});

test('round 7: submit persists server task ids immediately; reopen query is wired on open/detail/pull', () => {
  const engine = fs.readFileSync(path.join(base, 'sync/SyncEngine.ets'), 'utf8');
  assert.match(engine, /export type BindingSink = \(bindings: ServerTaskBinding\[\]\) => Promise<void> \| void;/);
  assert.match(engine, /await this\.persistBindings\(bindings, batch\.dstDir\);/);
  assert.ok(engine.indexOf('await this.persistBindings(bindings, batch.dstDir);') <
    engine.indexOf('await this.pollBindings(bindings);'), 'ids hit disk before the poll loop');
  assert.match(engine, /await this\.onBindings\(out\);/);
  const runtimeSrc = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtimeSrc, /addServerBindings\(bindings\)/);
  assert.match(runtimeSrc, /async refreshTaskProgress\(taskId: string\)/);
  assert.match(runtimeSrc, /async refreshAllTaskProgress\(\)/);
  assert.match(runtimeSrc, /client\.listTasks\('undone'\)/);
  assert.match(runtimeSrc, /client\.listTasks\('done'\)/);
  assert.match(runtimeSrc, /buildRunScopedSnapshot\(task, scope, refs, undone, done, placeholder, Date\.now\(\)\)/);
  assert.match(runtimeSrc, /async cancelServerTasks\(taskId: string\)/);
  const store = fs.readFileSync(path.join(base, 'data/AppStore.ets'), 'utf8');
  assert.match(store, /async addServerBindings\(bindings: ServerTaskBinding\[\]\)/);
  assert.match(store, /this\.prefs\.put\('serverTasks', JSON\.stringify\(this\.serverTasks\)\)/);
  assert.match(store, /async saveProgressSnap\(taskId: string, snapshot: RunSnapshot\)/);
  const indexSrc = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  assert.match(indexSrc, /runtime\.refreshAllTaskProgress\(\)/);
  const ability = fs.readFileSync(path.join(base, 'entryability/EntryAbility.ets'), 'utf8');
  assert.match(ability, /runtime\.(refreshAllTaskProgress|onAppForeground)\(\)/);
  const progress = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(progress, /Refresh\(\{ refreshing: \$\$this\.refreshing \}\)/);
  assert.match(progress, /\.onRefreshing\(\(\) => \{ this\.refreshFromServer\(\); \}\)/);
  assert.match(progress, /runtime\.refreshTaskProgress\(this\.taskId\)/);
  assert.match(progress, /serverMissing/);
  assert.match(progress, /服务器无此任务/);
  assert.match(progress, /runtime\.cancelServerTasks\(this\.taskId\)/);
  assert.match(progress, /向服务器刷新任务进度/);
  // no heavy keep-alive / background dataTransfer task anymore
  assert.equal(runtimeSrc.includes('backgroundTaskManager'), false);
  assert.equal(runtimeSrc.includes('startBackgroundRunning'), false);
  const moduleJson = fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8');
  assert.equal(moduleJson.includes('backgroundModes'), false);
  assert.equal(moduleJson.includes('dataTransfer'), false);
  // pause / stop wording makes the difference clear
  assert.match(progress, /暂停 = 取消服务器上未完成的复制任务（已完成保留）/);
  assert.match(progress, /停止 = 取消全部未完成服务器任务/);
  assert.match(progress, /取消服务器未完成任务（停止）/);
});

test('round 7: monitoring phase labels and settings copy', () => {
  const s = models.emptySnapshot('t', 'n');
  s.serverDriven = true;
  s.phase = 'copying';
  assert.match(uiUtil.phaseLabel(s), /服务器端同步中/);
  s.phase = 'waiting';
  assert.match(uiUtil.phaseLabel(s), /排队等待/);
  s.phase = 'finished'; s.result = 'success';
  assert.match(uiUtil.phaseLabel(s), /服务器端已完成/);
  s.phase = 'server_missing'; s.serverMissing = true;
  assert.match(uiUtil.phaseLabel(s), /服务器无此任务/);
  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /监控型架构/);
  assert.match(settings, /也不需要常驻后台或重保活/);
  assert.match(settings, /0\.3\.6（versionCode 100020）/);
});

test('round 7: task card shows server-driven progress instead of 从未 after reopen', () => {
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /snap\.serverDriven/);
  assert.match(tasks, /服务器端同步中 \$\{snap\.percent\}%/);
  assert.match(tasks, /服务器无此任务（按任务 ID 与源\/目标路径都没找到）/);
  assert.match(tasks, /this\.serverTaskId === task\.id \? '服务器端有任务' : '从未'/);
});

// ---- round 8: ETA must be computed from the whole task's remaining bytes ----
const MB8 = 1024 * 1024;

test('round 8: remaining bytes = all waiting sizes + in-progress unsent part', () => {
  const items = [
    { status: 'waiting', size: 300, progress: 0 },
    { status: 'waiting', size: 300, progress: 0 },
    { status: 'copying', size: 100, progress: 25 },   // 75 left
    { status: 'copying', size: 200, progress: 0 },    // 200 left
    { status: 'synced', size: 999, progress: 100 },
    { status: 'skipped', size: 500, progress: 0 },
    { status: 'failed', size: 111, progress: 0 },
    { status: 'canceled', size: 222, progress: 0 }
  ];
  assert.equal(speed.remainingBytesOf(items), 300 + 300 + 75 + 200);
  assert.equal(speed.remainingBytesOf([]), 0);
  assert.equal(speed.remainingBytesOf([{ status: 'copying', size: 50, progress: 150 }]), 0);
  assert.equal(speed.remainingBytesOf([{ status: 'waiting', size: -5, progress: 0 }]), 0);
});

test('round 8: screenshot scale (1 synced + 10 waiting + 1 copying@8%) is ~10 minutes, not 2m47s', () => {
  const items = [{ status: 'synced', size: 340 * MB8, progress: 100 }];
  for (let i = 0; i < 10; i++) items.push({ status: 'waiting', size: 350 * MB8, progress: 0 });
  items.push({ status: 'copying', size: 327.61 * MB8, progress: 8 });
  const remaining = speed.remainingBytesOf(items);
  // 10 waiting (3500MB) + current unsent (327.61*0.92=301.4MB) = 3801.4MB
  assert.ok(Math.abs(remaining - 3801.4 * MB8) < 2 * MB8);
  const eta = speed.SpeedEstimator.etaSeconds(remaining, 6.36 * MB8);
  assert.ok(eta > 500 && eta < 1800, 'tens of minutes at the smoothed 6.36MB/s average, got ' + eta);
  assert.ok(eta > 167 * 3, 'never the 2m47s produced by the 23.71MB/s instant speed');
  // single-file ETA is separate: 327.61MB * 0.92 / 6.36MB/s ≈ 48s
  assert.equal(speed.singleFileEtaSeconds(327.61 * MB8, 8, 6.36 * MB8), Math.ceil(327.61 * 0.92 / 6.36));
});

test('round 8→22: ETA = 本次总剩余字节 ÷ 近 3 分钟滚动平均；样本不足 → 估算中', () => {
  const sp = load('sync/SpeedSampler');
  const MiB = 1024 * 1024;
  const s = new sp.SpeedSampler();
  const remain = 4000 * MiB;
  // 第一次观测只做基线 → 无速度、无 ETA
  let r = s.record(0, 0, remain);
  assert.equal(r.reason, 'baseline');
  assert.equal(r.sufficient, false);
  // 只有一个有效速度点（10 MB / 1 s）→ 仍不足以给 ETA
  r = s.record(1000, 10 * MiB, remain);
  assert.equal(r.avg, 10 * MiB);
  assert.equal(r.sufficient, false, 'one speed point is not enough → 估算中');
  // 第二个有效速度点 → 足够 → ETA = 剩余 ÷ 滚动平均（10 MiB/s）
  r = s.record(2000, 20 * MiB, remain);
  assert.equal(r.sufficient, true);
  assert.equal(r.avg, 10 * MiB);
  assert.equal(speed.etaSeconds(remain, r.avg), Math.ceil(remain / (10 * MiB)),
    'ETA = whole-task remaining ÷ 3-minute rolling average');
  // ETA 只看滚动平均：即使瞬时被单点跳高，也不会被拿去算 ETA（调用方只用 r.avg）
  assert.equal(speed.etaSeconds(remain, r.avg), Math.ceil(remain / r.avg));
  // 速度 < 1 KB/s 或 剩余 0 → 估算中 / 即将完成
  assert.equal(speed.etaSeconds(remain, 512), speed.ETA_UNKNOWN);
  assert.equal(speed.etaSeconds(0, 10 * MiB), 0);
  // 单文件预计用同一速度口径
  assert.equal(speed.singleFileEtaSeconds(523.09 * MiB, 32, 2 * MiB),
    Math.ceil(523.09 * 0.68 / 2));
});

test('round 8→22: 样本不足时 ETA 估算中；扫描/比对/暂停期不采样（source regression）', () => {
  const sp = load('sync/SpeedSampler');
  const s = new sp.SpeedSampler();
  s.record(0, 0, 1e9);
  const one = s.record(1000, 1024 * 1024, 1e9);
  assert.equal(one.sufficient, false);
  assert.equal(one.reason, '');
  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  // 只在 copying / waiting / retrying 阶段采样（扫描 / 比对 / 下发 / 完成不采样）
  assert.match(rt, /snapshot\.phase === 'copying' \|\| snapshot\.phase === 'waiting'/);
  assert.match(rt, /snapshot\.phase === 'retrying'/);
  // 暂停 / 停止 → 停止采样、速度归零、ETA 交回估算中
  assert.match(rt, /if \(snapshot\.paused \|\| snapshot\.stopRequested\)/);
  assert.match(rt, /sampler\.breakSegment\(\)/);
  assert.match(rt, /snapshot\.speedAvg = 0;/);
  assert.match(rt, /snapshot\.etaSeconds = ETA_UNKNOWN;/);
  // 页面停态文案「已暂停」
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /已暂停 · 实际用时/);
  assert.match(prog, /暂停时刻/);
});

test('round 8: file filter "all" lists all 12 files and every filter count equals its list length', () => {
  const items = [];
  for (let i = 0; i < 10; i++) items.push({ relPath: 'w' + i + '.mp4', size: 1, status: 'waiting', reason: '', progress: 0, overwrite: false });
  items.push({ relPath: 'c.mp4', size: 1, status: 'copying', reason: '', progress: 8, overwrite: false });
  items.push({ relPath: 's.mp4', size: 1, status: 'synced', reason: '', progress: 100, overwrite: false });
  assert.equal(items.length, 12);
  assert.equal(models.filterRunItems(items, 'all').length, 12);
  assert.equal(models.countRunItems(items, 'all'), 12);
  for (const f of ['all', 'waiting', 'copying', 'synced', 'skipped', 'failed', 'canceled']) {
    assert.equal(models.countRunItems(items, f), models.filterRunItems(items, f).length, f);
  }
  assert.equal(models.countRunItems(items, 'waiting'), 10);
  assert.equal(models.countRunItems(items, 'copying'), 1);
  assert.equal(models.countRunItems(items, 'synced'), 1);
  const plus = items.concat([{ relPath: 'x.mp4', size: 1, status: 'canceled', reason: '', progress: 0, overwrite: false }]);
  assert.equal(models.countRunItems(plus, 'failed'), 1, 'canceled belongs to the 失败 bucket');
  assert.equal(models.countStatusBuckets(plus).failed, models.countRunItems(plus, 'failed'));
  assert.equal(models.countRunItems(plus, 'canceled'), 1);
});

test('round 8: progress page copy and the reactive filter count are wired (source regression)', () => {
  const progress = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(progress, /本次预计还需/);
  assert.match(progress, /本次预计完成/);
  assert.match(progress, /单文件预计还需/);
  assert.match(progress, /实际用时/);
  assert.match(progress, /完成时刻/);
  assert.match(progress, /筛选后的条数用 @State 记录/);
  assert.match(progress, /if \(this\.shownCount === 0\)/);
  assert.equal(progress.includes('if (this.ds.totalCount() === 0)'), false);
  assert.match(progress, /filterRunItems\(this\.snap\.items, this\.filter\)/);
  assert.match(progress, /countRunItems\(this\.snap\.items, key\)/);
  assert.match(progress, /近3分钟平均/);
  assert.match(progress, /speedIntervalText/);
});

test('round 8→22: 引擎只出「已传输/剩余字节」，速度与 ETA 统一由 Runtime 的 SpeedSampler 算 (source regression)', () => {
  const engine = fs.readFileSync(path.join(base, 'sync/SyncEngine.ets'), 'utf8');
  assert.match(engine, /this\.snapshot\.remainingBytes = remainingBytesOf\(this\.snapshot\.items\)/);
  assert.match(engine, /transferredBytesOf\(this\.snapshot\.items\)/);
  // 旧的两套速度模型已从引擎移除（不会再有「累计平均 / 有效传输时长」）
  assert.equal(engine.includes('EtaTracker'), false);
  assert.equal(engine.includes('instantSpeed'), false);
  assert.equal(/this\.eta\.update/.test(engine), false);
  const srv = fs.readFileSync(path.join(base, 'sync/ServerProgress.ets'), 'utf8');
  assert.match(srv, /snap\.remainingBytes = remainingBytesOf\(snap\.items\)/);
  assert.match(srv, /snap\.syncedBytes = transferredBytesOf\(snap\.items\)/);
  assert.equal(srv.includes('SpeedEstimator.etaSeconds(snap.remainingBytes, avg)'), false,
    '重开快照不再拿累计平均算 ETA（改由 SpeedSampler 填）');
  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /sampler\.record\(at, snapshot\.syncedBytes, snapshot\.remainingBytes\)/);
});

// ---- round 9: reopen is read-only; a run is the only place that scans ----
test('round 9: server summary + run pre-check probe are pure snapshot reads', () => {
  const task = r7task({ id: 'task-9' });
  const undone = [r7info({ id: 'tid-9', progress: 40, totalBytes: 100 })];
  const built = serverProgress.buildServerSnapshot(task, [], undone, [], null, 1000);
  const summary = serverProgress.summarizeServerSnapshot(built.snapshot);
  assert.equal(summary.found, true);
  assert.equal(summary.serverMissing, false);
  assert.equal(summary.inProgress, true);
  assert.equal(summary.unfinished, 1);
  assert.equal(summary.percent, 40);
  const probe = serverProgress.probeFromServerSnapshot(built.snapshot);
  assert.equal(probe.checked, true);
  assert.equal(probe.inProgress, true);
  assert.equal(probe.unfinished, 1);
  assert.equal(probe.percent, 40);
  // a local (non-server) snapshot is not a server summary; nothing to prompt about
  assert.equal(serverProgress.summarizeServerSnapshot(null), null);
  assert.equal(serverProgress.summarizeServerSnapshot(models.emptySnapshot('t', 'n')), null);
  assert.equal(serverProgress.probeFromServerSnapshot(null).checked, false);
  // finished server task → no in-progress prompt, run is allowed
  const doneInfo = r7info({ id: 'tid-done', state: 'succeeded', progress: 100 });
  const doneSnap = serverProgress.buildServerSnapshot(task, [], [], [doneInfo], null, 1000).snapshot;
  assert.equal(serverProgress.probeFromServerSnapshot(doneSnap).inProgress, false);
});

test('round 9: local state lost → path match recovers the in-progress badge summary', () => {
  const task = r7task({ id: 'task-9', lastRunAt: 0, lastRunResult: '' });
  const undone = [r7info({ id: 'tid-9', progress: 55, totalBytes: 100 })];
  const res = serverProgress.buildServerSnapshot(task, [], undone, [], null, 2000);
  assert.equal(res.found, true);
  assert.equal(res.byPath, 1, 'matched by source/target path with no local binding at all');
  const summary = serverProgress.summarizeServerSnapshot(res.snapshot);
  assert.equal(summary.inProgress, true);
  assert.equal(summary.percent, 55);
  assert.ok(summary.currentFile.length > 0);
  assert.equal(summary.snapshotAt, 2000);
});

test('round 9: unmatched server tasks list separately and build a read-only detail snapshot', () => {
  const other = r7task({ id: 'task-other', sourcePath: '/other', targetPath: '/otherdst' });
  const undone = [r7info({ id: 'tid-9', progress: 30 })];
  const left = serverProgress.unmatchedServerTasks([other], [], undone, []);
  assert.equal(left.length, 1);
  assert.equal(left[0].id, 'tid-9');
  const view = serverProgress.serverTaskViewFromInfo(left[0], 's1', 3000);
  assert.equal(view.tid, 'tid-9');
  assert.equal(view.state, 'running');
  assert.equal(view.snapshot.serverDriven, true);
  assert.equal(view.snapshot.serverMissing, false);
  assert.equal(view.snapshot.phase, 'copying');
  assert.equal(view.snapshot.items.length, 1);
  assert.equal(view.snapshot.items[0].status, 'copying');
  assert.equal(view.snapshot.items[0].progress, 30);
  assert.equal(view.snapshot.items[0].relPath, 'a.mp4');
  // a task that matches by path is NOT listed as a leftover server task
  const matched = serverProgress.unmatchedServerTasks([r7task({ id: 'task-9' })], [], undone, []);
  assert.equal(matched.length, 0);
});

test('round 9: reopen view is read-only and the run pre-check is wired (source regression)', () => {
  const runtimeSrc = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtimeSrc, /async probeServerInProgress\(taskId: string\)/);
  assert.match(runtimeSrc, /probeFromServerSnapshot\(result\.snapshot\)/);
  assert.match(runtimeSrc, /summarizeServerSnapshot\(snapshot\)/);
  assert.match(runtimeSrc, /unmatchedServerTasks\(group, bindings, undone, done\)/);
  assert.match(runtimeSrc, /async refreshServerTaskView\(tid: string\)/);
  // 打开 App 的只读查询不再跳过「没有 tid 映射 / 从未运行」的任务（本地丢失也能按路径找回）
  assert.equal(runtimeSrc.includes('if (!hasBinding && task.lastRunAt <= 0) continue;'), false);
  // 只读刷新任务进度：只 listTasks，不扫描目录 / 不提交 / 不取消
  const rtpStart = runtimeSrc.indexOf('async refreshTaskProgress(taskId: string)');
  assert.ok(rtpStart > 0);
  const rtp = runtimeSrc.slice(rtpStart);
  const rtpBody = rtp.slice(0, rtp.indexOf('\n  }\n') + 5);
  assert.ok(rtpBody.includes("client.listTasks('undone')"));
  assert.ok(rtpBody.includes("client.listTasks('done')"));
  assert.equal(rtpBody.includes('.listDir('), false);
  assert.equal(rtpBody.includes('.copy('), false);
  assert.equal(rtpBody.includes('cancelTask('), false);
  assert.equal(rtpBody.includes('enqueue('), false);
  // 运行前先查服务器；有进行中任务先提示「服务器已有进行中任务」，默认只看进度
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /runtime\.probeServerInProgress\(task\.id\)/);
  assert.ok(tasks.indexOf('probeServerInProgress(task.id)') < tasks.indexOf('this.enqueueTask(task.id)'));
  assert.match(tasks, /服务器已有进行中任务/);
  assert.match(tasks, /只看进度/);
  assert.match(tasks, /confirmServerInProgress\(task\.name, probe,/);
  const runGuard = fs.readFileSync(path.join(base, 'ui/RunGuard.ets'), 'utf8');
  assert.match(runGuard, /仍要续跑补提交/);
  assert.match(runGuard, /只看进度/);
  assert.match(tasks, /进行中 · 服务器/);
  assert.match(tasks, /runtime\.serverSummaryFor\(task\.id\)/);
  const records = fs.readFileSync(path.join(base, 'ui/RecordsPage.ets'), 'utf8');
  assert.match(records, /进行中 · 服务器/);
  assert.match(records, /服务器任务（未匹配到本机同步任务）/);
  assert.match(records, /onOpenServerTask/);
  assert.match(records, /runtime\.serverTaskViews/);
  const progress = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(progress, /进度来自 OpenList 服务器 · 更新于 \$\{formatClock\(this\.snap\.snapshotAt\)\}/);
  assert.match(progress, /runtime\.probeServerInProgress\(targetTaskId\)/);
  assert.match(progress, /服务器已有进行中任务/);
  assert.ok(progress.indexOf('probeServerInProgress(targetTaskId)') < progress.indexOf('runtime.enqueue(taskId)'));
  // 详情的刷新按钮 / 下拉刷新只调 refreshTaskProgress（不 enqueue / 不 cancel / 不 resume）
  const rfs = progress.slice(progress.indexOf('private refreshFromServer(): void'));
  const rfsBody = rfs.slice(0, rfs.indexOf('\n  }\n') + 5);
  assert.ok(rfsBody.includes('runtime.refreshTaskProgress(this.taskId)'));
  assert.equal(rfsBody.includes('enqueue('), false);
  assert.equal(rfsBody.includes('cancelServerTasks'), false);
  assert.equal(rfsBody.includes('resumeActive'), false);
  const indexSrc = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  assert.match(indexSrc, /onOpenServerTask/);
  assert.match(indexSrc, /'srv:'/);
  assert.match(indexSrc, /serverTid: this\.overlayArg\.slice\(4\)/);
});

// ---- round 10: dispatch everything once, then monitor read-only ----
test('round 10: COPY_CHUNK_SIZE batches group by directory and chunk only when larger than the limit', () => {
  assert.equal(planner.COPY_CHUNK_SIZE, 100);
  const entries = [];
  for (let i = 0; i < 230; i++) {
    entries.push({ relPath: 'a/f' + String(i).padStart(3, '0') + '.mp4', size: i + 1, overwrite: false, reason: '' });
  }
  entries.push({ relPath: 'b/g.mp4', size: 5, overwrite: true, reason: '' });
  const batches = planner.buildCopyBatches(entries, '/src', '/dst', planner.COPY_CHUNK_SIZE);
  assert.equal(batches.length, 4, '230 in /src/a → 100+100+30; 1 in /src/b → one batch');
  assert.deepEqual(J(batches.map((b) => b.names.length)).sort((x, y) => y - x), [100, 100, 30, 1]);
  for (const b of batches) assert.ok(b.names.length <= planner.COPY_CHUNK_SIZE);
  assert.equal(planner.countBatchFiles(batches), 231);
  const aBatches = batches.filter((b) => b.srcDir === '/src/a');
  assert.ok(aBatches.every((b) => b.dstDir === '/dst/a'));
  const bBatch = batches.find((b) => b.srcDir === '/src/b');
  assert.equal(bBatch.dstDir, '/dst/b');
  assert.deepEqual(J(bBatch.names), ['g.mp4']);
  assert.equal(bBatch.overwrite, true);
});

test('round 10: snapshot dispatch counters default to 0 and clone faithfully', () => {
  const s = models.emptySnapshot('t', 'n');
  assert.equal(s.dispatchTotal, 0);
  assert.equal(s.dispatchDone, 0);
  assert.equal(s.dispatchFailed, 0);
  s.dispatchTotal = 5;
  s.dispatchDone = 3;
  s.dispatchFailed = 2;
  const c = models.cloneSnapshot(s);
  assert.equal(c.dispatchTotal, 5);
  assert.equal(c.dispatchDone, 3);
  assert.equal(c.dispatchFailed, 2);
});

test('round 10: phase label surfaces 一次性下发 x/总数 and read-only monitoring wording', () => {
  const s = models.emptySnapshot('t', 'n');
  s.phase = 'dispatching';
  s.dispatchTotal = 12;
  s.dispatchDone = 5;
  s.dispatchFailed = 1;
  assert.match(uiUtil.phaseLabel(s), /一次性下发/);
  assert.match(uiUtil.phaseLabel(s), /6 \/ 12/);
  s.phase = 'copying';
  assert.match(uiUtil.phaseLabel(s), /监控服务器端复制进度/);
});

test('round 10: pause/stop confirm cancels server tasks; dispatch progress and 补下发 are wired (source regression)', () => {
  const progress = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(progress, /private confirmPause\(\): void/);
  // round 16: 暂停/停止二次确认文案抽到 NotificationModel 共享（App 内与通知按钮同一套语义）。
  const notifModel = fs.readFileSync(path.join(base, 'model/NotificationModel.ets'), 'utf8');
  assert.match(notifModel, /暂停并取消未完成服务器任务/);
  assert.match(notifModel, /会取消服务器上未完成的复制任务/);
  assert.match(notifModel, /停止并取消服务器任务/);
  assert.match(progress, /PAUSE_CONFIRM_POSITIVE/);
  assert.match(progress, /this\.confirmPause\(\)/);
  assert.equal(progress.includes('.onClick(() => { runtime.pauseActive(); })'), false,
    'the pause button must go through the second confirmation first');
  assert.match(progress, /this\.snap\.dispatchTotal/);
  assert.match(progress, /一次性下发 \$\{this\.snap\.dispatchDone \+ this\.snap\.dispatchFailed\} \/ \$\{this\.snap\.dispatchTotal\}/);
  assert.match(progress, /补下发未下发文件/);
  assert.match(progress, /this\.snap\.dispatchFailed > 0/);
  assert.match(progress, /下发进度 \$\{this\.snap\.dispatchDone \+ this\.snap\.dispatchFailed\} \/ \$\{this\.snap\.dispatchTotal\}/);

  const editor = fs.readFileSync(path.join(base, 'ui/TaskEditor.ets'), 'utf8');
  assert.match(editor, /并发由 OpenList 服务器决定/);
  assert.equal(/并发数（1–2）/.test(editor), false);
  assert.equal(editor.includes('numChip'), false);
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /并发由服务器决定/);
  assert.equal(tasks.includes('并发 ${task.concurrency}'), false);
});

// ---- round 11: 「上次运行未完成」横幅以服务器为准 + 忽略持久 + 恢复续跑防重复 ----
function r11run(over) {
  return Object.assign({
    runId: 'run-11', taskId: 'task-11', taskName: '第十一轮任务', serverId: '',
    startedAt: 1000, updatedAt: 1000, phase: 'copying',
    lastFile: '08.mp4', total: 152, synced: 0, skipped: 0, failed: 0
  }, over || {});
}

// 用 AppStore 源码 + 假 Preferences 做真实的「落盘 → 重开」验证。
function loadAppStoreWithPrefs(fakePrefs) {
  const cache = new Map();
  function loadOne(abs) {
    if (cache.has(abs)) return cache.get(abs).exports;
    const source = fs.readFileSync(abs, 'utf8');
    const js = ts.transpileModule(source, {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 }
    }).outputText;
    const mod = { exports: {} };
    cache.set(abs, mod);
    const context = vm.createContext({
      console, exports: mod.exports, module: mod, Map, Set, Number, Math, JSON, Array, Object, String,
      Date, Error, RegExp, Boolean, Symbol, Promise, setTimeout, clearTimeout
    });
    const req = (spec) => {
      if (spec === '@kit.ArkData') return { preferences: { getPreferences: async () => fakePrefs } };
      if (spec === '@kit.AbilityKit') return { common: {} };
      if (spec === '@kit.ArkTS') return { util: { generateRandomUUID: () => 'uuid' } };
      if (spec.startsWith('.')) {
        let p = path.resolve(path.dirname(abs), spec);
        if (!p.endsWith('.ets')) p = p + '.ets';
        if (p.endsWith('SecretStore.ets')) {
          return { SecretStore: { get: async () => '', put: async () => {}, remove: async () => {} } };
        }
        return loadOne(p);
      }
      throw new Error('unexpected import: ' + spec);
    };
    const fn = vm.runInContext('(function (exports, require, module) {\n' + js + '\n})', context);
    fn(mod.exports, req, mod);
    return mod.exports;
  }
  return loadOne(path.join(base, 'data/AppStore.ets'));
}

function r11summaries() {
  const task = r7task({ id: 'task-11' });
  const binding = r7binding({ taskId: 'task-11', tid: 'tid-11', relPath: '07.mp4',
    size: 100, srcPath: '/src/07.mp4', dstPath: '/dst' });
  const undone = [r7info({ id: 'tid-11', name: 'copy [Local](/src/07.mp4) to [Local](/dst)',
    state: 'running', progress: 99 })];
  const inProgress = serverProgress.summarizeServerSnapshot(
    serverProgress.buildServerSnapshot(task, [binding], undone, [], null, 5000).snapshot);
  const done = serverProgress.summarizeServerSnapshot(
    serverProgress.buildServerSnapshot(task, [binding], [], [r7info({ id: 'tid-11',
      name: 'copy [Local](/src/07.mp4) to [Local](/dst)', state: 'succeeded', progress: 100 })], null, 5000).snapshot);
  const missing = serverProgress.summarizeServerSnapshot(
    serverProgress.buildServerSnapshot(task, [], [], [], null, 5000).snapshot);
  return { inProgress: inProgress, done: done, missing: missing };
}

test('round 11: 服务器还在进行中 → 绝不弹「上次运行未完成」横幅，本地旧记录对账消除', () => {
  const sums = r11summaries();
  assert.equal(sums.inProgress.inProgress, true);
  assert.equal(sums.inProgress.found, true);
  const run = r11run();
  assert.equal(serverProgress.decideResume(run, [], sums.inProgress, ''), 'clear');
  assert.equal(serverProgress.resumeBannerFor(run, [], sums.inProgress, ''), null);
  // 本机引擎正在跑同一个任务 → 也不弹（哪怕服务器摘要暂时还没回来）
  assert.equal(serverProgress.decideResume(run, [], sums.inProgress, 'task-11'), 'none');
  assert.equal(serverProgress.resumeBannerFor(run, [], sums.inProgress, 'task-11'), null);
  // 服务器任务全部终态（已完成/失败）→ 以服务器为准直接清除，不提示续跑
  assert.equal(sums.done.found, true);
  assert.equal(sums.done.unfinished, 0);
  assert.equal(serverProgress.decideResume(run, [], sums.done, ''), 'clear');
  assert.equal(serverProgress.resumeBannerFor(run, [], sums.done, ''), null);
});

test('round 11: 真未完成（服务器无进行中任务 + 本地未完成记录）才弹，数字以服务器为准刷新', () => {
  const sums = r11summaries();
  const run = r11run(); // 旧快照：0 / 152，停在 08.mp4
  assert.equal(sums.missing.found, false);
  assert.equal(sums.missing.inProgress, false);
  // 还没向服务器对账（summary 为空）→ 先不弹，避免旧快照误导
  assert.equal(serverProgress.decideResume(run, [], null, ''), 'none');
  assert.equal(serverProgress.resumeBannerFor(run, [], null, ''), null);
  // 服务器无进行中任务、也没有该任务 → 真未完成 → 弹
  assert.equal(serverProgress.decideResume(run, [], sums.missing, ''), 'show');
  assert.ok(serverProgress.resumeBannerFor(run, [], sums.missing, '') !== null);
  // 对账后数据不一致 → 以服务器摘要刷新（不是旧的 0/152）
  const fromServer = { found: false, serverMissing: true, inProgress: false, unfinished: 0,
    percent: 40, currentFile: '05.mp4', synced: 4, total: 10, snapshotAt: 8888 };
  const banner = serverProgress.resumeBannerFor(run, [], fromServer, '');
  assert.ok(banner !== null);
  assert.equal(banner.synced, 4);
  assert.equal(banner.total, 10);
  assert.equal(banner.lastFile, '05.mp4');
  assert.equal(banner.updatedAt, 8888);
  // 服务器没给出可用数字（total 0）时沿用本地记录
  const kept = serverProgress.resumeBannerFor(run, [], sums.missing, '');
  assert.equal(kept.total, 152);
  assert.equal(kept.synced, 0);
});

test('round 11: 忽略按运行记录 ID 生效 —— 同一条记录永不弹，新记录仍可弹', () => {
  const sums = r11summaries();
  const run = r11run();
  assert.equal(serverProgress.decideResume(run, ['other-run'], sums.missing, ''), 'show');
  assert.equal(serverProgress.decideResume(run, [run.runId], sums.missing, ''), 'none');
  assert.equal(serverProgress.resumeBannerFor(run, [run.runId], sums.missing, ''), null);
});

test('round 11: 忽略标记按 runId 落盘，重开/轮询不再复弹 (AppStore persistence)', async () => {
  const map = {};
  const fakePrefs = {
    get: async (k, d) => (Object.prototype.hasOwnProperty.call(map, k) ? map[k] : d),
    put: async (k, v) => { map[k] = v; },
    flush: async () => {}
  };
  const { AppStore } = loadAppStoreWithPrefs(fakePrefs);
  const sums = r11summaries();
  const run = r11run();

  const first = new AppStore();
  await first.init({});
  await first.saveActiveRun(run);
  assert.equal(serverProgress.decideResume(first.activeRun, first.ignoredRunIds, sums.missing, ''), 'show');
  await first.ignoreRun(run.runId);
  await first.clearActiveRun();
  assert.equal(first.isRunIgnored(run.runId), true);

  // 重开 1：忽略标记读回来了 → 同一 runId 永不弹
  const reopened = new AppStore();
  await reopened.init({});
  assert.equal(reopened.ignoredRunIds.indexOf(run.runId) >= 0, true);
  assert.equal(reopened.isRunIgnored(run.runId), true);
  await reopened.saveActiveRun(run); // 模拟运行中轮询又把 activeRun 写回来
  assert.equal(serverProgress.decideResume(reopened.activeRun, reopened.ignoredRunIds, sums.missing, ''), 'none');
  assert.equal(serverProgress.resumeBannerFor(reopened.activeRun, reopened.ignoredRunIds, sums.missing, ''), null);

  // 重开 2：清掉的 activeRun 也没了，忽略标记仍在
  await reopened.clearActiveRun();
  const again = new AppStore();
  await again.init({});
  assert.equal(again.activeRun, null);
  assert.equal(again.isRunIgnored(run.runId), true);

  // 新的一条运行记录（新 runId）不受旧忽略标记影响 → 真未完成时仍会提示
  const fresh = r11run({ runId: 'run-12' });
  await again.saveActiveRun(fresh);
  assert.equal(serverProgress.decideResume(again.activeRun, again.ignoredRunIds, sums.missing, ''), 'show');
});

test('round 11: 横幅走 runtime.resumeHint 对账，忽略落盘，恢复续跑先查服务器 (source regression)', () => {
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /this\.resume = runtime\.resumeHint\(\)/);
  assert.equal(tasks.includes('this.resume = runtime.store.activeRun'), false);
  assert.match(tasks, /runtime\.dismissResumeHint\(runId\)/);
  const resumeIdx = tasks.indexOf('private resumeRun(): void');
  const resumeBody = tasks.slice(resumeIdx, tasks.indexOf('private dismissResume', resumeIdx));
  assert.ok(resumeBody.indexOf('runtime.consumeResumeHint()') >= 0);
  assert.ok(resumeBody.indexOf('runtime.consumeResumeHint()') < resumeBody.indexOf('this.runTask(task)'));
  // 恢复续跑走既有流程：runTask 先 probeServerInProgress 防重复，再 enqueueTask（强制扫描+一次性补下发）
  const runIdx = tasks.indexOf('private runTask(task: SyncTask): void');
  const runBody = tasks.slice(runIdx, tasks.indexOf('private enqueueTask', runIdx));
  assert.ok(runBody.indexOf('runtime.probeServerInProgress(task.id)') >= 0);
  assert.ok(runBody.indexOf('runtime.probeServerInProgress(task.id)') < runBody.indexOf('this.enqueueTask(task.id)'));
  assert.match(runBody, /confirmServerInProgress/);
  assert.match(tasks, /confirmServerInProgress\(task\.name, probe,/);
  const runGuard = fs.readFileSync(path.join(base, 'ui/RunGuard.ets'), 'utf8');
  assert.match(runGuard, /仍要续跑补提交/);
  assert.match(runGuard, /只看进度/);

  const runtimeSrc = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtimeSrc, /resumeHint\(\): ActiveRunState \| null/);
  assert.match(runtimeSrc, /resumeBannerFor\(run, this\.store\.ignoredRunIds, this\.serverSummaryFor\(run\.taskId\), this\.activeTaskId\)/);
  assert.match(runtimeSrc, /private async reconcileResumeHint\(taskId: string, snapshot: RunSnapshot\)/);
  assert.match(runtimeSrc, /async dismissResumeHint\(runId: string\)/);
  assert.match(runtimeSrc, /this\.store\.ignoreRun\(runId\)/);
  assert.equal(runtimeSrc.split('await this.reconcileResumeHint(').length - 1, 3,
    '打开/刷新、单任务刷新、运行前预检三处服务器结果都要和本地未完成记录对账');

  const store = fs.readFileSync(path.join(base, 'data/AppStore.ets'), 'utf8');
  assert.match(store, /ignoredRunIds: string\[\] = \[\]/);
  assert.match(store, /this\.prefs\.get\('ignoredRunIds', '\[\]'\)/);
  assert.match(store, /async ignoreRun\(runId: string\)/);
  assert.match(store, /this\.prefs\.put\('ignoredRunIds', JSON\.stringify\(this\.ignoredRunIds\)\)/);
});

// --- round 12: 进行中任务按钮 + 桌面卡片改版 ---

test('round 12: 服务器进行中 → 状态「执行中」，主按钮 查看进度（不误触重复下发）', () => {
  const task = { id: 't', serverId: 's', name: 'n', enabled: true, sourcePath: '/a', targetPath: '/b',
    deleteExtra: false, whitelistMode: false, whitelistExts: [], blacklistExts: [], concurrency: 1,
    sizeMismatch: 'skip', maxRetries: 0, createdAt: 1, lastRunAt: 0, lastRunResult: '' };
  const stopped = Object.assign({}, task, { lastRunResult: 'stopped' });
  // 服务器对账还有进行中复制任务 → 执行中（覆盖本地「上次已停止」）
  assert.equal(uiUtil.taskStatusKey(stopped, false, false, false, false, true), 'server');
  assert.equal(uiUtil.taskStatusLabel(stopped, false, false, false, false, true), '执行中');
  assert.equal(uiUtil.taskStatusColor('server'), uiUtil.taskStatusColor('running'));
  // 没有服务器进行中 → 还是原来的 上次已停止 / 空闲
  assert.equal(uiUtil.taskStatusLabel(stopped, false, false, false, false, false), '上次已停止');
  assert.equal(uiUtil.taskStatusLabel(task, false, false, false, false, false), '空闲');
  // 本机正在跑 / 排队 优先于服务器对账
  assert.equal(uiUtil.taskStatusKey(stopped, true, false, false, false, true), 'running');
  assert.equal(uiUtil.taskStatusKey(stopped, false, true, false, false, true), 'queued');
  // 主按钮：有进行中（本机或服务器）→ 查看进度；无进行中 → 运行
  assert.equal(uiUtil.taskPrimaryAction(false, true), 'progress');
  assert.equal(uiUtil.taskPrimaryAction(true, false), 'progress');
  assert.equal(uiUtil.taskPrimaryAction(false, false), 'run');
});

test('round 12: 任务卡在服务器进行中时 徽标执行中 + 主按钮查看进度 + 运行是次要且走防重复确认 (source)', () => {
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /taskStatusLabel\(task, this\.runningId === task\.id, this\.queuePosition\(task\.id\) > 0,\s*this\.isPausedFor\(task\), this\.isStoppingFor\(task\), this\.badgeActive\(task\.id\)\)/);
  assert.match(tasks, /taskStatusKey\(task, this\.runningId === task\.id, this\.queuePosition\(task\.id\) > 0,\s*this\.isPausedFor\(task\), this\.isStoppingFor\(task\), this\.badgeActive\(task\.id\)\)/);
  assert.match(tasks, /taskPrimaryAction\(this\.runningId === task\.id, this\.badgeActive\(task\.id\)\)/);
  assert.match(tasks, /if \(this\.primaryAction\(task\) === 'progress'\)/);
  assert.match(tasks, /Text\('查看进度'\)/);
  assert.match(tasks, /Button\('运行'\)/);
  assert.match(tasks, /accessibilityText\('运行（服务器已有任务，点按会先确认）'\)/);
  // 次要「运行」按钮 → runTask → probeServerInProgress → confirmServerInProgress（不直接 enqueue）
  const btnIdx = tasks.indexOf("Button('运行')");
  const btnBody = tasks.slice(btnIdx, tasks.indexOf('Button()', btnIdx));
  assert.ok(btnBody.indexOf('this.runTask(task)') >= 0);
  assert.equal(btnBody.includes('enqueueTask'), false);
  const runIdx = tasks.indexOf('private runTask(task: SyncTask): void');
  const runBody = tasks.slice(runIdx, tasks.indexOf('private enqueueTask', runIdx));
  assert.ok(runBody.indexOf('probeServerInProgress(task.id)') >= 0);
  assert.ok(runBody.indexOf('confirmServerInProgress') > runBody.indexOf('probeServerInProgress(task.id)'));
  assert.ok(runBody.indexOf('this.enqueueTask(task.id)') > runBody.indexOf('confirmServerInProgress'));
});

test('round 12: 桌面卡片 左进度 / 右任务栏 数据绑定来源 (source)', () => {
  const store = fs.readFileSync(path.join(base, 'data/FormStore.ets'), 'utf8');
  assert.match(store, /static readProgress\(ctx: common\.Context\): WidgetProgressInput\[\]/);
  assert.match(store, /static upsertProgress\(ctx: common\.Context, entry: WidgetProgressInput\)/);
  assert.match(store, /static clearProgress\(ctx: common\.Context, taskId: string\)/);
  assert.match(store, /const tasks: WidgetTaskInput\[\] = FormStore\.readTasks\(ctx\)/);
  assert.match(store, /const progress: WidgetProgressInput\[\] = FormStore\.readProgress\(ctx\)/);
  assert.match(store, /buildWidgetCard\(\{\s*dimension: dimension, tasks: tasks, progress: progress, live: live, now: Date\.now\(\), refresh: refresh\s*\}\)/);

  const runtime = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtime, /private recordCardProgress\(taskId: string, snapshot: RunSnapshot\)/);
  assert.equal(runtime.split('this.recordCardProgress(').length - 1, 3,
    'refreshAllTaskProgress / refreshTaskProgress / probeServerInProgress 三处查询后都写入卡片进度');
  assert.match(runtime, /FormBridge\.refreshAllAfterQuery\(this\.context\)/);
  assert.match(runtime, /FormBridge\.publishLive\(this\.context, snapshot\.taskId, snapshot\.phase, snapshot\.percent, file,\s*snapshot\.paused, snapshot\.synced, snapshot\.total, snapshot\.etaAt, snapshot\.etaSeconds\)/);

  const bridge = fs.readFileSync(path.join(base, 'ui/FormBridge.ets'), 'utf8');
  assert.match(bridge, /static recordProgress\(ctx: common\.Context, entry: WidgetProgressInput\)/);
  assert.match(bridge, /FormStore\.upsertProgress\(ctx, entry\)/);
  assert.match(bridge, /static async refreshAllAfterQuery/);
  assert.match(bridge, /FormStore\.clearProgress\(ctx, taskId\)/);

  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  assert.match(card, /@LocalStorageProp\('leftPercent'\)/);
  assert.match(card, /@LocalStorageProp\('leftCountText'\)/);
  assert.match(card, /@LocalStorageProp\('leftFileText'\)/);
  assert.match(card, /@LocalStorageProp\('leftEtaText'\)/);
  assert.match(card, /@LocalStorageProp\('taskRowsJson'\)/);
  assert.match(card, /@LocalStorageProp\('updatedText'\)/);
  assert.match(card, /ForEach\(this\.rows\(\),/);
});

test('round 12: 卡片运行按钮走 App 防重复确认，卡片绝不直接下发; 点进度只读 (source)', () => {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  // 不再有 call 直通 / molisyncRunTask 后门
  assert.equal(card.includes("action: 'call'"), false);
  assert.equal(card.includes('molisyncRunTask'), false);
  // 左进度区 & 栏身 → 只读动作；运行按钮才是 run
  const tapLeft = card.slice(card.indexOf('private tapLeft()'), card.indexOf('private tapRow('));
  assert.match(tapLeft, /molisyncCardAction: 'progress'/);
  assert.equal(tapLeft.includes("'run'"), false);
  const tapRow = card.slice(card.indexOf('private tapRow('), card.indexOf('private tapRun('));
  assert.match(tapRow, /molisyncCardAction: 'open'/);
  assert.equal(tapRow.includes("'run'"), false);
  const tapRun = card.slice(card.indexOf('private tapRun('), card.indexOf('@Builder'));
  assert.match(tapRun, /molisyncCardAction: 'run'/);
  assert.equal(card.includes('runtime.enqueue'), false);

  const index = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  // 只读分支：progress/open/detail → 打开详情后直接 return，不运行
  const roIdx = index.indexOf("if (action === 'progress' || action === 'open' || action === 'detail')");
  assert.ok(roIdx >= 0);
  const roBlock = index.slice(roIdx, index.indexOf('if (taskId.length === 0) return;', roIdx));
  assert.match(roBlock, /this\.overlayName = 'progress'/);
  assert.equal(roBlock.includes('enqueue'), false);
  assert.equal(roBlock.includes('requestCardRun'), false);
  // run 分支 → requestCardRun → probeServerInProgress → confirmServerInProgress → 才 enqueue
  assert.match(index, /private requestCardRun\(task: SyncTask\): void/);
  const reqIdx = index.indexOf('private requestCardRun(task: SyncTask): void');
  const reqBody = index.slice(reqIdx, index.indexOf('private onCardRequest', reqIdx));
  assert.ok(reqBody.indexOf('runtime.probeServerInProgress(task.id)') >= 0);
  assert.ok(reqBody.indexOf('confirmServerInProgress(task.name, probe') > reqBody.indexOf('runtime.probeServerInProgress(task.id)'));
  assert.ok(reqBody.indexOf('runtime.enqueue(task.id)') > reqBody.indexOf('confirmServerInProgress(task.name, probe'));
  // consumeCardRequest 自己绝不直接 enqueue
  const consume = index.slice(index.indexOf('private consumeCardRequest(): void'), index.indexOf('private requestCardRun'));
  assert.equal(consume.includes('runtime.enqueue'), false);

  const ability = fs.readFileSync(path.join(base, 'entryability/EntryAbility.ets'), 'utf8');
  const ecIdx = ability.indexOf('private enqueueCardTask(taskId: string): void');
  const ecBody = ability.slice(ecIdx, ability.indexOf('onDestroy', ecIdx));
  assert.equal(ecBody.includes('runtime.enqueue(taskId)'), false, '卡片 call 后门也不再直接入队');
  assert.match(ecBody, /molisyncCardAction: 'run', molisyncCardTaskId: taskId/);
});

test('round 12→19→22: 版本升 0.3.6（versionCode 100020）', () => {
  const app = fs.readFileSync(path.join(__dirname, '../AppScope/app.json5'), 'utf8');
  assert.match(app, /"versionName": "0\.3\.6"/);
  assert.match(app, /"versionCode": 100020/);
  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /0\.3\.6（versionCode 100020）/);
});

// ============================================================================
// Round 13: 桌面卡片右下角「手动刷新」按钮 (0.2.1)
// ============================================================================
const cardRefresh = loadTree('widget/CardRefresh');

function r13Task(patch = {}) {
  return Object.assign({
    id: 't1', serverId: 's1', name: '电影备份', enabled: true,
    sourcePath: '/src', targetPath: '/dst', deleteExtra: false,
    whitelistMode: false, whitelistExts: [], blacklistExts: [],
    concurrency: 1, sizeMismatch: 'overwrite', maxRetries: 0,
    createdAt: 1, lastRunAt: 0, lastRunResult: ''
  }, patch);
}
function r13Info(patch = {}) {
  return Object.assign({
    id: 'tid-1', name: 'copy [Local](/src/07.mp4) to [Local](/dst)', state: 'running',
    status: '40%', progress: 40, totalBytes: 100, error: '', startTime: ''
  }, patch);
}

test('round 13: widget card exposes manual refresh state for 2x2 AND 4x2 (idle / refreshing disabled / failed)', () => {
  const idle = widget.buildWidgetCard(wInput({ dimension: '2*2' }));
  assert.equal(idle.refreshState, 'idle');
  assert.equal(idle.refreshText, '刷新');
  assert.equal(idle.refreshDisabled, '0');
  assert.equal(idle.refreshNoticeText, '');
  const wide = widget.buildWidgetCard(wInput({ dimension: '4*2' }));
  assert.equal(wide.refreshState, 'idle');
  assert.equal(wide.refreshText, '刷新');
  assert.equal(wide.refreshDisabled, '0');

  // 刷新中：按钮文案「刷新中…」+ 禁用
  const refreshing = widget.buildWidgetCard(wInput({
    refresh: { state: 'refreshing', startedAt: 1000, finishedAt: 0 }, now: 1100
  }));
  assert.equal(refreshing.refreshState, 'refreshing');
  assert.equal(refreshing.refreshText, '刷新中…');
  assert.equal(refreshing.refreshDisabled, '1');
  assert.ok(refreshing.refreshNoticeText.indexOf('正在更新') >= 0);

  // 失败：旧进度原样保留（不清零、不变空闲），标注「更新失败 HH:mm」，更新时间仍是上次成功查询时刻
  const failedAt = 1700000060000;
  const failed = widget.buildWidgetCard(wInput({
    tasks: [wTask()],
    progress: [wProg({ percent: 6, synced: 6, total: 114, currentFile: '05.mp4', snapshotAt: 5000 })],
    refresh: { state: 'failed', startedAt: 0, finishedAt: failedAt }, now: failedAt + 1000
  }));
  assert.equal(failed.refreshState, 'failed');
  assert.equal(failed.refreshNoticeText, '更新失败 ' + widget.formatClock(failedAt));
  assert.equal(failed.leftStateKey, 'live');
  assert.equal(failed.leftPercent, '6');
  assert.equal(failed.leftCountText, '6/114');
  assert.equal(failed.leftFileText, '05.mp4');
  assert.equal(failed.updatedAt, '5000');
  assert.equal(failed.refreshDisabled, '0'); // 可再次点刷新
  assert.equal(widget.refreshFailText(0), '更新失败');
  assert.equal(widget.refreshFailText(failedAt), '更新失败 ' + widget.formatClock(failedAt));
});

test('round 13: 刷新中防连点 guard — blocks a second tap, allows after failed / stale', () => {
  const refreshing = { state: 'refreshing', startedAt: 1000, finishedAt: 0 };
  assert.equal(widget.cardRefreshShouldSkip(refreshing, 1001), true);
  assert.equal(widget.cardRefreshShouldSkip(refreshing, 1000 + widget.CARD_REFRESH_STALE_MS - 1), true);
  assert.equal(widget.cardRefreshShouldSkip(refreshing, 1000 + widget.CARD_REFRESH_STALE_MS), false); // 卡死兜底
  assert.equal(widget.cardRefreshShouldSkip(null, 1001), false);
  assert.equal(widget.cardRefreshShouldSkip(widget.idleRefreshState(), 1001), false);
  assert.equal(widget.cardRefreshShouldSkip({ state: 'failed', startedAt: 0, finishedAt: 5 }, 1001), false);
});

test('round 13: card refresh builds per-task progress (percent / synced / total / currentFile / eta / snapshotAt)', () => {
  const now = 6000;
  const fresh = cardRefresh.buildCardRefreshProgress([r13Task()], [], new Map(), [r13Info()], [], now);
  assert.equal(fresh.length, 1);
  assert.equal(fresh[0].taskId, 't1');
  assert.equal(fresh[0].inProgress, true);
  assert.equal(fresh[0].percent, 40);
  assert.equal(fresh[0].total, 1);
  assert.equal(fresh[0].currentFile, '07.mp4');
  assert.equal(fresh[0].snapshotAt, now);
  assert.ok(fresh[0].etaAt > 0);

  // 合并：同 taskId 覆盖；其它任务保留
  const merged = cardRefresh.mergeCardRefreshProgress(
    [wProg({ taskId: 'other', percent: 99 }), wProg({ percent: 6, synced: 6, total: 114, currentFile: '05.mp4' })],
    fresh);
  assert.equal(merged.length, 2);
  assert.equal(merged.find((p) => p.taskId === 't1').percent, 40);
  assert.equal(merged.find((p) => p.taskId === 't1').currentFile, '07.mp4');
  assert.equal(merged.find((p) => p.taskId === 'other').percent, 99);
  assert.equal(cardRefresh.progressChanged(wProg(), fresh[0]), true);
  assert.equal(cardRefresh.progressChanged(fresh[0], fresh[0]), false);
});

test('round 13: performCardRefresh reads token via dep, queries undone+done (parallel), all-or-nothing', async () => {
  const seen = [];
  const deps = {
    tokenFor: async (credentialId) => { seen.push('token:' + credentialId); return randomUUID(); },
    listTasks: async (address, token, action) => {
      seen.push('list:' + action);
      if (action === 'undone') return [r13Info()];
      return [];
    }
  };
  const source = {
    tasks: [r13Task()],
    servers: [{ id: 's1', name: 'srv', address: 'http://127.0.0.1:5244', credentialId: 'cred-1', createdAt: 1 }],
    bindings: [], snapshots: new Map()
  };
  const fresh = await cardRefresh.performCardRefresh(source, deps, 6000);
  assert.equal(fresh.length, 1);
  assert.equal(fresh[0].percent, 40);
  assert.deepEqual(seen.slice(0, 1), ['token:cred-1']);
  assert.deepEqual(seen.slice(1).sort(), ['list:done', 'list:undone']);
  assert.equal(seen.length, 3, 'exactly one token read and two listTasks per server');

  // 任一请求失败 → 整体 reject（调用方保留旧数据并标「更新失败 HH:mm」）
  const badDeps = {
    tokenFor: async () => randomUUID(),
    listTasks: async (address, token, action) => { throw new Error('network down'); }
  };
  await assert.rejects(() => cardRefresh.performCardRefresh(source, badDeps, 6000));
});

test('round 13: 卡片刷新按钮在右下角（2x2 + 4x2 都有）、message 事件不拉起 App 不触发运行 (source)', () => {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  assert.match(card, /@LocalStorageProp\('refreshText'\)/);
  assert.match(card, /@LocalStorageProp\('refreshDisabled'\)/);
  assert.match(card, /@LocalStorageProp\('refreshNoticeText'\)/);

  assert.match(card, /this\.cardLayout\(this\.isCompact\(\)\)/);
  const column = card.slice(card.indexOf('taskColumn(compact: boolean)'), card.indexOf('cardLayout(compact: boolean)'));
  assert.ok(column.indexOf('Text(`任务') < column.indexOf('List()'));
  assert.ok(column.indexOf('List()') < column.indexOf('this.refreshBar(compact)'));
  const bar = card.slice(card.indexOf('refreshBar(compact: boolean)'), card.indexOf('leftBlock(compact: boolean)'));
  assert.ok(bar.indexOf('this.refreshButton(compact)') > bar.indexOf('this.refreshNoticeTextItem(false)'));
  assert.match(bar, /justifyContent\(FlexAlign.End\)\.alignItems\(VerticalAlign.Center\)/);

  // 点击 → postCardAction message（只到 FormExtensionAbility），不是 router / call，不含 enqueue
  const tap = card.slice(card.indexOf('private tapRefresh()'), card.indexOf('refreshButton(compact: boolean)'));
  assert.match(tap, /action: 'message'/);
  assert.match(tap, /molisyncCardEvent: 'refresh'/);
  assert.equal(tap.includes("action: 'router'"), false);
  assert.equal(tap.includes("action: 'call'"), false);
  assert.equal(tap.includes('enqueue'), false);
  // 刷新中禁用 + 防连点
  assert.match(card, /\.enabled\(this\.refreshDisabled !== '1'\)/);
  assert.match(card, /if \(this\.refreshDisabled === '1'\) return;/);
});

test('round 13: onFormEvent 手动刷新只读查服务器；失败保留旧数据；token 不进日志/卡片；无定时刷新 (source)', () => {
  const ability = fs.readFileSync(path.join(base, 'entryformability/EntryFormAbility.ets'), 'utf8');
  assert.match(ability, /if \(event === 'refresh'\) \{/);
  assert.match(ability, /this\.startManualRefresh\(formId\)/);

  // 同步落盘「刷新中」→ 再 push → 才 await 网络（防连点）
  const start = ability.slice(ability.indexOf('private startManualRefresh'), ability.indexOf('private async completeManualRefresh'));
  assert.ok(start.indexOf('cardRefreshShouldSkip(state, now)') >= 0);
  assert.ok(start.indexOf('FormStore.writeRefreshState(this.context, started)') >= 0);
  assert.ok(start.indexOf('this.pushAll(formId)') > start.indexOf('FormStore.writeRefreshState(this.context, started)'));

  // 只查 OpenList：performCardRefresh + SecretStore.get；不 startAbility / 不入队 / 不复制
  assert.match(ability, /performCardRefresh\(source, deps, Date\.now\(\)\)/);
  assert.match(ability, /SecretStore\.get\(credentialId\)/);
  assert.equal(ability.includes('startAbility'), false);
  assert.equal(ability.includes('enqueue('), false);
  assert.equal(ability.includes('/api/fs/copy'), false);

  // 失败：写 failed（含 finishedAt），绝不清空旧进度
  const complete = ability.slice(ability.indexOf('private async completeManualRefresh'), ability.indexOf('private pushAll'));
  assert.match(complete, /state: 'failed'/);
  assert.equal(complete.includes('clearProgress'), false);
  assert.equal(complete.includes('clearLive'), false);

  // token 不外泄：hilog 行不含 token；卡片模型 / UI 都没有 token 字段
  for (const line of ability.split('\n').filter((l) => l.includes('hilog.'))) {
    assert.equal(line.toLowerCase().includes('token'), false);
  }
  const model = fs.readFileSync(path.join(base, 'widget/WidgetModel.ets'), 'utf8');
  assert.equal(model.toLowerCase().includes('token'), false);
  assert.equal(fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8').toLowerCase().includes('token'), false);

  // 无自动定时刷新 / 后台轮询 / 保活
  const cfg = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/profile/form_config.json'), 'utf8'));
  assert.equal(cfg.forms[0].updateEnabled, false);
  assert.equal(cfg.forms[0].updateDuration, 0);
  assert.equal(cfg.forms[0].scheduledUpdateTime, undefined);
  const moduleSrc = fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8');
  assert.equal(moduleSrc.includes('KEEP_BACKGROUND_RUNNING'), false);
  const store = fs.readFileSync(path.join(base, 'data/FormStore.ets'), 'utf8');
  for (const src of [ability, store]) {
    for (const forbidden of ['setFormNextRefreshTime', 'WorkScheduler', 'workScheduler', 'backgroundTaskManager', 'setInterval', 'setTimeout']) {
      assert.equal(src.includes(forbidden), false, 'must not contain ' + forbidden);
    }
  }
  assert.equal(cardSrcHasPolling(), false);
});

function cardSrcHasPolling() {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  return card.includes('setInterval') || card.includes('setTimeout');
}

// ============================================================================
// Round 13 验收修复：过时文案 + 刷新按钮点按区（几何）
// ============================================================================
test('round 13 fix: 设置页 / entry/src/main 无「30 分钟 / 定时兜底刷新」过时文案（只手动刷新）', () => {
  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.equal(settings.includes('30 分钟'), false);
  assert.equal(settings.includes('30分钟'), false);
  assert.equal(settings.includes('定时兜底刷新'), false);
  assert.equal(/另有\s*\d+\s*分钟/.test(settings), false);
  assert.ok(settings.includes('卡片只在点右下角刷新按钮或打开 App 同步时更新'));
  assert.ok(settings.includes('无自动后台刷新'));
  assert.match(settings, /无自动后台刷新\s*\/\s*定时兜底/);

  // 全量扫描 entry/src/main（ets/json/json5）：不应再有「30 分钟…定时/兜底」式过时用户文案
  const hits = [];
  const walk = (dir) => {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, ent.name);
      if (ent.isDirectory()) walk(p);
      else if (/\.(ets|json|json5)$/.test(ent.name)) {
        const src = fs.readFileSync(p, 'utf8');
        if (/30\s*分钟[^\n]{0,20}(定时|兜底)|定时兜底刷新/.test(src)) hits.push(path.relative(path.join(__dirname, '..'), p));
      }
    }
  };
  walk(path.join(__dirname, '../entry/src/main'));
  assert.deepEqual(hits, []);
});

test('round 13→23: 刷新药丸独立于列表，40vp 热区居中扩展且由底栏预留', () => {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  const btn = card.slice(card.indexOf('refreshButton(compact: boolean)'), card.indexOf('refreshBar(compact: boolean)'));
  assert.ok(btn.length > 0, 'refreshButton builder found');

  assert.match(btn, /\.fontSize\(compact \? 12 : 13\)/);
  assert.match(btn, /\.width\('100%'\)\.height\(this\.rightSpec\(\)\.refreshHeight\)/);
  assert.match(btn, /\.width\(this\.rightSpec\(\)\.refreshWidth\)\.height\(this\.rightSpec\(\)\.refreshTouchHeight\)\s*\.padding\(0\)\s*\.backgroundColor\(Color\.Transparent\)/);
  assert.doesNotMatch(btn, /\.responseRegion/);
  assert.match(card, /height\(this\.rightSpec\(\)\.stackedNoticeHeight \+ this\.rightSpec\(\)\.refreshTouchHeight\)/);
  assert.match(card, /private refreshNotice\(compact: boolean\)[\s\S]*?失败 \$\{this\.refreshNoticeText\.slice\(clockStart \+ 1\)\}/);
});

// ============================================================================
// Round 14: 桌面卡片手动刷新 = 「本次运行」口径（不重建历史）+ 失败反馈 + 诊断 (0.2.2)
// ============================================================================

function r14Info(id, rel, state, progress, startTime) {
  return {
    id: id, name: `copy [Local](/src/${rel}) to [Local](/dst)`, state: state,
    status: progress + '%', progress: progress, totalBytes: 100, error: '', startTime: startTime
  };
}

test('round 14: 卡片刷新按本次运行 ID 集合查状态 —— 总数固定本次下发数 114，不被历史撑到 278', () => {
  const now = Date.parse('2026-12-24T22:00:00Z');
  const startedAt = now - 3600 * 1000;
  const done = [];
  const undone = [];
  const tids = [];
  // 历史 164 个已完成复制任务（同一个源/目标根目录，但属于以前的运行）
  for (let i = 0; i < 164; i++) done.push(r14Info('hist-' + i, 'old/' + i + '.mp4', 'succeeded', 100, '2026-12-23T10:00:00Z'));
  // 本次运行：下发 114 个（ID 集合 = tids）；9 个已完成，105 个还在服务器上未完成
  for (let i = 0; i < 114; i++) {
    const id = 'cur-' + i;
    tids.push(id);
    if (i < 9) done.push(r14Info(id, 'new/' + i + '.mp4', 'succeeded', 100, '2026-12-24T21:10:00Z'));
    else undone.push(r14Info(id, 'new/' + i + '.mp4', 'running', 0, '2026-12-24T21:10:00Z'));
  }
  const task = r13Task({ id: 't1' });
  const scope = { taskId: 't1', runId: 'run-1', serverId: 's1', startedAt: startedAt, endedAt: 0, dispatchTotal: 114, tids: tids };

  // 旧口径（全量重建）会把 164 条历史也算进来 → 278（就是用户看到的错误口径）
  const legacy = serverProgress.buildServerSnapshot(task, [], undone, done, null, now).snapshot;
  assert.equal(legacy.total, 278);

  // 第十四轮：本次运行口径 → 总数=本次下发数 114，已完成 9 → 8%
  const scoped = serverProgress.buildRunScopedSnapshot(task, scope, [], undone, done, null, now);
  assert.equal(scoped.snapshot.total, 114);
  assert.equal(scoped.snapshot.synced, 9);
  assert.equal(scoped.snapshot.percent, 8);
  assert.equal(scoped.snapshot.serverMissing, false);
  assert.equal(scoped.byTid, 114);
  assert.equal(scoped.byPath, 0);

  // 卡片刷新用同一个口径 → 写回的数据也是 114 分制
  const scopeMap = new Map();
  scopeMap.set('t1', scope);
  const fresh = cardRefresh.buildCardRefreshProgress([task], [], new Map(), undone, done, now, scopeMap);
  assert.equal(fresh.length, 1);
  assert.equal(fresh[0].total, 114);
  assert.equal(fresh[0].synced, 9);
  assert.equal(fresh[0].percent, 8);
  assert.equal(fresh[0].snapshotAt, now);

  // 详情同口径：同样的 scope → 同样的 total/synced/percent
  const detail = serverProgress.buildRunScopedSnapshot(task, scope, [], undone, done, null, now).snapshot;
  assert.equal(detail.total, fresh[0].total);
  assert.equal(detail.synced, fresh[0].synced);
  assert.equal(detail.percent, fresh[0].percent);
});

test('round 14: ID 丢失 → 按源/目标路径 + 本次运行时间窗匹配，时间窗外的历史任务不算', () => {
  const now = Date.parse('2026-12-24T22:00:00Z');
  const scope = { taskId: 't1', runId: 'run-2', serverId: 's1', startedAt: now - 3600 * 1000, endedAt: 0,
    dispatchTotal: 3, tids: [] };
  const done = [];
  for (let i = 0; i < 5; i++) done.push(r14Info('hist-' + i, 'old/' + i + '.mp4', 'succeeded', 100, '2026-12-23T10:00:00Z'));
  // 本次运行 3 个：2 个在 done、1 个在 undone（startTime 都在本次运行时间窗内）
  done.push(r14Info('new-a', 'new/a.mp4', 'succeeded', 100, '2026-12-24T21:20:00Z'));
  done.push(r14Info('new-b', 'new/b.mp4', 'succeeded', 100, '2026-12-24T21:20:00Z'));
  const undone = [r14Info('new-c', 'new/c.mp4', 'running', 30, '2026-12-24T21:20:00Z')];
  // 没有 startTime 的任务不能凭路径被算进来
  done.push(r14Info('no-time', 'new/d.mp4', 'succeeded', 100, ''));
  const res = serverProgress.buildRunScopedSnapshot(r13Task(), scope, [], undone, done, null, now);
  assert.equal(res.byPath, 3);
  assert.equal(res.snapshot.total, 3);
  assert.equal(res.snapshot.synced, 2);
  assert.equal(res.snapshot.items.length, 3);
  assert.deepEqual(J(res.snapshot.items.map(i => i.relPath).sort()), ['new/a.mp4', 'new/b.mp4', 'new/c.mp4']);
  assert.equal(res.snapshot.percent, Math.round((2 + 0.3) / 3 * 100));

  // 时间窗全在外面 → 一个都不算（serverMissing），不会偷偷用历史任务
  const staleScope = { taskId: 't1', runId: 'run-3', serverId: 's1', startedAt: now - 3600 * 1000,
    endedAt: now - 3000 * 1000, dispatchTotal: 3, tids: [] };
  const none = serverProgress.buildRunScopedSnapshot(r13Task(), staleScope, [], undone, done, null, now);
  assert.equal(none.found, false);
  assert.equal(none.snapshot.serverMissing, true);

  // 带 startTime 的本次运行任务若 ID 在 tids 里仍然按 ID 命中（不依赖时间窗）
  const byId = serverProgress.buildRunScopedSnapshot(r13Task(),
    { taskId: 't1', runId: 'run-4', serverId: 's1', startedAt: now - 3600 * 1000, endedAt: 0, dispatchTotal: 1,
      tids: ['new-c'] }, [], undone, done, null, now);
  assert.equal(byId.byTid, 1);
  assert.equal(byId.snapshot.total, 1);
});

test('round 14: 无任务（serverMissing）不算成功 —— 不写回「只改 snapshotAt」的条目（时间戳不单独更新冒充成功）', () => {
  const now = 6000;
  const ph = models.emptySnapshot('t1', '电影');
  ph.serverDriven = true; ph.percent = 8; ph.synced = 9; ph.total = 114; ph.snapshotAt = 5000;
  ph.dispatchTotal = 114; ph.startedAt = 1000;

  // 旧代码路径：buildServerSnapshot 找不到任务 → cloneSnapshot(placeholder) 但 snapshotAt=now
  // → 卡片上「更新时间」变了、数字还是 8% 9/114（正是用户截图的现象）。
  const legacyMissing = serverProgress.buildServerSnapshot(r13Task(), [], [], [], ph, now).snapshot;
  assert.equal(legacyMissing.serverMissing, true);
  assert.equal(legacyMissing.snapshotAt, now);
  assert.equal(legacyMissing.percent, 8);

  // 第十四轮：serverMissing → buildCardRefreshProgress 直接跳过，不产生新条目（snapshotAt 不会变 now）
  const snaps = new Map(); snaps.set('t1', ph);
  const scopes = new Map();
  scopes.set('t1', { taskId: 't1', runId: 'r', serverId: 's1', startedAt: now - 3600000, endedAt: 0, dispatchTotal: 114, tids: ['tid-x'] });
  const fresh = cardRefresh.buildCardRefreshProgress([r13Task()], [], snaps, [], [], now, scopes);
  assert.equal(fresh.length, 0);

  // 旧进度原样（updatedAt 仍是上次成功查询的 5000，不会被改成 6000）
  const card = widget.buildWidgetCard(wInput({
    tasks: [wTask()], progress: [wProg({ percent: 8, synced: 9, total: 114, snapshotAt: 5000 })], now: 6000
  }));
  assert.equal(card.updatedAt, '5000');
  assert.equal(card.leftPercent, '8');
  assert.equal(card.leftCountText, '9/114');
});

test('round 14: 失败原因分类（连不上 / 登录失效 / 无任务）+ 失败保留旧数据 + 成功提示条数', () => {
  assert.equal(cardRefresh.classifyCardRefreshError({ kind: 'network' }), 'network');
  assert.equal(cardRefresh.classifyCardRefreshError({ kind: 'timeout' }), 'network');
  assert.equal(cardRefresh.classifyCardRefreshError({ kind: 'auth' }), 'auth');
  assert.equal(cardRefresh.classifyCardRefreshError({ kind: 'http', code: 401 }), 'auth');
  assert.equal(cardRefresh.classifyCardRefreshError(new Error('无法读取安全凭证，请重新编辑服务器并填写 Token')), 'auth');
  assert.equal(cardRefresh.classifyCardRefreshError(new Error('something odd')), 'unknown');

  assert.equal(widget.refreshReasonLabel('network'), '连不上');
  assert.equal(widget.refreshReasonLabel('auth'), '登录失效');
  assert.equal(widget.refreshReasonLabel('no_task'), '无任务');
  assert.equal(widget.refreshReasonLabel(''), '');

  const failedAt = 1700000060000;
  const netFail = widget.buildWidgetCard(wInput({
    tasks: [wTask()],
    progress: [wProg({ percent: 8, synced: 9, total: 114, currentFile: '09.mp4', snapshotAt: 5000 })],
    refresh: { state: 'failed', startedAt: 0, finishedAt: failedAt, reason: 'network', count: 0 }, now: failedAt + 1000
  }));
  assert.equal(netFail.refreshState, 'failed');
  assert.equal(netFail.refreshNoticeText, '更新失败·连不上 ' + widget.formatClock(failedAt));
  assert.equal(netFail.leftPercent, '8');
  assert.equal(netFail.leftCountText, '9/114');
  assert.equal(netFail.leftFileText, '09.mp4');
  assert.equal(netFail.updatedAt, '5000');

  const authFail = widget.buildWidgetCard(wInput({ refresh: { state: 'failed', startedAt: 0, finishedAt: failedAt, reason: 'auth' } }));
  assert.ok(authFail.refreshNoticeText.indexOf('登录失效') >= 0);
  const noTask = widget.buildWidgetCard(wInput({ refresh: { state: 'failed', startedAt: 0, finishedAt: failedAt, reason: 'no_task' } }));
  assert.ok(noTask.refreshNoticeText.indexOf('无任务') >= 0);

  const ok = widget.buildWidgetCard(wInput({ refresh: { state: 'success', startedAt: 0, finishedAt: failedAt, reason: '', count: 2 } }));
  assert.equal(ok.refreshState, 'success');
  assert.equal(ok.refreshNoticeText, '已更新 2 条');
  assert.equal(ok.refreshDisabled, '0');
  const refreshing = widget.buildWidgetCard(wInput({ refresh: { state: 'refreshing', startedAt: 1000, finishedAt: 0 } }));
  assert.equal(refreshing.refreshText, '刷新中…');
  assert.equal(refreshing.refreshDisabled, '1');
});

test('round 14: 过期的本机 live 不再挡住刷新（progress 更新时以服务器为准）', () => {
  const stale = widget.buildWidgetCard(wInput({
    progress: [wProg({ percent: 70, synced: 193, total: 278, snapshotAt: 6000 })],
    live: { taskId: 't1', phase: 'copying', percent: 8, currentFile: '09.mp4', paused: false, updatedAt: 5000, synced: 9, total: 114 },
    now: 6100
  }));
  assert.equal(stale.leftPercent, '70');
  assert.equal(stale.leftCountText, '193/278');
  assert.equal(stale.leftStateText, '服务器端同步中');

  const freshLive = widget.buildWidgetCard(wInput({
    progress: [wProg({ percent: 70, synced: 193, total: 278, snapshotAt: 5000 })],
    live: { taskId: 't1', phase: 'copying', percent: 8, currentFile: '09.mp4', paused: false, updatedAt: 7000, synced: 9, total: 114 },
    now: 6100
  }));
  assert.equal(freshLive.leftPercent, '8');

  // 写服务器进度时清掉旧 live（卡片刷新 + App 查询双路径）
  const store = fs.readFileSync(path.join(base, 'data/FormStore.ets'), 'utf8');
  const apply = store.slice(store.indexOf('static applyRefreshProgress'), store.indexOf('static readRefreshDiag'));
  assert.ok(apply.indexOf('clearLive') >= 0);
  const bridge = fs.readFileSync(path.join(base, 'ui/FormBridge.ets'), 'utf8');
  assert.match(bridge, /FormStore\.clearLive\(ctx, entry\.taskId\)/);
});

test('round 14: 诊断 —— 最近一次卡片刷新（时间 + 成功条数 / 失败原因）可在设置与操作日志看到，不含 token/地址', () => {
  const store = fs.readFileSync(path.join(base, 'data/FormStore.ets'), 'utf8');
  assert.match(store, /static readRefreshDiag\(ctx: common\.Context\): CardRefreshDiag \| null/);
  assert.match(store, /static writeRefreshDiag\(ctx: common\.Context, diag: CardRefreshDiag\)/);
  const abil = fs.readFileSync(path.join(base, 'entryformability/EntryFormAbility.ets'), 'utf8');
  assert.match(abil, /FormStore\.writeRefreshDiag\(this\.context, \{ at: finishedAt, result: 'success'/);
  assert.match(abil, /reason: 'no_task'/);
  assert.match(abil, /classifyCardRefreshError\(err\)/);
  // 诊断字段里没有 token / 服务器地址字段
  const modelsSrc = fs.readFileSync(path.join(base, 'model/Models.ets'), 'utf8');
  const di = modelsSrc.slice(modelsSrc.indexOf('export interface CardRefreshDiag'), modelsSrc.indexOf('export interface RunSnapshot'));
  assert.equal(/token|address|credential/i.test(di), false);

  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /cardRefreshDiagLine\(FormStore\.readRefreshDiag\(ctx\)\)/);
  assert.match(settings, /Text\(this\.cardRefreshText\)/);

  const line = logExport.cardRefreshDiagLine({ at: 1700000000000, result: 'success', reason: '', count: 3 });
  assert.ok(line.indexOf('成功') >= 0);
  assert.ok(line.indexOf('更新 3 条') >= 0);
  const line2 = logExport.cardRefreshDiagLine({ at: 1700000000000, result: 'failed', reason: 'network', count: 0 });
  assert.ok(line2.indexOf('失败') >= 0 && line2.indexOf('连不上') >= 0);
  assert.ok(logExport.cardRefreshDiagLine(null).indexOf('暂无记录') >= 0);
  const logText = logExport.buildOperationLog([], '0.2.2', { at: 1700000000000, result: 'success', reason: '', count: 2 });
  assert.ok(logText.indexOf('最近一次桌面卡片手动刷新') >= 0);
  assert.ok(logText.indexOf('更新 2 条') >= 0);
  assert.equal(/token\s*[:=]/i.test(logText), false);
});

test('round 14: 本次运行作用域随运行落盘（dispatchTotal + tids），Runtime 三处查询都按本次运行对账', () => {
  const runtime = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtime, /private runScope: RunScope \| null/);
  assert.match(runtime, /this\.store\.saveRunScope\(/);
  assert.match(runtime, /this\.runScope\.tids\.push\(b\.tid\)/);
  assert.match(runtime, /snapshot\.dispatchTotal > this\.runScope\.dispatchTotal/);
  assert.equal(runtime.split('buildRunScopedSnapshot(').length - 1, 3,
    'refreshTaskProgress / refreshAllTaskProgress / probeServerInProgress 都按本次运行对账');
  assert.equal(runtime.includes('buildServerSnapshot(task,'), false, '不再全量重建历史');

  const store = fs.readFileSync(path.join(base, 'data/AppStore.ets'), 'utf8');
  assert.match(store, /runScopes: RunScope\[\]/);
  assert.match(store, /async saveRunScope\(scope: RunScope\)/);
  assert.match(store, /this\.prefs\.put\('runScopes', JSON\.stringify\(this\.runScopes\)\)/);

  const formStore = fs.readFileSync(path.join(base, 'data/FormStore.ets'), 'utf8');
  assert.match(formStore, /prefs\.getSync\('runScopes', '\[\]'\)/);
  assert.match(formStore, /scopes: new Map<string, RunScope>\(\)/);

  const cardRefreshSrc = fs.readFileSync(path.join(base, 'widget/CardRefresh.ets'), 'utf8');
  assert.match(cardRefreshSrc, /buildRunScopedSnapshot\(task, scope, refs, undone, done, placeholder, now\)/);
  assert.match(cardRefreshSrc, /if \(result\.snapshot\.serverMissing === true\) continue;/);
});

// ============================================================================
// Round 15: 桌面卡片左下角文字重叠修复 —— 左侧逐行布局约束 + 预计完成文案口径 (0.2.3)
// ============================================================================
const cardLayout = load('widget/CardLayout');

function r23CardGeometry(dimension) {
  const spec = cardLayout.cardRightSpec(dimension);
  const padding = cardLayout.cardLeftSpec(dimension).outerPadding;
  const cardHeight = cardLayout.CARD_REFERENCE_HEIGHT_VP;
  const listTop = padding + spec.titleHeight;
  const touchBottom = cardHeight - padding;
  const touchTop = touchBottom - spec.refreshTouchHeight;
  const listBottom = touchTop - spec.stackedNoticeHeight;
  return { spec, listTop, listBottom, listHeight: listBottom - listTop, touchTop, touchBottom, cardHeight };
}

test('round 23: 模拟 0/1/3/4/8 项，两种卡片固定三段，刷新热区与列表/运行按钮隔离', () => {
  for (const [dimension, expected] of [['2*2', [26, 92, 66, 106, 146]], ['2*4', [30, 102, 72, 102, 142]]]) {
    const { spec, listTop, listBottom, listHeight, touchTop, touchBottom, cardHeight } = r23CardGeometry(dimension);
    assert.deepEqual([listTop, listBottom, listHeight, touchTop, touchBottom], expected);
    assert.equal(spec.titleHeight, 14);
    assert.equal(listHeight % spec.taskRowHeight, 0, '参考高度的视窗恰好容纳整行');
    assert.ok(spec.refreshWidth >= 40 && spec.refreshHeight >= 28 && spec.refreshHeight <= 32);
    assert.equal(spec.refreshTouchHeight, 40);
    const pillTop = touchTop + (spec.refreshTouchHeight - spec.refreshHeight) / 2;
    assert.ok(pillTop >= touchTop && pillTop + spec.refreshHeight <= touchBottom);
    assert.ok(listBottom <= touchTop && touchBottom < cardHeight);
    for (const [count, expectedVisible] of [[0, 0], [1, 1], [3, 3], [4, 3], [8, 3]]) {
      const tasks = Array.from({ length: count }, (_, index) => wTask({ taskId: `mock-${index + 1}` }));
      const data = widget.buildWidgetCard(wInput({ dimension, tasks }));
      const rows = JSON.parse(data.taskRowsJson);
      assert.equal(rows.length, count);
      assert.equal(Math.min(count, Math.floor(listHeight / spec.taskRowHeight)), expectedVisible);
      const maxOffset = Math.max(0, count * spec.taskRowHeight - listHeight);
      for (const offset of [0, maxOffset / 2, maxOffset]) {
        for (const [index] of rows.entries()) {
          const top = listTop + index * spec.taskRowHeight - offset;
          const buttonTop = top + (spec.taskRowHeight - spec.taskButtonSize) / 2;
          const buttonBottom = buttonTop + spec.taskButtonSize;
          assert.ok(buttonTop >= top && buttonBottom <= top + spec.taskRowHeight);
          const visibleTop = Math.max(buttonTop, listTop);
          const visibleBottom = Math.min(buttonBottom, listBottom);
          if (visibleTop >= visibleBottom) continue;
          assert.ok(visibleBottom <= touchTop && visibleBottom < cardHeight);
        }
      }
    }
  }
});

test('round 23: 4/8 项滚动到底尾行完整可达；原生列表边界、点按与滑动分离 (model + source)', () => {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  const list = card.slice(card.indexOf('      List()'), card.indexOf('this.refreshBar(compact)'));
  assert.match(list, /ForEach\(this\.rows\(\),/);
  assert.match(list, /ListItem\(\) \{\s*this\.taskRowItem\(row\)\s*\}\s*\.height\(this\.rightSpec\(\)\.taskRowHeight\)/);
  assert.match(list, /\.layoutWeight\(1\)\.listDirection\(Axis\.Vertical\)\.clip\(true\)/);
  assert.match(list, /\.edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: false \}\)/);
  assert.doesNotMatch(list, /slice\(|\.onClick\(|gesture\(|postCardAction\(/);
  for (const dimension of ['2*2', '2*4']) {
    const { spec, listHeight } = r23CardGeometry(dimension);
    for (const count of [4, 8]) {
      const tasks = Array.from({ length: count }, (_, index) => wTask({ taskId: `mock-${index + 1}` }));
      const rows = JSON.parse(widget.buildWidgetCard(wInput({ dimension, tasks })).taskRowsJson);
      const maxOffset = rows.length * spec.taskRowHeight - listHeight;
      assert.equal(maxOffset, (count - 3) * spec.taskRowHeight);
      assert.ok((count - 1) * spec.taskRowHeight >= listHeight, '首屏尾行不可见');
      assert.ok((count - 1) * spec.taskRowHeight - maxOffset >= 0, '到底后尾行顶部在视窗内');
      assert.equal(count * spec.taskRowHeight - maxOffset, listHeight, '到底后尾行底边完整可见');
      assert.equal(rows.at(-1).taskId, `mock-${count}`);
      assert.ok(rows.at(-1).enabled && !rows.at(-1).inProgress);
    }
  }
});

test('round 23: 执行中或暂停的蓝按钮进只读详情，空闲蓝按钮走 App 预检', () => {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  const row = card.slice(card.indexOf('taskRowItem(row: WidgetTaskRow)'), card.indexOf('taskColumn(compact: boolean)'));
  assert.match(row, /\.onClick\(\(\) => this\.tapRow\(row\)\)/);
  assert.match(row, /\.onClick\(\(\) => this\.tapRun\(row\)\)/);
  const handler = card.slice(card.indexOf('private tapRow('), card.indexOf('private tapRefresh('));
  assert.match(handler, /molisyncCardAction: 'open', molisyncCardTaskId: row\.taskId/);
  assert.match(handler, /if \(row\.inProgress\) \{\s*this\.tapRow\(row\);\s*return;\s*\}\s*if \(!row\.enabled\) return;[\s\S]+molisyncCardAction: 'run', molisyncCardTaskId: row\.taskId/);
});

test('round 15: 卡片左侧文本行布局约束 —— 六行逐行、基线不交叠、总高度不超卡片（2x2 + 2x4）', () => {
  assert.equal(cardLayout.CARD_REFERENCE_HEIGHT_VP, 158);
  assert.deepEqual(J(cardLayout.CARD_LEFT_ROW_KEYS), ['title', 'percent', 'progress', 'file', 'eta', 'hint']);
  for (const dim of ['2*2', '2*4']) {
    const spec = cardLayout.cardLeftSpec(dim);
    assert.equal(spec.fits, true, dim + ' 左侧六行必须装得下');
    // 预算 = 卡片高 - 上下内边距 - 区块间距 - 刷新条
    assert.equal(spec.availableHeight,
      cardLayout.CARD_REFERENCE_HEIGHT_VP - spec.outerPadding * 2 - spec.sectionGap
        - spec.refreshBarHeight - spec.headerHeight);
    assert.equal(spec.headerHeight, 0, '顶部独立标题行已移除，把高度让给六行');
    // 逐行：行框 >= 字号；六行 + 5 个行间距 == liveTotal <= available
    const hs = cardLayout.cardLeftRowHeights(spec);
    assert.equal(hs.length, 6);
    const fonts = [spec.titleFont, spec.percentFont, spec.progressHeight, spec.fileFont, spec.etaFont, spec.hintFont];
    let total = 0;
    let prevBaseline = null;
    for (let i = 0; i < hs.length; i++) {
      assert.ok(hs[i] >= fonts[i], dim + ' row ' + i + ' line box >= font');
      const top = total + (i === 0 ? 0 : spec.lineGap);
      const baseline = top + hs[i];
      if (prevBaseline !== null) assert.ok(top >= prevBaseline, dim + ' 基线不交叠 row ' + i);
      prevBaseline = baseline;
      total = baseline;
    }
    assert.equal(total, spec.liveTotal);
    assert.ok(spec.liveTotal <= spec.availableHeight, dim + ' 总高度 <= 可用高度');
    assert.ok(spec.idleTotal <= spec.availableHeight, dim + ' 空闲态也装得下');
    assert.ok(spec.outerPadding * 2 + spec.liveTotal + spec.sectionGap + spec.refreshBarHeight
      <= cardLayout.CARD_REFERENCE_HEIGHT_VP, dim + ' 总高度不超卡片');
    assert.ok(spec.lineGap >= 1, dim + ' 行间距 > 0');
    assert.ok(spec.titleLine > spec.titleFont);
    assert.ok(spec.fileLine >= spec.fileFont);
    assert.ok(spec.etaLine >= spec.etaFont);
    assert.ok(spec.hintLine >= spec.hintFont);
  }
  const c = cardLayout.cardLeftSpec('2*2');
  const w = cardLayout.cardLeftSpec('2*4');
  assert.equal(c.outerPadding, 12);
  assert.equal(w.outerPadding, 16);
  assert.ok(c.percentFont < w.percentFont);
});

test('round 15: TaskWidgetCard 保持左侧六行排版与高度预算，长文件名省略不撑高 (source)', () => {
  const card = fs.readFileSync(path.join(base, 'widget/pages/TaskWidgetCard.ets'), 'utf8');
  const left = card.slice(card.indexOf('leftBlock(compact: boolean)'), card.indexOf('taskRowItem(row: WidgetTaskRow)'));
  for (const prop of ['titleFont', 'percentFont', 'progressHeight', 'fileFont', 'etaFont', 'hintFont']) {
    assert.ok(left.indexOf('this.leftSpec().' + prop) >= 0, 'leftBlock uses ' + prop);
  }
  const order = ['titleFont', 'percentFont', 'progressHeight', 'fileFont', 'etaFont', 'hintFont']
    .map((k) => left.indexOf('this.leftSpec().' + k));
  for (let i = 1; i < order.length; i++) {
    assert.ok(order[i] > order[i - 1], '六行顺序：任务名→百分比→进度条→当前文件→预计完成→点按提示');
  }
  assert.match(left, /Column\(\{ space: this\.leftSpec\(\)\.lineGap \}\)/);
  assert.ok(left.split('.lineHeight(this.leftSpec().').length - 1 >= 5, '每个文本行都显式 lineHeight');
  // 2x2 也显示预计完成（compact 用同口径短文案）
  assert.match(left, /Text\(compact \? this\.leftEtaShortText : this\.leftEtaText\)/);
  assert.equal(left.includes('if (!compact)'), false, '预计完成不再只在宽版显示');
  // 长文件名：单行 + 省略号，不撑高
  const fileStart = left.indexOf('Text(this.leftFileText)');
  const fileBlock = left.slice(fileStart, fileStart + 400);
  assert.ok(fileBlock.indexOf('.maxLines(1)') >= 0);
  assert.ok(fileBlock.indexOf('TextOverflow.Ellipsis') >= 0);
  // 深浅色：全部走系统色 token，无硬编码黑白
  for (const token of ['sys.color.font_primary', 'sys.color.font_secondary', 'sys.color.font_tertiary', 'sys.color.brand']) {
    assert.ok(left.indexOf(token) >= 0, 'left block uses ' + token);
  }
  assert.equal(/#(?:fff|ffffff|000|000000)\b/i.test(left), false, 'no hard-coded black/white text');

  const layout = card.slice(card.indexOf('cardLayout(compact: boolean)'), card.indexOf('build()'));
  assert.match(layout, /this\.leftBlock\(compact\)/);
  assert.match(layout, /\.padding\(\{ bottom: this\.leftSpec\(\)\.sectionGap \+ this\.leftSpec\(\)\.refreshBarHeight \}\)/);
  assert.match(layout, /\.padding\(this\.leftSpec\(\)\.outerPadding\)/);
  assert.match(card, /@LocalStorageProp\('leftEtaShortText'\)/);
});

test('round 15: 预计完成文案口径 —— 与 App 详情 etaClock 同口径（etaAt + etaSeconds×1000），算不出=估算中，不再「即将完成」', () => {
  const baseTs = 1700000000000;
  const t = widget.cardEtaCompleteAt(baseTs, 90);
  assert.equal(t, baseTs + 90000);
  assert.equal(widget.cardEtaText(baseTs, 90), '本次预计完成 ' + widget.formatClock(t));
  assert.equal(widget.cardEtaShortText(baseTs, 90), '预计 ' + widget.formatClock(t));
  // 算不出：缺 etaSeconds / ETA_UNKNOWN(-1) / etaSeconds<=0 / etaAt<=0 → 估算中
  assert.equal(widget.cardEtaText(baseTs, -1), '本次预计完成 估算中');
  assert.equal(widget.cardEtaText(baseTs, 0), '本次预计完成 估算中');
  assert.equal(widget.cardEtaText(0, 90), '本次预计完成 估算中');
  assert.equal(widget.cardEtaText(baseTs, Number.NaN), '本次预计完成 估算中');
  assert.equal(widget.cardEtaShortText(baseTs, -1), '预计 估算中');
  for (const sec of [1, 60, 3600, 86000]) {
    assert.equal(widget.cardEtaText(baseTs, sec),
      '本次预计完成 ' + widget.formatClock(baseTs + sec * 1000));
  }
  // 模型源不再有「即将完成」；公式与 ProgressPage.etaClock 一致
  const model = fs.readFileSync(path.join(base, 'widget/WidgetModel.ets'), 'utf8');
  assert.equal(/['"`]即将完成['"`]/.test(model), false, 'no 即将完成 string literal in card model');
  assert.match(model, /return etaAt \+ etaSeconds \* 1000;/);
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /const base = this\.snap\.etaAt > 0 \? this\.snap\.etaAt : Date\.now\(\);/);
  assert.match(prog, /return formatClock\(base \+ this\.snap\.etaSeconds \* 1000\);/);
  // 数据链路带 etaSeconds：App 查询落盘 / live 下发 / 卡片手动刷新
  const runtime = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtime, /etaAt: snapshot\.etaAt, etaSeconds: snapshot\.etaSeconds, snapshotAt: summary\.snapshotAt/);
  const bridge = fs.readFileSync(path.join(base, 'ui/FormBridge.ets'), 'utf8');
  assert.match(bridge, /etaSeconds: number = -1/);
  assert.match(bridge, /etaAt: etaAt,\s*\n\s*etaSeconds: etaSeconds/);
  const refresh = fs.readFileSync(path.join(base, 'widget/CardRefresh.ets'), 'utf8');
  assert.match(refresh, /etaAt: result\.snapshot\.etaAt, etaSeconds: result\.snapshot\.etaSeconds/);
  assert.match(refresh, /before\.etaSeconds !== after\.etaSeconds/);
});

// ============================================================================
// Round 16: UI 美化（进度环 / 速度曲线 / 任务卡封面 / 深色 / 明细折叠筛选）+ 通知栏进度
// ============================================================================
const notifModel = loadTree('model/NotificationModel');
const ringModel = loadTree('model/ProgressRingModel');
const themeModel = loadTree('model/ThemeModel');
const coverModel = loadTree('model/TaskCover');
const detailGroups = loadTree('model/DetailGroups');
const designTokens = loadTree('model/DesignTokens');

function r16Snap(patch = {}) {
  const s = models.emptySnapshot('task-16', '电影备份');
  s.phase = 'copying'; s.active = true; s.total = 10; s.processed = 4; s.synced = 3; s.skipped = 1;
  s.percent = 40; s.currentFile = '07.mp4'; s.currentPath = '/src/07.mp4'; s.currentSize = 1000;
  s.currentProgress = 50; s.speedAvg = 1000; s.speedNow = 1200; s.etaSeconds = 90;
  s.etaAt = 1700000000000; s.dispatchTotal = 10; s.dispatchDone = 10; s.dispatchFailed = 0;
  return Object.assign(s, patch);
}

function r16Item(relPath, status) {
  return { relPath, size: 10, status, reason: '', progress: status === 'copying' ? 30 : 0, overwrite: false };
}

test('round 16: 进度通知内容绑定 —— 任务名 / 百分比 / 已完成总数 / 当前文件 / 预计完成', () => {
  const snap = r16Snap();
  const spec = notifModel.buildProgressNotification(snap);
  assert.equal(spec.id, notifModel.PROGRESS_NOTIFICATION_ID);
  assert.equal(spec.id, 1001);
  assert.ok(spec.title.indexOf('电影备份') >= 0, 'title carries the task name');
  assert.ok(spec.text.indexOf('40%') >= 0);
  assert.ok(spec.text.indexOf('已完成 4/10') >= 0);
  assert.ok(spec.text.indexOf('当前：07.mp4') >= 0);
  assert.ok(spec.text.indexOf('预计完成 ') >= 0 && spec.text.indexOf('估算中') < 0);
  assert.equal(spec.percent, 40);
  assert.equal(spec.fileName, '07.mp4');
  assert.equal(spec.taskId, 'task-16');
  assert.equal(spec.paused, false);
  // 没有 ETA → 估算中，不编时间
  const noEta = notifModel.buildProgressNotification(r16Snap({ etaSeconds: 0, etaAt: 0 }));
  assert.ok(noEta.text.indexOf('预计完成 估算中') >= 0);
  // 暂停态
  const paused = notifModel.buildProgressNotification(r16Snap({ paused: true, pauseState: 'paused' }));
  assert.ok(paused.text.indexOf('已暂停') >= 0);
  assert.equal(paused.paused, true);
  // 进度 0%/空名字也要有兜底文案
  const empty = notifModel.buildProgressNotification(r16Snap({ taskName: '', percent: 0, currentFile: '', total: 0, processed: 0 }));
  assert.ok(empty.title.indexOf('同步任务') >= 0);
  assert.ok(empty.text.indexOf('0%') >= 0);
  // 模板数据字段名与 downloadTemplate 官方要求一致（title / fileName / progressValue）
  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /data\['title'\] = spec\.title/);
  assert.match(rt, /data\['fileName'\] = spec\.fileName/);
  assert.match(rt, /data\['progressValue'\] = spec\.percent/);
});

test('round 16: 进度通知防刷屏 —— 内容没变不发 / 间隔内不发 / 关键变化 force / 同一条通知 id 更新', () => {
  const snap = r16Snap();
  const now = 1700000001000;
  assert.equal(notifModel.shouldPublishProgress(null, snap, now), true);
  const key = notifModel.progressNotificationKey(snap);
  const mem = { key, at: now };
  assert.equal(notifModel.shouldPublishProgress(mem, snap, now + 5000), false, '内容没变 → 不再发布');
  // 只有 snapshotAt / 瞬时速度抖动 → 指纹不变（不必刷屏）
  const sameKey = r16Snap({ snapshotAt: 999, speedNow: 8888 });
  assert.equal(notifModel.progressNotificationKey(sameKey), key);
  assert.equal(notifModel.shouldPublishProgress(mem, sameKey, now + 5000), false);
  // 进度变了，但离上次发布 < 1.2s → 先压着
  const changed = r16Snap({ processed: 5, percent: 50 });
  assert.notEqual(notifModel.progressNotificationKey(changed), key);
  assert.equal(notifModel.shouldPublishProgress(mem, changed, now + 500), false);
  // 过了最小间隔 → 发
  assert.equal(notifModel.shouldPublishProgress(mem, changed, now + notifModel.PROGRESS_NOTIFY_MIN_INTERVAL_MS), true);
  // 阶段 / 暂停这类关键变化可 force 立即发
  assert.equal(notifModel.shouldPublishProgress(mem, changed, now + 100, notifModel.PROGRESS_NOTIFY_MIN_INTERVAL_MS, true), true);
  // 非活跃快照不发（结束交给结果通知）
  assert.equal(notifModel.shouldPublishProgress(null, r16Snap({ active: false }), now), false);

  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /id: PROGRESS_NOTIFICATION_ID/, '始终同一条通知 id（更新同一条）');
  assert.match(rt, /isAlertOnce: true/, '只首次提醒，不每次都响');
  assert.match(rt, /buttons\.push\(\{ title: '暂停', wantAgent: pauseAgent \}\)/);
  assert.match(rt, /buttons\.push\(\{ title: '停止', wantAgent: stopAgent \}\)/);
  assert.match(rt, /request\.actionButtons = buttons/);
  assert.match(rt, /notificationManager\.isSupportTemplate\('downloadTemplate'\)/);
  assert.match(rt, /request\.template = \{ name: 'downloadTemplate', data: data \}/);
  assert.match(rt, /notificationManager\.publish\(request\)/);
  assert.match(rt, /if \(!shouldPublishProgress\(/);
  assert.match(rt, /this\.notifyProgress\(this\.snapshot\)/, '点击运行后立刻发 0% 进度通知');
  // 点通知进详情：wantAgent 带 molisyncOpenTaskId → Index 打开该任务进度页
  assert.match(rt, /openParams\['molisyncOpenTaskId'\] = spec\.taskId/);
  const idx = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  assert.match(idx, /msOpenTaskId/);
  assert.match(idx, /this\.overlayName = 'progress';\s*\n\s*this\.overlayArg = id;/);
});

test('round 16: 完成 / 失败通知 —— 成功跳过失败数、失败可重试、开关、重开 App 补发', () => {
  const rec = { id: 'rec-16', taskId: 'task-16', taskName: '电影备份', result: 'success',
    synced: 8, skipped: 1, failed: 0, durationMs: 42000 };
  const ok = notifModel.buildFinishedNotification(notifModel.summaryFromRecord(rec));
  assert.equal(ok.id, notifModel.DONE_NOTIFICATION_ID);
  assert.equal(ok.title, '同步完成');
  assert.ok(ok.text.indexOf('成功 8') >= 0 && ok.text.indexOf('跳过 1') >= 0 && ok.text.indexOf('失败 0') >= 0);
  assert.ok(ok.text.indexOf('用时 42 秒') >= 0);
  assert.equal(ok.retry, false);
  assert.equal(ok.additionalText, '点击查看本次执行详情');
  const bad = notifModel.buildFinishedNotification(notifModel.summaryFromRecord(
    { ...rec, result: 'failed', failed: 2, synced: 6 }));
  assert.equal(bad.title, '同步有失败项');
  assert.equal(bad.retry, true);
  assert.equal(bad.additionalText, '点击重试失败项');
  assert.ok(bad.text.indexOf('失败 2') >= 0);
  const stopped = notifModel.buildFinishedNotification(notifModel.summaryFromRecord(
    { ...rec, result: 'stopped', failed: 1 }));
  assert.equal(stopped.title, '同步已停止');
  // 重开 App 补发（用服务器快照，没有 record）
  const reopened = notifModel.buildFinishedNotification(notifModel.summaryFromSnapshot(
    r16Snap({ phase: 'finished', active: false, result: 'failed', synced: 7, skipped: 1, failed: 2 })));
  assert.equal(reopened.retry, true);
  assert.equal(reopened.taskId, 'task-16');
  // 开关：完成通知 / 失败通知各自可关
  assert.equal(notifModel.shouldPublishFinished({ notifyComplete: true, notifyFail: true }, 'success'), true);
  assert.equal(notifModel.shouldPublishFinished({ notifyComplete: false, notifyFail: true }, 'success'), false);
  assert.equal(notifModel.shouldPublishFinished({ notifyComplete: true, notifyFail: false }, 'failed'), false);
  assert.equal(notifModel.shouldPublishFinished({ notifyComplete: true, notifyFail: true }, 'stopped'), true);

  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /private notifyFinished\(record: RunRecord\)/);
  assert.match(rt, /notificationManager\.cancel\(PROGRESS_NOTIFICATION_ID\)/, '结束后取消常驻进度通知');
  assert.match(rt, /wantParams\['molisyncRetryFailed'\] = '1'/, '失败通知点击 → 重试失败项');
  assert.match(rt, /（重开 App 后补发）/);
  assert.match(rt, /private maybeNotifyReopenedResult/);
  assert.match(rt, /shouldPublishFinished\(this\.store\.settings, snapshot\.result\)/);
  const ea = fs.readFileSync(path.join(base, 'entryability/EntryAbility.ets'), 'utf8');
  assert.match(ea, /NOTIFY_PARAM_RETRY/);
  assert.match(ea, /msRetryFailedRecord/);
  assert.match(ea, /msRetryFailedTaskId/);
});

test('round 16: 通知权限 —— 首次运行请求一次，被拒(1600004)后只在 App 内提示去设置', () => {
  assert.equal(notifModel.decideNotificationPermission(true, false, true), 'granted');
  assert.equal(notifModel.decideNotificationPermission(false, false, true), 'request');
  assert.equal(notifModel.decideNotificationPermission(false, true, true), 'hint');
  assert.equal(notifModel.decideNotificationPermission(false, false, false), 'skip');
  assert.equal(notifModel.isNotificationDeniedCode(1600004), true);
  assert.equal(notifModel.isNotificationDeniedCode(1600003), false);
  assert.equal(notifModel.afterPermissionRequest(true), 'granted');
  assert.equal(notifModel.afterPermissionRequest(false), 'denied');
  assert.match(notifModel.NOTIFY_PERMISSION_HINT, /去设置开启通知/);

  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /notificationManager\.isNotificationEnabled\(\)/);
  assert.match(rt, /notificationManager\.requestEnableNotification\(this\.context\)/);
  assert.match(rt, /isNotificationDeniedCode\(code\)/);
  assert.match(rt, /notificationManager\.openNotificationSettingsWithResult\(this\.context\)/);
  assert.match(rt, /notifyPermissionAsked: true/, '问过一次就落盘，之后不再反复弹');
  assert.match(rt, /AppStorage\.setOrCreate<string>\('msNotifyPermission', 'denied'\)/);

  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /去设置开启通知/);
  assert.match(settings, /notifyPermState === 'denied' \|\| this\.notifyPermState === 'hint'/);
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /NOTIFY_PERMISSION_HINT/);
  assert.match(prog, /runtime\.openNotificationSettings\(\)/);
  // 设置里可关进度通知 / 完成通知（开关保留）
  assert.match(settings, /toggleRow\('complete', '完成通知'/);
  assert.match(settings, /toggleRow\('fail', '失败通知'/);
  assert.match(settings, /toggleRow\('progress', '进度通知/);
  // 监控型边界如实写：App 被杀后通知不再更新
  assert.match(settings, /App 被杀/);
  assert.match(settings, /服务器/);
});

test('round 16: 深色模式 —— 两套配色对比度达标 + 跟随系统 + dark 启动背景不白闪', () => {
  const light = themeModel.LIGHT_PALETTE;
  const dark = themeModel.DARK_PALETTE;
  assert.notEqual(light.pageBg, dark.pageBg);
  assert.notEqual(light.cardBg, dark.cardBg);
  assert.notEqual(light.textPrimary, dark.textPrimary);
  for (const pal of [light, dark]) {
    assert.ok(themeModel.contrastRatio(pal.textPrimary, pal.pageBg) >= 4.5, 'textPrimary/pageBg ≥ 4.5');
    assert.ok(themeModel.contrastRatio(pal.textPrimary, pal.cardBg) >= 4.5, 'textPrimary/cardBg ≥ 4.5');
    assert.ok(themeModel.contrastRatio(pal.textSecondary, pal.cardBg) >= 4.5, 'textSecondary/cardBg ≥ 4.5');
    assert.ok(themeModel.contrastRatio(pal.textSecondary, pal.pageBg) >= 4.5, 'textSecondary/pageBg ≥ 4.5');
    assert.ok(themeModel.contrastRatio(pal.brand, pal.pageBg) >= 4.5, 'brand/pageBg ≥ 4.5');
  }
  assert.equal(themeModel.isDarkColorMode(0), true);
  assert.equal(themeModel.isDarkColorMode(1), false);
  assert.equal(themeModel.isDarkColorMode(undefined), false);
  assert.equal(themeModel.systemBarContentColor(true), '#FFFFFFFF');
  assert.equal(themeModel.systemBarContentColor(false), '#FF000000');

  const darkColor = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/dark/element/color.json'), 'utf8'));
  const lightColor = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/element/color.json'), 'utf8'));
  const darkStart = darkColor.color.find((c) => c.name === 'start_window_background');
  const lightStart = lightColor.color.find((c) => c.name === 'start_window_background');
  assert.ok(darkStart !== undefined && lightStart !== undefined);
  assert.notEqual(darkStart.value, lightStart.value);
  assert.equal(darkStart.value, '#0E1116');
  assert.ok(darkColor.color.find((c) => c.name === 'app_dock_glow') !== undefined);
  assert.ok(darkColor.color.find((c) => c.name === 'app_glass_highlight') !== undefined);

  const ea = fs.readFileSync(path.join(base, 'entryability/EntryAbility.ets'), 'utf8');
  assert.match(ea, /onConfigurationUpdate\(newConfig: Configuration\)/);
  assert.match(ea, /AppStorage\.setOrCreate<boolean>\('msDarkMode', dark\)/);
  assert.match(ea, /applyWindowChrome\(dark\)/);
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /@StorageProp\('msDarkMode'\) @Watch\('onDarkModeChanged'\)/);
  assert.match(prog, /paletteFor\(this\.darkMode\)/, 'Canvas 颜色走深浅两套');
  const idx = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  assert.match(idx, /app\.color\.app_dock_glow/, 'Dock 光晕用深/浅资源，不再是写死白色');
  assert.match(prog, /app\.color\.app_glass_highlight/);
});

test('round 16: 文件明细按文件夹折叠 + 筛选 + 搜索文件名 共存', () => {
  const items = [
    r16Item('A/01.mp4', 'synced'), r16Item('A/02.mp4', 'skipped'), r16Item('A/03.mkv', 'copying'),
    r16Item('B/10.mp4', 'waiting'), r16Item('B/11.mp4', 'failed'), r16Item('root.txt', 'canceled')
  ];
  const all = detailGroups.buildDetailRows(items, 'all', '', []);
  assert.equal(detailGroups.countFolderRows(all), 3);        // A、B、根目录
  assert.equal(detailGroups.countVisibleItems(all), 6);
  // 文件夹行：文件数 + 完成数（synced + skipped）
  const folderA = all.find((r) => r.kind === 'folder' && r.folder === 'A');
  assert.equal(folderA.total, 3);
  assert.equal(folderA.done, 2);
  assert.equal(folderA.collapsed, false);
  const rootFolder = all.find((r) => r.kind === 'folder' && r.folder === '');
  assert.equal(rootFolder.label, '根目录');
  assert.equal(detailGroups.doneCount(items.filter((i) => i.status === 'synced' || i.status === 'skipped')), 2);
  // 折叠：只剩文件夹行
  const collapsed = detailGroups.buildDetailRows(items, 'all', '', detailGroups.toggleCollapsed([], 'A'));
  assert.equal(detailGroups.countVisibleItems(collapsed), 3);
  assert.equal(collapsed.find((r) => r.kind === 'folder' && r.folder === 'A').collapsed, true);
  assert.equal(collapsed.filter((r) => r.kind === 'item' && r.folder === 'A').length, 0);
  // 再点一下展开
  const reopened = detailGroups.toggleCollapsed(detailGroups.toggleCollapsed([], 'A'), 'A');
  assert.equal(reopened.length, 0);
  // 筛选（失败含已取消）+ 折叠共存
  const failed = detailGroups.buildDetailRows(items, 'failed', '', []);
  assert.equal(detailGroups.countVisibleItems(failed), 2);
  assert.equal(detailGroups.countFolderRows(failed), 2);
  // 搜索（不区分大小写，匹配相对路径）
  const searchMkv = detailGroups.buildDetailRows(items, 'all', 'MKV', []);
  assert.equal(detailGroups.countVisibleItems(searchMkv), 1);
  assert.equal(searchMkv.find((r) => r.kind === 'item').item.relPath, 'A/03.mkv');
  // 筛选 + 搜索叠加
  const both = detailGroups.buildDetailRows(items, 'copying', '03', []);
  assert.equal(detailGroups.countVisibleItems(both), 1);
  // 空结果
  assert.equal(detailGroups.buildDetailRows(items, 'all', '不存在').length, 0);

  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /this\.rowsDs\.setItems\(rows\)/);
  assert.match(prog, /LazyForEach\(this\.rowsDs, \(row: DetailRow\)/);
  assert.match(prog, /this\.toggleFolder\(row\.folder\)/);
  assert.match(prog, /this\.folderRow\(row\)/);
  assert.match(prog, /TextInput\(\{ placeholder: '搜索文件名', text: this\.searchText \}\)/);
  assert.match(prog, /this\.onSearchText\(value\)/);
  assert.match(prog, /完成 \$\{row\.done\} \/ 共 \$\{row\.total\}/);
  assert.match(prog, /没有符合搜索条件的文件/);
});

test('round 16: 进度环 + 速度曲线数据 —— 无数据不画假线 / 百分比居中 / 空状态', () => {
  const snap = r16Snap();
  const ring = ringModel.progressRingData(snap);
  assert.equal(ring.percent, 40);
  assert.ok(Math.abs(ring.sweepRadians - 0.4 * Math.PI * 2) < 1e-9);
  assert.equal(ring.processed, 4);
  assert.equal(ring.total, 10);
  assert.equal(ring.empty, false);
  assert.equal(ringModel.progressRingData(r16Snap({ total: 0, percent: 0 })).empty, true);
  assert.equal(ringModel.progressRingData(r16Snap({ percent: 133 })).percent, 100);
  assert.equal(ringModel.progressRingData(r16Snap({ percent: -3 })).percent, 0);
  assert.equal(ringModel.ringSweepRadians(0), 0);
  assert.equal(ringModel.ringSweepRadians(100), Math.PI * 2);

  // 无效速度不采点（两个都 <= 0 → null）
  assert.equal(ringModel.validSpeedSample(r16Snap({ speedAvg: 0, speedNow: 0 }), 1), null);
  const one = ringModel.validSpeedSample(r16Snap({ speedAvg: 5, speedNow: 0 }), 1);
  assert.ok(one !== null && one.avg === 5 && one.now === 0);
  // 窗口裁剪 + 上限
  let samples = [];
  for (let i = 0; i < 5; i++) samples = ringModel.appendSpeedSample(samples, { at: 1000 + i * 1000, avg: 10 + i, now: 5 }, 120, 180000);
  assert.equal(samples.length, 5);
  samples = ringModel.appendSpeedSample(samples, { at: 301000, avg: 20, now: 5 }, 120, 180000);
  assert.ok(samples.every((s) => 301000 - s.at <= 180000), '只保留近 3 分钟');
  let many = [];
  for (let i = 0; i < 5; i++) many = ringModel.appendSpeedSample(many, { at: 1000 + i * 1000, avg: 1, now: 1 }, 120, 180000);
  assert.equal(many.length, 5);
  const capped = ringModel.appendSpeedSample(many, { at: 7000, avg: 1, now: 1 }, 3, 180000);
  assert.equal(capped.length, 3);
  assert.equal(capped[0].at, 4000);
  // 数据不足 → 不画
  assert.equal(ringModel.hasEnoughSpeedData([]), false);
  assert.equal(ringModel.hasEnoughSpeedData([{ at: 1, avg: 1, now: 1 }]), false);
  assert.equal(ringModel.hasEnoughSpeedData([{ at: 1, avg: 1, now: 1 }, { at: 2, avg: 2, now: 2 }]), true);
  assert.equal(ringModel.speedChartPoints([{ at: 1, avg: 1, now: 1 }], 100, 50, 'avg', 1).length, 0);
  assert.equal(ringModel.speedChartPoints([{ at: 1, avg: 1, now: 1 }, { at: 2, avg: 2, now: 2 }], 100, 50, 'avg', 0).length, 0);
  const pts = ringModel.speedChartPoints([{ at: 0, avg: 1, now: 0 }, { at: 1000, avg: 2, now: 1 }], 100, 50, 'avg', 2);
  assert.equal(pts.length, 2);
  assert.equal(pts[0].x, 0);
  assert.equal(pts[1].x, 100);
  assert.ok(pts.every((p) => p.y >= 0 && p.y <= 50));
  assert.equal(ringModel.speedChartPath([]), '');
  assert.match(ringModel.speedChartPath(pts), /^M0\.0/);

  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /if \(hasEnoughSpeedData\(this\.speedSamples\)\)/);
  assert.match(prog, /暂无速度曲线/);
  assert.match(prog, /progressRingData\(this\.snap\)\.percent/);
  assert.match(prog, /Canvas\(this\.ringCtx\)\.width\(124\)\.height\(124\)/);
  assert.match(prog, /private drawRing\(\): void/);
  assert.match(prog, /private drawSpeedChart\(\): void/);
  assert.match(prog, /if \(!hasEnoughSpeedData\(this\.speedSamples\)\) return;/);
});

test('round 16: 任务卡自动配色首字母封面（同名稳定同色）+ 源→目标一行省略 + 进度条 + 主按钮', () => {
  const a = coverModel.taskCover('电影备份');
  const b = coverModel.taskCover('电影备份');
  assert.deepEqual(J(a), J(b));
  assert.ok(coverModel.COVER_COLORS.indexOf(a.color) >= 0);
  assert.equal(a.letter, '电');
  assert.equal(coverModel.taskCoverLetter('  abc'), 'A');
  assert.equal(coverModel.taskCoverLetter(''), '?');
  assert.equal(coverModel.taskCoverIndex('电影备份'), a.index);
  // 同名稳定同色，不同名字母色随 hash（非随机）
  assert.equal(coverModel.taskCover('电影备份').color, coverModel.taskCover('电影备份').color);

  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /taskCover\(task\.name\)\.letter/);
  assert.match(tasks, /taskCover\(task\.name\)\.color/);
  assert.match(tasks, /源 \$\{task\.sourcePath\} → \$\{task\.targetPath\}/);
  assert.match(tasks, /Progress\(\{ value: runtime\.snapshot\.percent, total: 100, type: ProgressType\.Linear \}\)/);
  assert.match(tasks, /Progress\(\{ value: this\.badgeFor\(task\.id\)/, '服务器进行中任务也有进度条');
  assert.match(tasks, /Text\('查看进度'\)/);
  assert.match(tasks, /Button\('运行'\)/);
  // 设计 token 统一（间距 / 圆角 / 字号）
  assert.ok(designTokens.RADIUS_CARD > 0 && designTokens.SPACE_CARD > 0 && designTokens.FONT_HERO > designTokens.FONT_BODY);
});

// ============================================================================
// Round 17: 详情页无法下滑修复 + 通知栏进度根因修复（0.3.1）
// ============================================================================

test('round 17: 详情页整页可纵向滚动 —— 单一 List 滚动容器 + 底部操作栏固定在滚动区之外', () => {
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  const buildIdx = prog.indexOf('  build() {');
  assert.ok(buildIdx > 0);
  const body = prog.slice(buildIdx);

  // 根 Column → Refresh → List（唯一滚动容器）→ ListItem → Column（顶部到筛选）…
  assert.match(body, /Column\(\) \{\s*\n\s*Refresh\(\{ refreshing: \$\$this\.refreshing \}\) \{\s*\n\s*List\(\) \{/);
  assert.match(body, /ListItem\(\) \{\s*\n\s*Column\(\) \{/);
  // 0.3.0 的那个 layoutWeight(1) 嵌套 List 已删除：整页只有一个 List
  assert.equal((body.match(/\bList\(\) \{/g) || []).length, 1, '只有一个纵向滚动容器');
  assert.equal(body.includes("}.layoutWeight(1).width('100%').cachedCount(8)"), false);
  // 滚动区 layoutWeight(1) 占满剩余高度；内部 List height('100%') 才能滚
  assert.match(body, /\.layoutWeight\(1\)\.width\('100%'\)\s*\n\s*\.onRefreshing\(\(\) => \{ this\.refreshFromServer\(\); \}\)/);
  assert.match(body, /\.width\('100%'\)\.height\('100%'\)\.scrollBar\(BarState\.Off\)/);

  // 顶部状态卡 / 进度环 / 数字卡 / 状态分布 / 速度曲线 / 速度·时间 / 当前文件 / 筛选 / 明细 全部在同一滚动流里
  const order = ['---- header', '顶部 hero', '数字卡片', 'overall progress', 'distribution chart', '速度曲线（近 3 分钟）',
    'speed / eta row', 'failure classification', 'tabs: files / logs', '搜索文件名', 'LazyForEach(this.rowsDs', 'bottom action bar'];
  let last = -1;
  for (const key of order) {
    const at = body.indexOf(key);
    assert.ok(at > last, '应在同一条滚动流里且顺序正确: ' + key);
    last = at;
  }

  // 底部暂停/停止操作栏在滚动 List 之外（.onRefreshing 之后）→ 固定可见、不随滚动走
  const barAt = body.indexOf('// ---- bottom action bar');
  const refreshAt = body.indexOf('.onRefreshing(');
  assert.ok(barAt > refreshAt);
  assert.equal(body.slice(refreshAt, barAt).includes('ListItem'), false, '底部操作栏不在滚动 List 内');

  // 明细 / 日志 LazyForEach 直接产出 ListItem（与整页共用同一个 List → 不抢手势，能一致滚到底）
  assert.match(body, /if \(this\.viewTab === 0\) \{\s*\n\s*LazyForEach\(this\.rowsDs, \(row: DetailRow\) => \{\s*\n\s*ListItem\(\) \{/);
  assert.match(body, /LazyForEach\(this\.logDs, \(line: string\) => \{\s*\n\s*ListItem\(\) \{/);
  // 空状态 / 提示 / 底部间隔也必须是 ListItem（List 的子项只允许 ListItem）
  assert.match(body, /ListItem\(\) \{\s*\n\s*Text\(this\.snap\.items\.length === 0/);
  assert.match(body, /ListItem\(\) \{ Row\(\)\.width\('100%'\)\.height\(8\) \}/);
  // 速度曲线高度适中（84vp），无数据时不画 Canvas
  assert.match(prog, /Canvas\(this\.speedCtx\)\.width\('100%'\)\.height\(84\)/);
  assert.match(prog, /if \(hasEnoughSpeedData\(this\.speedSamples\)\)/);
  assert.match(prog, /暂无速度曲线/);
});

test('round 17: 底部安全间距（Dock + 手势条）与各页面可达底部', () => {
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  // 详情页（全屏 overlay，盖住 Dock）：底部安全 padding 留 navInset + 12；最后一行上面还有 8vp 呼吸间距
  assert.match(prog, /\.padding\(\{ top: this\.statusInset \+ 4, bottom: this\.navInset \+ 12, left: 14, right: 14 \}\)/);
  assert.match(prog, /ListItem\(\) \{ Row\(\)\.width\('100%'\)\.height\(8\) \}/);

  // 各 Tab 页：滚动容器 + 底部留出 Dock(navInset) + 手势条的安全间距
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /List\(\{ space: 12 \}\)/);
  assert.match(tasks, /\.padding\(\{ bottom: this\.navInset \+ 92 \}\)/, '任务列表底部不再写死 90，含 Dock 高度');
  assert.match(tasks, /\.margin\(\{ right: 18, bottom: this\.navInset \+ 88 \}\)/, 'FAB 在 Dock 之上');

  const browse = fs.readFileSync(path.join(base, 'ui/BrowsePage.ets'), 'utf8');
  assert.match(browse, /Refresh\(\{ refreshing: \$\$this\.refreshing \}\)/);
  assert.match(browse, /List\(\) \{/);
  assert.match(browse, /bottom: this\.navInset \+ 92/);

  const records = fs.readFileSync(path.join(base, 'ui/RecordsPage.ets'), 'utf8');
  assert.match(records, /List\(\{ space: 10 \}\)/);
  assert.match(records, /bottom: this\.navInset \+ 92/);

  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /Scroll\(\) \{/);
  assert.match(settings, /bottom: this\.navInset \+ 100/);

  const editor = fs.readFileSync(path.join(base, 'ui/TaskEditor.ets'), 'utf8');
  assert.match(editor, /Scroll\(\) \{/);
  assert.match(editor, /bottom: this\.navInset \+ 6/);

  // 所有 overlay 子页也有可滚动容器 + navInset 安全间距
  for (const f of ['ui/ServerManage.ets', 'ui/ServerEditor.ets', 'ui/FormConfigPage.ets', 'ui/FolderPicker.ets']) {
    const src = fs.readFileSync(path.join(base, f), 'utf8');
    assert.ok(/Scroll\(\) \{|List\(/.test(src), f + ' 有滚动容器');
    assert.match(src, /navInset/, f + ' 底部留安全间距');
  }
});

test('round 17: 通知根因回归 —— publish 不再吞错、成功才记已发、授权后再发首条、重开补发', () => {
  // 纯逻辑：错误码 → 原因 / 权限文案 / 最近一次结果 / 前台补发判定
  assert.equal(notifModel.describeNotifyError(0), '成功');
  assert.equal(notifModel.describeNotifyError(1600004), '通知未授权（1600004）');
  assert.match(notifModel.describeNotifyError(1600005), /通知渠道/);
  assert.match(notifModel.describeNotifyError(1600009), /频繁/);
  assert.match(notifModel.describeNotifyError(1600020), /权限管控/);
  assert.match(notifModel.describeNotifyError(12345), /12345/);
  assert.equal(notifModel.permissionStateLabel('granted'), '已授权');
  assert.match(notifModel.permissionStateLabel('denied'), /已拒绝/);
  assert.match(notifModel.permissionStateLabel('asking'), /等待用户授权/);
  assert.equal(notifModel.permissionBlocksPublish('denied'), true);
  assert.equal(notifModel.permissionBlocksPublish('granted'), false);
  assert.equal(notifModel.permissionBlocksPublish('asking'), false);

  const at = new Date(2026, 0, 1, 12, 0, 0).getTime();
  const failRec = { at, ok: false, kind: 'progress', code: 1600004, reason: '通知未授权（1600004）' };
  assert.match(notifModel.notifyResultText(failRec), /失败 · 通知未授权（1600004） · 12:00:00/);
  assert.match(notifModel.notifyResultText(Object.assign({}, failRec, { ok: true })), /成功 · 12:00:00/);
  assert.match(notifModel.notifyResultText(null), /暂无记录/);
  assert.equal(notifModel.shouldRepublishProgressOnForeground(false, true), true);
  assert.equal(notifModel.shouldRepublishProgressOnForeground(true, true), false);
  assert.equal(notifModel.shouldRepublishProgressOnForeground(false, false), false);

  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  // 0.3.0: notificationManager.publish(request).catch(() => {}) 把失败吞掉 → 0.3.1 全部 await + try/catch
  assert.equal(rt.includes('notificationManager.publish(request).catch(() => {})'), false, 'publish 失败不再静默吞掉');
  assert.match(rt, /await notificationManager\.publish\(request\);/);
  assert.match(rt, /this\.recordNotifyResult\(true, 0, 'progress'\)/);
  assert.match(rt, /this\.recordNotifyResult\(false, typeof code === 'number' \? code : 0, 'progress'\)/);
  assert.match(rt, /this\.recordNotifyResult\(true, 0, 'finished'\)/);
  assert.match(rt, /this\.recordNotifyResult\(false, typeof code === 'number' \? code : 0, 'finished'\)/);
  // memory 只在 publish 成功后才写（失败后下次快照还能重试同内容）
  const publishAt = rt.indexOf('await notificationManager.publish(request);');
  const memAt = rt.indexOf('this.progressNotifyMemory = { key: key, at: now };');
  const okAt = rt.indexOf("this.recordNotifyResult(true, 0, 'progress')");
  assert.ok(publishAt > 0 && memAt > publishAt && okAt > memAt, 'memory 在 publish 成功后才写入');

  // 首次运行：先确认权限 → 再发第一条（0.3.0 并发发 → 弹窗还没允许就打 1600004）
  assert.match(rt, /private async requestNotificationThenPublish\(\): Promise<void> \{/);
  assert.match(rt, /try \{ await this\.ensureNotificationPermission\(\); \} catch \(_\) \{\}\n\s*await this\.notifyProgress\(this\.snapshot\);/);
  assert.match(rt, /this\.requestNotificationThenPublish\(\)\.catch\(\(\) => \{\}\);/);
  assert.equal(rt.includes('this.ensureNotificationPermission().catch(() => {});'), false, '不再与 publish 并发');
  // 权限被拒 / 等待授权时不再盲目 publish
  assert.match(rt, /permissionBlocksPublish\(this\.notifyPermissionState\)/);
  assert.match(rt, /this\.notifyPermissionState === 'asking'\) return;/);
  // asked 只在真正问过（允许 / 明确拒绝 1600004）后落盘
  assert.match(rt, /private saveNotifyPermissionAsked\(\): void/);
  assert.match(rt, /this\.setNotifyPermissionState\('granted'\);\s*\n\s*this\.saveNotifyPermissionAsked\(\);/);
  assert.match(rt, /this\.notifyPermissionState = 'denied';\s*\n\s*this\.saveNotifyPermissionAsked\(\);/);

  // 可观测：权限状态 / 最近一次结果 → AppStorage → 设置页
  assert.match(rt, /async syncNotificationPermissionState\(\): Promise<void>/);
  assert.match(rt, /AppStorage\.setOrCreate<string>\('msNotifyResultText'/);
  assert.match(rt, /AppStorage\.setOrCreate<string>\('msNotifyPermissionLabel'/);
  // 重开 / 回前台：进行中但通知不存在 → 立刻补发
  assert.match(rt, /notificationManager\.getActiveNotifications\(\)/);
  assert.match(rt, /async ensureProgressNotification\(snapshot: RunSnapshot\): Promise<void>/);
  assert.match(rt, /async onAppForeground\(\): Promise<void>/);
  assert.match(rt, /shouldRepublishProgressOnForeground\(exists, snapshot\.active\)/);
  assert.match(rt, /async republishActiveProgress\(\): Promise<void>/);
  const ea = fs.readFileSync(path.join(base, 'entryability/EntryAbility.ets'), 'utf8');
  assert.match(ea, /runtime\.onAppForeground\(\)/);

  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /syncNotificationPermissionState\(\)/);
  assert.match(settings, /通知权限：\$\{this\.notifyPermLabel\}/);
  assert.match(settings, /Text\(this\.notifyResultLine\)/);
  assert.match(settings, /permissionStateLabel\(/);
  assert.match(settings, /notifyResultText\(/);
  assert.match(settings, /runtime\.republishActiveProgress\(\)/);

  // 开关默认值仍为开（旧版本残留缺字段也 normalize 回 true）
  const d = models.defaultSettings();
  assert.equal(d.notifyProgress, true);
  assert.equal(d.notifyComplete, true);
  assert.equal(d.notifyFail, true);
  const n = models.normalizeSettings({ whitelistExts: [], blacklistExts: [] });
  assert.equal(n.notifyProgress, true);
  assert.equal(n.notifyComplete, true);
  assert.equal(n.notifyFail, true);
});

// ============================================================================
// Round 18: 速度曲线真数据 + 首次打开主动请求通知授权（0.3.2）
// ============================================================================

// ============================================================================
// Round 22: 速度曲线 / 速度口径修正（0.3.5）
// ============================================================================

test('round 22: SpeedSampler 基线 —— 首次观测 167MB 不产生速度点；第二观测 10MB/1s → ~10MB/s', () => {
  const sp = load('sync/SpeedSampler');
  assert.equal(sp.SPEED_SAMPLE_WINDOW_MS, 180000);
  const MiB = 1024 * 1024;
  const s = new sp.SpeedSampler();
  // 截图同款：第一次看到时累计已传 167 MB —— 只做基线，绝不能变成 186 MB/s 的尖峰
  const first = s.record(1000, 167 * MiB, 4000 * MiB);
  assert.equal(first.accepted, false);
  assert.equal(first.reason, 'baseline');
  assert.equal(first.hasInstant, false);
  assert.equal(first.instant, 0);
  assert.equal(first.samples, 0, '首次观测只做基线，不产生速度点');
  assert.equal(s.sampleCount(), 0);
  // 第二次观测：+10 MB / 1 秒 → 约 10 MB/s
  const second = s.record(2000, 177 * MiB, 4000 * MiB);
  assert.equal(second.accepted, true);
  assert.equal(second.instant, 10 * MiB);
  assert.equal(second.avg, 10 * MiB);
  assert.equal(second.samples, 1);
  assert.ok(second.instant < 20 * MiB, '没有 186 MB/s 尖峰');
  assert.ok(second.peak <= 10 * MiB, '峰值也来自平滑后的瞬时');
  // 第 3 个点仍稳定 10MB/s
  const third = s.record(3000, 187 * MiB, 4000 * MiB);
  assert.equal(third.instant, 10 * MiB);
  assert.equal(third.avg, 10 * MiB);
  assert.equal(third.sufficient, true);
  assert.equal(s.pointsCopy().length, 2);
  // 重开 App（reset）→ 曲线从新采样开始
  s.reset();
  assert.equal(s.sampleCount(), 0);
  assert.equal(s.record(5000, 0, 100).hasInstant, false);
  // 重进详情 / 暂停后再继续（breakSegment）→ 保留已画曲线，下一次观测只当新基线
  const b = new sp.SpeedSampler();
  b.record(0, 0, 1000 * MiB);
  b.record(1000, 10 * MiB, 1000 * MiB);
  assert.equal(b.sampleCount(), 1);
  b.breakSegment();
  assert.equal(b.sampleCount(), 1, '曲线历史保留');
  assert.equal(b.record(2000, 20 * MiB, 1000 * MiB).reason, 'baseline');
  const after = b.record(3000, 30 * MiB, 1000 * MiB);
  assert.equal(after.accepted, true);
  assert.equal(b.pointsCopy()[1].gap, true, '重置基线后的第一个点 → 断线');
});

test('round 22: SpeedSampler 长间隔/回退/不可能增量 → 丢弃 + 重置基线 + 断线（不画尖峰）', () => {
  const sp = load('sync/SpeedSampler');
  const MiB = 1024 * 1024;
  const s = new sp.SpeedSampler();
  s.record(0, 0, 1000 * MiB);
  s.record(1000, 10 * MiB, 1000 * MiB);         // 正常 10MB/s
  // 长间隔 120s：累计跳增 200MB 也不能除成速度
  const gap = s.record(121000, 210 * MiB, 1000 * MiB);
  assert.equal(gap.accepted, false);
  assert.equal(gap.reason, 'gap');
  assert.equal(gap.samples, 1, '丢弃后不增加速度点');
  assert.equal(gap.gap, true);
  // 新段第一个点 → gap=true（断线），速度用新基线的真实增量
  const n = s.record(122000, 220 * MiB, 1000 * MiB);
  assert.equal(n.accepted, true);
  assert.equal(s.pointsCopy()[1].gap, true);
  assert.equal(n.instant, 10 * MiB);
  // 字节回退 → 丢弃，不产生负速度
  const back = s.record(123000, 200 * MiB, 1000 * MiB);
  assert.equal(back.accepted, false);
  assert.equal(back.reason, 'backward');
  assert.ok(back.instant >= 0 && back.avg >= 0, '不产生负速度');
  assert.equal(s.sampleCount(), 2, '回退采样被丢弃，不新增点');
  // 回退后的下一次正常观测 → 新段断线
  const after = s.record(124000, 210 * MiB, 1000 * MiB);
  assert.equal(after.accepted, true);
  assert.equal(s.pointsCopy()[s.pointsCopy().length - 1].gap, true);
  // 增量 > 本次剩余总量 → 不可能增量，丢弃
  const jump = s.record(125000, 2000 * MiB, 100 * MiB);
  assert.equal(jump.accepted, false);
  assert.equal(jump.reason, 'jump');
  // 同一毫秒重复上报 / 间隔 < 0.5s 的重复快照 → 忽略（不制造假样本）
  const cnt = s.sampleCount();
  assert.equal(s.record(125000, 2000 * MiB, 100 * MiB).reason, 'same-time');
  assert.equal(s.record(125100, 2001 * MiB, 100 * MiB).reason, 'too-close');
  assert.equal(s.sampleCount(), cnt);
});

test('round 22: 稳定 10 MB/s → 瞬时与近 3 分钟滚动平均都收敛 ~10 MB/s，纵轴不被撑到 100+', () => {
  const sp = load('sync/SpeedSampler');
  const MiB = 1024 * 1024;
  const s = new sp.SpeedSampler();
  s.record(0, 0, 10000 * MiB);
  let last = null;
  for (let i = 1; i <= 60; i++) last = s.record(i * 1000, i * 10 * MiB, 10000 * MiB);
  assert.equal(last.sufficient, true);
  assert.ok(Math.abs(last.instant - 10 * MiB) / MiB < 0.01, '瞬时 ≈ 10 MB/s');
  assert.ok(Math.abs(last.avg - 10 * MiB) / MiB < 0.01, '近 3 分钟滚动平均 ≈ 10 MB/s');
  const pts = s.pointsCopy();
  const axisMax = ringModel.speedAxisMax(pts);
  assert.ok(axisMax >= 10 * MiB * 1.2, '纵轴留 20% 边距');
  assert.ok(axisMax < 100 * MiB, '纵轴绝不被撑到 100+ MB/s: ' + axisMax);
  assert.ok(Math.abs(ringModel.speedCurvePeak(pts) - 10 * MiB) / MiB < 0.01, '峰值 = 平滑瞬时峰值');
  // 3 分钟窗口：超过 180s 的最旧点被裁掉，滚动平均只看窗口内
  const w = new sp.SpeedSampler();
  w.record(0, 0, 100000 * MiB);
  w.record(1000, 10 * MiB, 100000 * MiB);
  w.record(2000, 20 * MiB, 100000 * MiB);
  w.record(200000, 20 * MiB, 100000 * MiB);   // 198s 后仍 20MB（停滞）
  assert.ok(w.pointsCopy().every((p) => 200000 - p.at <= 180000), '只保留近 3 分钟的点');
});

test('round 22: 百分比整数跳变 / 文件完成切换 / 跳过 / 暂停继续 → 无负速度、无重复计数', () => {
  const sp = load('sync/SpeedSampler');
  const MiB = 1024 * 1024;
  const items = [
    { status: 'copying', size: 523.09 * MiB, progress: 32 },  // 167.4MB
    { status: 'waiting', size: 300 * MiB, progress: 0 },
    { status: 'skipped', size: 999 * MiB, progress: 0 }
  ];
  const b0 = speed.transferredBytesOf(items);
  assert.ok(Math.abs(b0 - 167.4 * MiB) < 0.1 * MiB);
  // 百分比整数跳变 32 → 33（+5.23MB，Δ=14s）
  items[0].progress = 33;
  const b1 = speed.transferredBytesOf(items);
  assert.ok(b1 > b0);
  const s = new sp.SpeedSampler();
  s.record(0, b0, 500 * MiB);
  const j = s.record(14000, b1, 500 * MiB);
  assert.equal(j.accepted, true);
  assert.ok(j.instant >= 0 && j.avg >= 0, '百分比跳变不产生负速度');
  // 文件完成切换：当前文件 100% 同步 + 下一个文件开始 → 已传输只加一次
  items[0].status = 'synced'; items[0].progress = 100;
  items[1].status = 'copying'; items[1].progress = 2;   // 6MB
  const b2 = speed.transferredBytesOf(items);
  assert.equal(b2, Math.round(523.09 * MiB + 0.02 * 300 * MiB), '已完成只算一次 + 进行中按百分比');
  const sw = s.record(28000, b2, 500 * MiB);
  assert.equal(sw.accepted, true);
  assert.ok(sw.instant >= 0);
  // 跳过文件：把 999MB 的 skipped 改成 synced 会多算 → 说明 skipped 没被计入
  const withSkippedSynced = items.map((i) => Object.assign({}, i));
  withSkippedSynced[2].status = 'synced';
  assert.ok(speed.transferredBytesOf(withSkippedSynced) > b2, 'skipped 原本确实没计入');
  assert.equal(speed.transferredBytesOf(items), b2);
  // 暂停 → breakSegment → 再继续：不产生负速度
  s.breakSegment();
  const paused = s.record(30000, b2, 500 * MiB);
  assert.equal(paused.reason, 'baseline');
  const resumed = s.record(44000, b2 + 2 * MiB, 500 * MiB);
  assert.equal(resumed.accepted, true);
  assert.ok(resumed.instant >= 0 && resumed.avg >= 0);
  assert.equal(s.pointsCopy()[s.sampleCount() - 1].gap, true, '暂停/继续后断线');
});

test('round 22: 截图同场景模拟 —— 首点只做基线；峰值/平均/瞬时回到真实量级，不再 186 MB/s', () => {
  const sp = load('sync/SpeedSampler');
  const MiB = 1024 * 1024;
  const s = new sp.SpeedSampler();
  const remaining = 368000 * MiB;        // 截图里 19.59 MB/s × 5h13m 隐含的总剩余量级
  // 第 1 次看到：已传 167 MB（523.09MB × 32%）→ 只当基线
  const base = s.record(0, 167 * MiB, remaining);
  assert.equal(base.reason, 'baseline');
  assert.equal(base.samples, 0);
  // 之后 13 个点，间隔 14 秒（截图：13 个点 / 近 3 分钟），平均 0.8 MB/s 的真实速率
  let last = base;
  for (let i = 1; i <= 13; i++) last = s.record(i * 14000, 167 * MiB + i * 11.2 * MiB, remaining);
  const pts = s.pointsCopy();
  assert.equal(pts.length, 13);
  assert.ok(Math.abs(last.avg - 0.8 * MiB) / MiB < 0.05, '滚动平均 ≈ 0.8 MB/s');
  assert.ok(Math.abs(last.instant - 0.8 * MiB) / MiB < 0.05, '瞬时 ≈ 0.8 MB/s');
  assert.ok(ringModel.speedCurvePeak(pts) < 5 * MiB, '峰值不再是 186 MB/s');
  const axis = ringModel.speedAxisMax(pts);
  assert.ok(axis < 20 * MiB, '纵轴不再是 191 MB/s: ' + axis);
  assert.ok(ringModel.speedSampleIntervalMs(pts) === 14000, '采样间隔文案 = 实际 14 秒');
  // ETA = 剩余 ÷ 滚动平均；该量级下 > 24 小时 → 诚实显示「估算中」（不会拿 19.59 算 5h13m）
  const eta = speed.etaSeconds(remaining, last.avg);
  assert.equal(eta, speed.ETA_UNKNOWN);
  assert.equal(speed.formatEta(eta), '估算中');
  // 若剩余在 24 小时内，则 ETA 严格等于 剩余 ÷ 滚动平均
  const remain2 = 8000 * MiB;
  assert.equal(speed.etaSeconds(remain2, last.avg), Math.ceil(remain2 / last.avg));
});

test('round 22: 曲线断线 / 3 分钟真实横轴 / 纵轴留边距 / 标签不裁切（source + model）', () => {
  const MiB = 1024 * 1024;
  const samples = [
    { at: 0, avg: 1 * MiB, now: 1 * MiB, gap: false },
    { at: 10000, avg: 2 * MiB, now: 2 * MiB, gap: false },
    { at: 20000, avg: 3 * MiB, now: 3 * MiB, gap: true },
    { at: 30000, avg: 4 * MiB, now: 4 * MiB, gap: false }
  ];
  // 横轴固定为最近 3 分钟（windowMs）→ 按真实时间戳映射，越界裁到边
  const pts = ringModel.speedChartPoints(samples, 300, 70, 'now', 5 * MiB, 180000);
  assert.equal(pts.length, 4);
  assert.ok(pts[0].x >= 0 && pts[0].x <= 300);
  assert.equal(pts[3].x, 300, '最新点贴右边');
  assert.ok(pts[0].x < pts[1].x && pts[1].x < pts[2].x);
  // gap 从 sample 传到点（页面据此 moveTo 断线）
  assert.equal(pts[2].gap, true);
  assert.equal(pts[1].gap, false);
  // 纵轴上限按 max(now, avg) × 1.2 取整
  const ax = ringModel.speedAxisMax(samples);
  assert.ok(ax >= 4 * MiB * 1.2);
  assert.equal(ax, ringModel.niceSpeedAxisMax(4 * MiB * 1.2));
  // 峰值只取平滑瞬时（now），不取 avg
  assert.equal(ringModel.speedCurvePeak(samples), 4 * MiB);
  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /const peak = speedCurvePeak\(this\.speedSamples\)/);
  assert.match(prog, /const axisMax = speedAxisMax\(this\.speedSamples\)/);
  assert.match(prog, /speedChartPoints\(this\.speedSamples, plotW, plotH, 'avg', axisMax, SPEED_WINDOW_MS\)/);
  assert.match(prog, /avgPts\[i\]\.gap === true/);
  assert.match(prog, /nowPts\[i\]\.gap === true/);
  assert.match(prog, /const top = 14;/);
  assert.match(prog, /const bottom = h - 6;/);
  assert.match(prog, /ctx\.fillText\(formatSpeedMBps\(ticks\[i\]\), 0, ty\)/);
  assert.match(prog, /ctx\.fillText\(`峰值 \$\{formatSpeedMBps\(peak\)\}`, w, top \/ 2\)/);
  // 峰值只标一次：说明文字里不再重复「峰值 ...」
  const capLine = prog.split('\n').find((l) => l.includes('真实采样 ${this.speedSamples.length} 个点'));
  assert.ok(capLine !== undefined);
  assert.equal(capLine.includes('峰值'), false, '峰值标注只在 Canvas 里出现一次');
  assert.ok(capLine.includes('约每 ${this.speedIntervalText()} 1 次'), '采样数文字与真实间隔一致');
  // 旧说法「每 1 秒采样」不再出现
  assert.equal(prog.includes('每 1 秒采样'), false);
  assert.match(prog, /近3分钟平均/);
  assert.match(prog, /近3分平均/);
  // 纵轴刻度文案按 MB/s
  assert.match(prog, /formatSpeedMBps\(ticks\[i\]\)/);
});

// ============================================================================
// Round 18 原有：通知授权 / 曲线模型 / 采样器（第二十二轮已按新口径改写）
// ============================================================================

test('round 18: 曲线数据点 / 纵轴刻度 / 峰值 / MB/s 单位', () => {
  const MiB = 1024 * 1024;
  assert.equal(ringModel.formatSpeedMBps(0), '0 MB/s');
  assert.match(ringModel.formatSpeedMBps(13.33 * MiB), /MB\/s$/);
  assert.match(ringModel.formatSpeedMBps(13.33 * MiB), /^13\.3 MB\/s$/);
  // 纵轴上界是好读的 1/2/5×10^n，且 >= 峰值
  const peak = 13.33 * MiB;
  const axisMax = ringModel.niceSpeedAxisMax(peak);
  assert.ok(axisMax >= peak);
  assert.equal(axisMax, 20000000);
  const ticks = ringModel.speedAxisTicks(axisMax);
  assert.equal(ticks.length, 3);
  assert.equal(ticks[0], 0);
  assert.equal(ticks[2], axisMax);
  assert.equal(ringModel.speedAxisTicks(0).length, 0);
  // 峰值 = 平滑瞬时（now）的最大值
  const samples = [
    { at: 1000, avg: 1 * MiB, now: 0.5 * MiB },
    { at: 2000, avg: 2 * MiB, now: 1.5 * MiB }
  ];
  assert.equal(ringModel.speedCurvePeak(samples), 1.5 * MiB);
  assert.equal(ringModel.speedAxisMax(samples) >= 2 * MiB * 1.2, true);
  assert.equal(ringModel.hasEnoughSpeedData(samples), true);
  assert.equal(ringModel.hasEnoughSpeedData(samples.slice(0, 1)), false);
  // 用纵轴上界（而不是峰值）做映射：两个点都在画布内，且双线各自有 2 个点
  const avgPts = ringModel.speedChartPoints(samples, 200, 70, 'avg', axisMax);
  const nowPts = ringModel.speedChartPoints(samples, 200, 70, 'now', axisMax);
  assert.equal(avgPts.length, 2);
  assert.equal(nowPts.length, 2);
  assert.ok(avgPts.every((p) => p.y >= 0 && p.y <= 70));
  assert.ok(nowPts.every((p) => p.y >= 0 && p.y <= 70));
  // 空 / 1 点 → 不画（无假线）
  assert.equal(ringModel.speedChartPoints([], 200, 70, 'avg', axisMax).length, 0);
  assert.equal(ringModel.speedChartPoints(samples.slice(0, 1), 200, 70, 'avg', axisMax).length, 0);

  const prog = fs.readFileSync(path.join(base, 'ui/ProgressPage.ets'), 'utf8');
  assert.match(prog, /speedAxisTicks\(axisMax\)/);
  assert.match(prog, /speedCurvePeak\(this\.speedSamples\)/);
  assert.match(prog, /formatSpeedMBps\(ticks\[i\]\)/);
  assert.match(prog, /峰值 \$\{formatSpeedMBps\(peak\)\}/);
  assert.match(prog, /ctx\.fillText\(/, '纵轴刻度/峰值标注真的画到 Canvas');
  assert.match(prog, /正在采集速度数据/);
  assert.match(prog, /重开 App 后曲线从新采样开始/);
  assert.match(prog, /private speedNowText\(\): string/);
  assert.match(prog, /if \(v <= 0\) return '0 MB\/s'/, '停滞显示 0 而不是 —');
  assert.match(prog, /runtime\.speedSamplesFor\(id\)\.slice\(\)/);

  // Runtime 每次轮询真的采样（单调时钟 + 已完成字节），首次只做基线
  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /systemDateTime\.getUptime\(systemDateTime\.TimeType\.STARTUP\)/);
  assert.match(rt, /sampler\.record\(at, snapshot\.syncedBytes, snapshot\.remainingBytes\)/);
  assert.match(rt, /snapshot\.speedNow = r\.hasInstant \? r\.instant : 0/);
  assert.match(rt, /snapshot\.speedAvg = r\.avg/);
  assert.match(rt, /resetSpeedSampling\(task\.id\)/);
  assert.match(rt, /resetSpeedSampling\(taskId: string\): void/);
  assert.match(rt, /beginSpeedSession\(taskId: string\): void/);
  assert.match(rt, /r\.sufficient \? SpeedEstimator\.etaSeconds\(snapshot\.remainingBytes, r\.avg\) : ETA_UNKNOWN/);
  // 通知里的速度与详情页同一个 snapshot 口径（formatSpeed 共用）
  assert.match(notifModel.buildProgressNotification({
    taskId: 't', taskName: 'n', phase: 'copying', active: true, paused: false, percent: 50,
    synced: 1, total: 2, syncedBytes: 10, totalBytes: 20, remainingBytes: 10,
    currentFile: 'a.mp4', currentPath: 'a.mp4', currentSize: 10, currentProgress: 50,
    speedAvg: 2 * MiB, speedNow: 1 * MiB, speedEstimated: true, etaSeconds: 10, etaAt: 0,
    scannedFiles: 0, scannedPath: '', dispatchTotal: 0, dispatchDone: 0, dispatchFailed: 0,
    pausedMessage: '', error: '', result: '', startedAt: 0, snapshotAt: 0, endedAt: 0,
    runId: '', serverDriven: false, serverMissing: false, items: [], logs: []
  }).text, /平均 2\.00 MB\/s/);
});

test('round 18: 通知授权三态（已授权/未授权/已拒绝）—— 删除「未授权（未知）」', () => {
  assert.equal(notifModel.resolveNotificationPermissionState(true, false), 'granted');
  assert.equal(notifModel.resolveNotificationPermissionState(true, true), 'granted');
  assert.equal(notifModel.resolveNotificationPermissionState(false, false), 'unasked');
  assert.equal(notifModel.resolveNotificationPermissionState(false, true), 'denied');
  assert.equal(notifModel.permissionStateLabel('granted'), '已授权');
  assert.equal(notifModel.permissionStateLabel('unasked'), '未授权');
  assert.equal(notifModel.permissionStateLabel('denied'), '已拒绝');
  assert.match(notifModel.permissionStateLabel('asking'), /等待用户授权/);
  for (const st of ['granted', 'unasked', 'denied', 'asking', 'unknown']) {
    assert.equal(notifModel.permissionStateLabel(st).includes('（未知）'), false, '不再有「未授权（未知）」');
  }
  // 设置页默认态：未授权就是「未授权」（不是 unknown / 未授权（未知））
  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.equal(settings.includes('未授权（未知）'), false);
  assert.equal(settings.includes("'unknown'"), false);
  assert.match(settings, /@State notifyPermState: string = 'unasked'/);
  assert.match(settings, /@State notifyPermLabel: string = '未授权'/);
  assert.match(settings, /开启通知授权/);
  assert.match(settings, /shouldShowNotificationGrantButton\(this\.notifyPermState\)/);
  assert.match(settings, /isNotificationPermanentlyDenied\(this\.notifyPermState\)/);
  assert.match(settings, /runtime\.requestNotificationAuthorization\(\)/);
});

test('round 18: 首开（及升级后首次）主动请求通知授权 —— 触发条件', () => {
  assert.equal(notifModel.shouldRequestNotificationOnLaunch(false, '0.3.2', ''), true, '首次打开且未授权 → 弹');
  assert.equal(notifModel.shouldRequestNotificationOnLaunch(false, '0.3.2', '0.3.2'), false, '同版本已弹过 → 不反复弹');
  assert.equal(notifModel.shouldRequestNotificationOnLaunch(false, '0.3.2', '0.3.1'), true, '升级后首次 → 弹');
  assert.equal(notifModel.shouldRequestNotificationOnLaunch(true, '0.3.2', ''), false, '已授权 → 不打扰');
  assert.equal(notifModel.shouldRequestNotificationOnLaunch(false, '', ''), false);
  assert.equal(notifModel.shouldShowNotificationGrantButton('unasked'), true);
  assert.equal(notifModel.shouldShowNotificationGrantButton('denied'), true);
  assert.equal(notifModel.shouldShowNotificationGrantButton('granted'), false);
  assert.equal(notifModel.shouldShowNotificationGrantButton('asking'), false);
  assert.equal(notifModel.isNotificationPermanentlyDenied('denied'), true);
  assert.equal(notifModel.isNotificationPermanentlyDenied('unasked'), false);

  const rt = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(rt, /async onAppLaunch\(\): Promise<void>/);
  assert.match(rt, /async maybeRequestNotificationOnFirstOpen\(\): Promise<void>/);
  assert.match(rt, /async requestNotificationAuthorization\(\): Promise<boolean>/);
  assert.match(rt, /shouldRequestNotificationOnLaunch\(enabled, APP_VERSION_NAME, this\.store\.notifyLaunchPromptVersion\)/);
  assert.match(rt, /saveNotifyLaunchPromptVersion\(APP_VERSION_NAME\)/);
  assert.match(rt, /await this\.requestNotificationAuthorization\(\)/);
  assert.match(rt, /await this\.republishActiveProgress\(\)/, '授权后立刻补发进行中任务的进度通知');
  assert.match(rt, /restoreNotifyLastResult\(\)/);
  assert.match(rt, /saveNotifyLastResult\(rec\)/);
  const idx = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  assert.match(idx, /runtime\.onAppLaunch\(\)\.catch\(\(\) => \{\}\)/);
  // 首开先 onAppLaunch（占「等待授权」）再对账 → 不并发抢跑 publish
  assert.ok(idx.indexOf('runtime.onAppLaunch()') < idx.indexOf('runtime.refreshAllTaskProgress()'));
  assert.match(rt, /if \(this\.notifyPermissionState !== 'granted'\) this\.setNotifyPermissionState\('asking'\)/);
  const appVersion = load('model/AppVersion');
  assert.equal(appVersion.APP_VERSION_NAME, '0.3.6');
  assert.equal(appVersion.APP_VERSION_CODE, 100020);
});

test('round 18: 通知发布记录 + 首开标记真实落盘（假 Preferences 重开验证）', async () => {
  const map = {};
  const fakePrefs = {
    get: async (k, d) => (Object.prototype.hasOwnProperty.call(map, k) ? map[k] : d),
    put: async (k, v) => { map[k] = v; },
    flush: async () => {}
  };
  const { AppStore } = loadAppStoreWithPrefs(fakePrefs);
  const first = new AppStore();
  await first.init({});
  assert.equal(first.notifyLaunchPromptVersion, '');
  assert.equal(first.notifyLastResult, null);
  await first.saveNotifyLaunchPromptVersion('0.3.2');
  await first.saveNotifyLastResult({ at: 123, ok: true, kind: 'progress', code: 0, reason: '成功' });

  const reopened = new AppStore();
  await reopened.init({});
  assert.equal(reopened.notifyLaunchPromptVersion, '0.3.2');
  assert.ok(reopened.notifyLastResult !== null);
  assert.equal(reopened.notifyLastResult.ok, true);
  assert.equal(reopened.notifyLastResult.kind, 'progress');
  assert.equal(reopened.notifyLastResult.at, 123);
  // 重开读到 0.3.2 → 同一版本不再自动弹；落盘的记录 → 设置页显示「最近一次通知发布：成功 · …」
  assert.equal(notifModel.shouldRequestNotificationOnLaunch(false, '0.3.2', reopened.notifyLaunchPromptVersion), false);
  assert.match(notifModel.notifyResultText(reopened.notifyLastResult), /成功/);
});

// ============================================================================
// Round 19: 新图标（白底蓝青茉莉花 + 同步箭头）+ 改名 Moli List（0.3.4）
// ============================================================================
const zlib19 = require('node:zlib');

function pngInfo19(rel) {
  const buf = fs.readFileSync(path.join(__dirname, '..', rel));
  assert.deepEqual([...buf.subarray(0, 8)], [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], rel + ' 必须是 PNG');
  return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20), bitDepth: buf[24], colorType: buf[25], buf };
}

function decodePng19(rel) {
  const info = pngInfo19(rel);
  const buf = info.buf;
  let pos = 8; const idat = [];
  while (pos < buf.length) {
    const len = buf.readUInt32BE(pos);
    const tag = buf.toString('ascii', pos + 4, pos + 8);
    if (tag === 'IDAT') idat.push(buf.subarray(pos + 8, pos + 8 + len));
    pos += 12 + len;
    if (tag === 'IEND') break;
  }
  assert.equal(info.bitDepth, 8, rel + ' 8-bit');
  const bpp = info.colorType === 6 ? 4 : 3;
  assert.ok(info.colorType === 2 || info.colorType === 6, rel + ' RGB/RGBA');
  const raw = zlib19.inflateSync(Buffer.concat(idat));
  const stride = info.width * bpp;
  let p = 0; let prev = Buffer.alloc(stride); const rows = [];
  for (let y = 0; y < info.height; y++) {
    const filter = raw[p++];
    const line = Buffer.from(raw.subarray(p, p + stride)); p += stride;
    if (filter === 1) { for (let i = bpp; i < stride; i++) line[i] = (line[i] + line[i - bpp]) & 255; }
    else if (filter === 2) { for (let i = 0; i < stride; i++) line[i] = (line[i] + prev[i]) & 255; }
    else if (filter === 3) {
      for (let i = 0; i < stride; i++) {
        const left = i >= bpp ? line[i - bpp] : 0;
        line[i] = (line[i] + ((left + prev[i]) >> 1)) & 255;
      }
    } else if (filter === 4) {
      for (let i = 0; i < stride; i++) {
        const a = i >= bpp ? line[i - bpp] : 0; const b = prev[i]; const c = i >= bpp ? prev[i - bpp] : 0;
        const pp = a + b - c; const pa = Math.abs(pp - a); const pb = Math.abs(pp - b); const pc = Math.abs(pp - c);
        const pr = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c);
        line[i] = (line[i] + pr) & 255;
      }
    }
    rows.push(line); prev = line;
  }
  return { width: info.width, height: info.height, colorType: info.colorType, bpp, rows };
}

function px19(img, x, y) {
  const r = img.rows[y]; const i = x * img.bpp;
  return img.colorType === 6 ? [r[i], r[i + 1], r[i + 2], r[i + 3]] : [r[i], r[i + 1], r[i + 2]];
}

function walkSrc19(dir, out = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, ent.name);
    if (ent.isDirectory()) walkSrc19(p, out);
    else if (/\.(ets|json|json5)$/.test(ent.name)) out.push(p);
  }
  return out;
}

test('round 19: 改名 Moli List —— 应用显示名 / 卡片名 / 关于页 / 通知标题 / 设置页品牌', () => {
  const appJson = JSON.parse(fs.readFileSync(path.join(__dirname, '../AppScope/app.json5'), 'utf8'));
  assert.equal(appJson.app.bundleName, 'com.molisync.app', '包名不变（覆盖安装、数据不丢）');
  assert.equal(appJson.app.versionName, '0.3.6');
  assert.equal(appJson.app.versionCode, 100020);
  assert.equal(appJson.app.icon, '$media:layered_image');
  assert.equal(appJson.app.label, '$string:app_name');

  const appStrings = JSON.parse(fs.readFileSync(path.join(__dirname, '../AppScope/resources/base/element/string.json'), 'utf8')).string;
  assert.equal(appStrings.find((s) => s.name === 'app_name').value, 'Moli List');
  const entryStrings = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/element/string.json'), 'utf8')).string;
  const sm = Object.fromEntries(entryStrings.map((s) => [s.name, s.value]));
  assert.equal(sm.EntryAbility_label, 'Moli List', '桌面应用显示名');
  assert.equal(sm.widget_display_name, 'Moli List · 任务卡片', '桌面卡片名');
  for (const k of ['module_desc', 'EntryAbility_desc', 'EntryAbility_label', 'widget_display_name', 'EntryFormAbility_label', 'EntryFormAbility_desc']) {
    assert.ok(sm[k].includes('Moli List'), k + ' 应是 Moli List 品牌');
  }
  for (const s of [...appStrings, ...entryStrings]) assert.equal(s.value.includes('茉莉'), false, '旧中文名不再出现在资源里: ' + s.name);

  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /Text\('Moli List'\)/);
  assert.match(settings, /版本 0\.3\.6（versionCode 100020）· 包名 com\.molisync\.app/);
  assert.equal(settings.includes('茉莉同步'), false, '设置页不再出现旧品牌');
  assert.match(settings, /Text\('Moli List · 任务卡片（2×2 \/ 2×4）'\)/);
  assert.match(settings, /找到「Moli List」/);

  const notif = fs.readFileSync(path.join(base, 'model/NotificationModel.ets'), 'utf8');
  assert.match(notif, /title: `Moli List · \$\{taskName\}`/);
  assert.equal(notif.includes('茉莉同步'), false);
  assert.equal(logExport.EXPORT_HEADER, 'Moli List · 操作日志导出');

  // 全量用户可见源码（entry/src/main + AppScope）不再出现旧中文品牌
  for (const f of [...walkSrc19(path.join(__dirname, '../entry/src/main')), ...walkSrc19(path.join(__dirname, '../AppScope'))]) {
    assert.equal(fs.readFileSync(f, 'utf8').includes('茉莉'), false, '旧品牌残留: ' + f);
  }
});

test('round 19: 新图标资源 —— 1024 分层前景/背景 + 各尺寸 PNG 存在且符合规范', () => {
  for (const dir of ['AppScope/resources/base/media', 'entry/src/main/resources/base/media']) {
    const layered = JSON.parse(fs.readFileSync(path.join(__dirname, '..', dir, 'layered_image.json'), 'utf8'));
    assert.equal(layered['layered-image'].background, '$media:background');
    assert.equal(layered['layered-image'].foreground, '$media:foreground');

    const bg = decodePng19(dir + '/background.png');
    assert.equal(bg.width, 1024); assert.equal(bg.height, 1024);
    assert.equal(bg.colorType, 2, '背景必须为不透明 RGB（无 alpha 通道）');
    assert.deepEqual(px19(bg, 0, 0), [255, 255, 255], '白底');
    assert.deepEqual(px19(bg, 512, 512), [255, 255, 255], '白底');
    assert.deepEqual(px19(bg, 1023, 1023), [255, 255, 255], '白底 (无透明内边距)');

    const fg = decodePng19(dir + '/foreground.png');
    assert.equal(fg.width, 1024); assert.equal(fg.height, 1024);
    assert.equal(fg.colorType, 6, '前景必须为透明底 RGBA');
    assert.equal(px19(fg, 0, 0)[3], 0, '前景四角透明');
    assert.equal(px19(fg, 1023, 1023)[3], 0);
    const c = px19(fg, 512, 512);
    assert.equal(c[3], 255, '中心不透明');
    assert.ok(c[2] > 150 && c[1] > 100 && c[0] < 80, '中心是蓝青茉莉花（不是旧绿色图标）: ' + c);
    // 主体在安全区内（不贴边、不被圆角裁切），且没有拉伸（源图 bbox 817x806 等比保留）
    let minx = 9999, miny = 9999, maxx = -1, maxy = -1;
    for (let y = 0; y < 1024; y++) {
      for (let x = 0; x < 1024; x++) {
        if (fg.rows[y][x * 4 + 3] > 0) {
          if (x < minx) minx = x; if (x > maxx) maxx = x;
          if (y < miny) miny = y; if (y > maxy) maxy = y;
        }
      }
    }
    assert.ok(minx >= 64 && miny >= 64 && maxx <= 960 && maxy <= 960, '前景主体在安全区内: ' + [minx, miny, maxx, maxy]);
    assert.ok(Math.abs((maxx - minx) / (maxy - miny) - 817 / 806) < 0.03, '前景未拉伸（宽高比与源图一致）');
  }
  assert.ok(fs.readFileSync(path.join(__dirname, '../AppScope/resources/base/media/foreground.png'))
    .equals(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/media/foreground.png'))), 'AppScope 与 entry 前景一致');
  assert.ok(fs.readFileSync(path.join(__dirname, '../AppScope/resources/base/media/background.png'))
    .equals(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/media/background.png'))), 'AppScope 与 entry 背景一致');

  // 各尺寸：启动页 / 关于页 / 多尺寸资源（小尺寸清晰：浅色底 + 蓝青主体）
  for (const s of [48, 72, 96, 128, 192, 256, 512]) {
    const info = pngInfo19('entry/src/main/resources/base/media/' + (s === 256 ? 'app_icon.png' : `app_icon_${s}.png`));
    assert.equal(info.width, s); assert.equal(info.height, s); assert.equal(info.colorType, 2);
  }
  for (const s of [48, 72, 96, 128, 192, 256, 512]) {
    const info = pngInfo19('docs/icon-assets/icon-' + s + '.png');
    assert.equal(info.width, s); assert.equal(info.height, s);
  }
  const st = pngInfo19('entry/src/main/resources/base/media/startIcon.png');
  assert.equal(st.width, 256); assert.equal(st.height, 256);
  const small = decodePng19('entry/src/main/resources/base/media/app_icon_48.png');
  assert.deepEqual(px19(small, 0, 0), [255, 255, 255], '48 小尺寸无黑边');
  const centerSmall = px19(small, 24, 24);
  assert.ok(centerSmall[2] > 120 && centerSmall[0] < 120, '48 小尺寸主体仍是蓝青色');

  const moduleJson = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8'));
  const ab = moduleJson.module.abilities[0];
  assert.equal(ab.icon, '$media:layered_image', '应用图标用新分层图标');
  assert.equal(ab.startWindowIcon, '$media:startIcon');
  const form = moduleJson.module.extensionAbilities.find((e) => e.name === 'EntryFormAbility');
  assert.equal(form.icon, '$media:layered_image', '桌面卡片（FormExtensionAbility）图标也用新分层图标');
  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /Image\(\$r\('app\.media\.app_icon'\)\)/, '关于页使用新图标');
});

test('round 19: 上架准备自查 —— 权限只留必需、隐私文案（Token 只存本机）、版本 0.3.6', () => {
  const moduleJson = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8'));
  const perms = moduleJson.module.requestPermissions.map((p) => p.name).sort();
  assert.deepEqual(perms, ['ohos.permission.INTERNET', 'ohos.permission.VIBRATE'],
    '只保留必需权限：INTERNET（访问用户配置的 OpenList 服务器）+ VIBRATE（轻触反馈，可关）');
  const raw = fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8');
  assert.equal(raw.includes('GET_NETWORK_INFO'), false, '未使用的 GET_NETWORK_INFO 已删除');
  assert.equal(raw.includes('KEEP_BACKGROUND_RUNNING'), false);
  assert.equal(raw.includes('backgroundModes'), false);

  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /token 只存本机/i, '隐私文案写明 Token 只存本机');
  assert.match(settings, /不写日志/);
  assert.match(settings, /不上传第三方/);
  assert.match(settings, /不随日志导出/);
  assert.match(settings, /INTERNET/);
  assert.match(settings, /VIBRATE/);
  assert.match(settings, /不申请存储、相机、麦克风、位置、通讯录等权限/);

  const appVersion = load('model/AppVersion');
  assert.equal(appVersion.APP_VERSION_NAME, '0.3.6');
  assert.equal(appVersion.APP_VERSION_CODE, 100020);
});

test('round 20: 首次启动隐私弹窗 —— 同意前不联网；关于页有隐私政策入口与联系邮箱', () => {
  const privacy = load('model/PrivacyModel');
  assert.equal(privacy.PRIVACY_POLICY_VERSION, '2026-12-25');
  assert.equal(privacy.PRIVACY_CONTACT_EMAIL, 'Aa270970@163.com');
  assert.equal(privacy.needsPrivacyConsent(''), true, '从没同意过要弹窗');
  assert.equal(privacy.needsPrivacyConsent('2025-01-01'), true, '旧版本同意要重新弹窗');
  assert.equal(privacy.needsPrivacyConsent(privacy.PRIVACY_POLICY_VERSION), false);
  assert.equal(privacy.privacyAllowsNetwork(''), false, '同意前不允许联网');
  assert.equal(privacy.privacyAllowsNetwork('2025-01-01'), false);
  assert.equal(privacy.privacyAllowsNetwork(privacy.PRIVACY_POLICY_VERSION), true);
  assert.ok(privacy.PRIVACY_CONSENT_SUMMARY.some((l) => l.includes('不会联网')));
  assert.ok(privacy.PRIVACY_CONSENT_SUMMARY.some((l) => l.includes('Aa270970@163.com')));
  for (const kw of ['隐私政策', '权限', '不收集', 'Token']) {
    assert.ok(privacy.PRIVACY_SECTIONS.some((s) => (s.title + s.body).includes(kw)), '隐私政策包含 ' + kw);
  }
  assert.ok(privacy.PRIVACY_POLICY_TITLE.includes('Moli List'));
  assert.equal(JSON.stringify(privacy.PRIVACY_SECTIONS).includes('茉莉'), false, '隐私政策用新品牌名');

  const indexSrc = fs.readFileSync(path.join(base, 'pages/Index.ets'), 'utf8');
  // 首次启动：未同意 → 只显示弹窗并 return，绝不调用 onAppLaunch / refreshAllTaskProgress
  const gate = indexSrc.match(/if \(needsPrivacyConsent\(runtime\.store\.privacyConsentVersion\)\) \{[\s\S]*?\n      \}/);
  assert.ok(gate, 'Index 启动时先判断隐私同意');
  assert.equal(gate[0].includes('onAppLaunch'), false, '未同意分支不启动联网流程');
  assert.equal(gate[0].includes('refreshAllTaskProgress'), false);
  assert.match(gate[0], /this\.showPrivacy = true/);
  assert.match(gate[0], /return;/);
  // 同意后 → 落盘 + 放开闸门 + 继续启动流程
  assert.match(indexSrc, /runtime\.store\.savePrivacyConsent\(PRIVACY_POLICY_VERSION\)/);
  assert.match(indexSrc, /runtime\.markPrivacyConsented\(PRIVACY_POLICY_VERSION\)/);
  assert.match(indexSrc, /this\.startAfterPrivacyConsent\(\)/);
  // 不同意 → 退出，不联网
  assert.match(indexSrc, /ctx\.terminateSelf\(\)/);
  // 弹窗在 build 里显示
  assert.match(indexSrc, /if \(this\.showPrivacy\) \{\s*this\.privacyConsentDialog\(\)/);
  // 全文件里 onAppLaunch / refreshAllTaskProgress 只出现在同意之后才调用的 startAfterPrivacyConsent 里
  assert.equal((indexSrc.match(/runtime\.onAppLaunch\(\)/g) || []).length, 1);
  assert.ok(indexSrc.indexOf('private startAfterPrivacyConsent') < indexSrc.indexOf('runtime.onAppLaunch()'));
  assert.equal((indexSrc.match(/runtime\.refreshAllTaskProgress\(\)/g) || []).length, 1);
  assert.ok(indexSrc.indexOf('private startAfterPrivacyConsent') < indexSrc.indexOf('runtime.refreshAllTaskProgress()'));

  // Runtime 闸门：三个自动联网入口都在最前面拦截未同意
  const runtimeSrc = fs.readFileSync(path.join(base, 'ui/Runtime.ets'), 'utf8');
  assert.match(runtimeSrc, /privacyConsentVersion: string = '';/);
  assert.match(runtimeSrc, /hasPrivacyConsent\(\): boolean \{ return !needsPrivacyConsent\(this\.privacyConsentVersion\); \}/);
  assert.match(runtimeSrc, /markPrivacyConsented\(version: string\): void/);
  const gateCount = (runtimeSrc.match(/if \(!this\.hasPrivacyConsent\(\)\) return;/g) || []).length;
  assert.ok(gateCount >= 3, '至少 onAppForeground / refreshAllTaskProgress / onAppLaunch 三处闸门，实际 ' + gateCount);
  for (const fn of ['onAppForeground', 'refreshAllTaskProgress', 'onAppLaunch']) {
    const at = runtimeSrc.indexOf('async ' + fn + '(');
    assert.ok(at >= 0, fn);
    assert.ok(runtimeSrc.slice(at, at + 200).includes('if (!this.hasPrivacyConsent()) return;'), fn + ' 入口先查隐私同意');
  }

  // 桌面卡片（独立进程）手动刷新同样先读同意版本
  const formSrc = fs.readFileSync(path.join(base, 'entryformability/EntryFormAbility.ets'), 'utf8');
  assert.match(formSrc, /PrivacyStore\.readConsentVersion\(this\.context\)/);
  assert.match(formSrc, /if \(needsPrivacyConsent\(v\)\)/);
  assert.ok(formSrc.indexOf('PrivacyStore.readConsentVersion') < formSrc.indexOf('beginManualRefreshNow(formId'));
  const storeSrc = fs.readFileSync(path.join(base, 'data/PrivacyStore.ets'), 'utf8');
  assert.match(storeSrc, /const CONSENT_KEY: string = 'privacyConsentVersion'/);

  // 关于页：隐私政策入口 + 联系邮箱
  const settings = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.match(settings, /查看隐私政策/);
  assert.match(settings, /PRIVACY_CONTACT_EMAIL/);
  assert.match(settings, /privacyPolicySheet/);
  assert.match(settings, /showPrivacyPolicy = true/);
  assert.equal(settings.includes('茉莉'), false);

  // 权限：只剩必需的两个，且 reason 具体（非空、非占位）、usedScene 明确
  const moduleJson = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/module.json5'), 'utf8'));
  const strings = JSON.parse(fs.readFileSync(path.join(__dirname, '../entry/src/main/resources/base/element/string.json'), 'utf8')).string;
  const sm = Object.fromEntries(strings.map((s) => [s.name, s.value]));
  assert.equal(moduleJson.module.requestPermissions.length, 2);
  for (const p of moduleJson.module.requestPermissions) {
    assert.ok(p.reason && p.reason.startsWith('$string:'), p.name + ' 有 reason 资源');
    const reason = sm[p.reason.replace('$string:', '')];
    assert.ok(reason && reason.length >= 10, p.name + ' reason 具体');
    assert.equal(/待补充|TODO|占位/.test(reason), false);
    assert.ok(p.usedScene && Array.isArray(p.usedScene.abilities) && p.usedScene.abilities.length > 0, p.name + ' usedScene');
    assert.equal(p.usedScene.when, 'inuse', p.name + ' when inuse');
  }
  assert.ok(sm.permission_reason_internet.includes('OpenList'), 'INTERNET reason 说明用途');
  assert.ok(sm.permission_reason_vibrate.includes('轻触反馈'), 'VIBRATE reason 说明用途');
});

test('round 20: 发布签名配置可切换（release 默认 / debug 保留），签名材料与口令不进仓库', () => {
  const root = path.join(__dirname, '..');
  const bp = JSON.parse(fs.readFileSync(path.join(root, 'build-profile.json5'), 'utf8'));
  const product = bp.app.products.find((p) => p.name === 'default');
  assert.equal(product.signingConfig, 'release', '默认产品用发布签名');
  assert.equal(product.output.artifactName, 'MoliList-v0.3.6-release');
  assert.deepEqual(bp.app.buildModeSet.map((m) => m.name), ['debug', 'release']);

  const ignore = fs.readFileSync(path.join(root, '.gitignore'), 'utf8');
  for (const pat of ['.sign/', '.signing/', '*.p12', '*.cer', '*.p7b', '*password*']) {
    assert.ok(ignore.includes(pat), '.gitignore 包含 ' + pat);
  }

  assert.deepEqual(bp.app.signingConfigs, [], '公开配置不得嵌入本地签名材料');
  assert.ok(ignore.includes('scripts/prepare_local_signing.cjs'));
  for (const dir of ['.sign', '.signing']) {
    const folder = path.join(root, dir);
    if (!fs.existsSync(folder)) continue;
    for (const entry of fs.readdirSync(folder, { recursive: true, withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const stat = fs.statSync(path.join(entry.parentPath, entry.name));
      assert.equal(stat.mode & 0o077, 0, '本地签名文件只对本人可读');
    }
  }

  const skip = new Set(['.git', 'node_modules', 'oh_modules', '.hvigor', '.hvigor-user', 'build', '.signing', '.sign', 'docs', 'tests']);
  const found = [];
  (function walk(dir) {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (skip.has(e.name)) continue;
      const full = path.join(dir, e.name);
      if (e.isDirectory()) walk(full);
      else if (/\.(p12|pfx|cer|crt|p7b|csr|pem|key|jks|keystore|mobileprovision)$/i.test(e.name)) found.push(full);
    }
  })(root);
  assert.deepEqual(found, [], '源码树不得出现签名材料文件');
});

// ============================================================================
// Round 21: 上架自检 UX 整改（0.3.4）
//   ① 全仓 SymbolGlyph 实际宽/高 ≥ 12vp 静态审计（按 SDK 字形 advance 比例）
//   ② 全仓可滑动容器都设置官方 edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
// ============================================================================

// 用 SDK HMSymbolVF.ttf 的 hmtx advance 实测（unitsPerEm = 1000）：
//   chevron_left / chevron_right: advance 500 → 实际宽 = fontSize × 0.5，高 = fontSize
//   本轮用到的其它 sys.symbol.*: advance 1000 → 实际宽 = 高 = fontSize
// 0.3.3 云测抓到「SymbolGlyph 实际尺寸 7×14 vp」就是 chevron_right fontSize 14 → 7×14。
const R21_NARROW_GLYPH_RATIO = { chevron_left: 0.5, chevron_right: 0.5 };
// 白名单：本轮没有保留任何 < 12vp 的 SymbolGlyph（没有纯装饰点豁免）。
// 将来若要保留，必须逐条 { file, control, reason } 写明理由。
const R21_ICON_SIZE_WHITELIST = [];

function r21EtsFiles() {
  const out = [];
  (function walk(dir) {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.endsWith('.ets')) out.push(p);
    }
  })(base);
  return out;
}

// 从 openIndex 处的 '(' 开始，返回平衡括号内的文本。
function r21ParenBody(src, openIndex) {
  let depth = 0;
  for (let i = openIndex; i < src.length; i++) {
    if (src[i] === '(') depth++;
    else if (src[i] === ')') { depth--; if (depth === 0) return src.slice(openIndex + 1, i); }
  }
  return '';
}

// 扫出所有 SymbolGlyph：符号名、fontSize（含三元取最小）、估算实际宽。
function r21ScanSymbolGlyphs() {
  const found = [];
  for (const file of r21EtsFiles()) {
    const src = fs.readFileSync(file, 'utf8');
    const re = /SymbolGlyph\s*\(/g;
    let m;
    while ((m = re.exec(src)) !== null) {
      const open = m.index + m[0].length - 1;
      const callBody = r21ParenBody(src, open);
      const close = open + callBody.length + 1; // index of the closing ')'
      const rest = src.slice(close + 1).split('\n');
      let chain = rest[0];
      for (let k = 1; k < rest.length; k++) {
        if (rest[k].trim().startsWith('.')) chain += '\n' + rest[k];
        else break;
      }
      const fsm = chain.match(/\.fontSize\s*\(/);
      let minFontSize = 16; // SymbolGlyph 未设 fontSize 默认 16fp
      if (fsm) {
        const body = r21ParenBody(chain, fsm.index + fsm[0].length - 1);
        const nums = (body.match(/\d+(?:\.\d+)?/g) || []).map(Number);
        if (nums.length > 0) minFontSize = Math.min(...nums);
      }
      const names = [...callBody.matchAll(/sys\.symbol\.([A-Za-z0-9_]+)/g)].map((x) => x[1]);
      let ratio = 1;
      for (const n of names) if (R21_NARROW_GLYPH_RATIO[n] !== undefined) ratio = Math.min(ratio, R21_NARROW_GLYPH_RATIO[n]);
      found.push({
        file: path.relative(path.join(__dirname, '..'), file),
        line: src.slice(0, m.index).split('\n').length,
        names,
        minFontSize,
        width: Number((minFontSize * ratio).toFixed(2)),
        ratio
      });
    }
  }
  return found;
}

test('round 21: 全仓 SymbolGlyph 实际宽/高 ≥ 12vp（按 SDK 字形 advance 比例），无白名单豁免', () => {
  const glyphs = r21ScanSymbolGlyphs();
  assert.ok(glyphs.length >= 100, '扫到 SymbolGlyph 数量: ' + glyphs.length);
  assert.equal(R21_ICON_SIZE_WHITELIST.length, 0, '本轮白名单为空：没有保留 <12vp 的图标/装饰点');
  for (const w of R21_ICON_SIZE_WHITELIST) assert.ok(w.reason && w.reason.length >= 4, '白名单必须逐条写理由');

  const bad = glyphs.filter((g) => g.minFontSize < 12 - 1e-9 || g.width < 12 - 1e-9);
  assert.deepEqual(bad, [], '存在宽或高 < 12vp 的 SymbolGlyph: ' + JSON.stringify(bad));

  // 云测抓到的 7×14vp 控件 = 同步任务首页 serverCard 的「管理 >」chevron_right。
  // 现在必须 fontSize 24（chevron_right advance 0.5 → 12×24）。
  const tasks = fs.readFileSync(path.join(base, 'ui/TasksPage.ets'), 'utf8');
  assert.match(tasks, /'管理'[^\n]*\n\s*SymbolGlyph\(\$r\('sys\.symbol\.chevron_right'\)\)\.fontSize\(24\)/,
    'serverCard「管理」右侧 chevron 已放大到 12×24');
  assert.equal(/chevron_right'\)\)\.fontSize\((1[0-9]|2[0-3])\)/.test(tasks), false, 'TasksPage 不再有 <24 的 chevron_right');

  // 所有 chevron_left / chevron_right 都不得再出现 fontSize < 24
  for (const g of glyphs) {
    if (g.names.includes('chevron_left') || g.names.includes('chevron_right')) {
      assert.ok(g.minFontSize >= 24, `${g.file}:${g.line} chevron fontSize=${g.minFontSize} 应 ≥ 24（宽 0.5×）`);
    }
  }
});

test('round 21: 全仓可滑动容器都设置官方 edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })', () => {
  const files = r21EtsFiles();
  const counts = [];
  for (const file of files) {
    const src = fs.readFileSync(file, 'utf8');
    const cont = (src.match(/\b(?:Scroll|List|Grid|WaterFlow)\s*\(/g) || []).length;
    if (cont === 0) continue;
    const edge = (src.match(/\.edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: false \}\)/g) || []).length;
    counts.push({ file: path.relative(path.join(__dirname, '..'), file), cont, edge });
    assert.equal(edge, cont, '可滑动容器数量与 edgeEffect 数一致: ' + file);
    assert.equal(/edgeEffect\(\s*EdgeEffect\.None/.test(src), false, '不得显式设 EdgeEffect.None: ' + file);
    assert.equal(/alwaysEnabled:\s*true/.test(src), false, 'content 不足一屏时不开启假滚动: ' + file);
    // 不自创回弹动画、不逐帧喂滚动进度
    assert.equal(/onScrollFrameBegin|scrollBy\(|onScroll\(/.test(src), false, '未自创滚动补偿: ' + file);
  }
  const card = counts.find(count => count.file.endsWith('/widget/pages/TaskWidgetCard.ets'));
  assert.equal(card?.cont, 1, '第二十三轮卡片新增一个 List');
  const app = counts.filter(count => count !== card);
  assert.equal(app.reduce((total, count) => total + count.cont, 0), 13, '保留 App 内 13 个原有可滑动容器');
  assert.equal(app.length, 11, 'App 内仍涉及 11 个文件');

  // 云测警告项的两个页面必须显式设置
  const te = fs.readFileSync(path.join(base, 'ui/TaskEditor.ets'), 'utf8');
  assert.equal((te.match(/\bScroll\s*\(/g) || []).length, 1, '新建任务页有 1 个 Scroll');
  assert.match(te, /\.layoutWeight\(1\)\.scrollBar\(BarState\.Off\)\s*\n\s*\.edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: false \}\)/,
    '新建任务 Scroll 已设 edgeEffect');
  const st = fs.readFileSync(path.join(base, 'ui/SettingsPage.ets'), 'utf8');
  assert.equal((st.match(/\bScroll\s*\(/g) || []).length, 2, '设置页有 2 个 Scroll（主页面 + 隐私政策 sheet）');
  assert.equal((st.match(/\.edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: false \}\)/g) || []).length, 2,
    '设置页两个 Scroll 都设 edgeEffect');
  assert.match(st, /\.width\('100%'\)\.height\('100%'\)\.scrollBar\(BarState\.Off\)\s*\n\s*\.edgeEffect\(EdgeEffect\.Spring, \{ alwaysEnabled: false \}\)/,
    '设置主页全屏 Scroll 已设 edgeEffect');

  // 可滑动容器若伴随 Refresh 下拉刷新，需有独立刷新按钮（alwaysEnabled:false 时短内容下拉刷新按官方不生效）
  for (const f of ['ui/BrowsePage.ets', 'ui/FolderPicker.ets', 'ui/ProgressPage.ets']) {
    const s = fs.readFileSync(path.join(base, f), 'utf8');
    assert.match(s, /Refresh\(\{ refreshing: \$\$this\.refreshing \}\)/, f + ' 有 Refresh');
    assert.match(s, /arrow_clockwise/, f + ' 有手动刷新按钮兜底');
  }
});

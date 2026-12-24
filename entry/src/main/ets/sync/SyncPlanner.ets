// Pure sync comparison logic. No ArkUI / network imports so it can be unit-tested alone.

export interface SyncFileRef {
  relPath: string;
  size: number;
}

export interface SyncPlanOptions {
  whitelistMode: boolean;
  whitelistExts: string[];
  blacklistExts: string[];
  sizeMismatch: string; // 'overwrite' | 'skip'
  deleteExtra: boolean;
}

export interface PlanEntry {
  relPath: string;
  size: number;
  overwrite: boolean;
  reason: string;
}

export interface DeleteEntry {
  relPath: string;
  size: number;
}

export interface SyncPlan {
  copy: PlanEntry[];
  skipped: PlanEntry[];
  deletes: DeleteEntry[];
  missingDirs: string[];
}

export interface CopyBatch {
  srcDir: string;
  dstDir: string;
  names: string[];
  relPaths: string[];
  overwrite: boolean;
}

export function normalizeRelPath(input: string): string {
  const replaced = input.trim().replace(/\\/g, '/');
  const parts: string[] = [];
  const segments = replaced.split('/');
  for (const segment of segments) {
    if (segment.length === 0 || segment === '.') continue;
    if (segment === '..') { parts.pop(); continue; }
    parts.push(segment);
  }
  return parts.join('/');
}

export function normalizeDirPath(input: string): string {
  return '/' + normalizeRelPath(input);
}

export function joinRoot(root: string, rel: string): string {
  const base = normalizeDirPath(root);
  const child = normalizeRelPath(rel);
  if (child.length === 0) return base;
  return (base === '/' ? '' : base) + '/' + child;
}

export function parentRel(rel: string): string {
  const index = rel.lastIndexOf('/');
  return index < 0 ? '' : rel.substring(0, index);
}

export function baseName(rel: string): string {
  const index = rel.lastIndexOf('/');
  return index < 0 ? rel : rel.substring(index + 1);
}

export function extOf(path: string): string {
  const name = baseName(path);
  const dot = name.lastIndexOf('.');
  if (dot <= 0 || dot === name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

export function normalizeExts(list: string[]): string[] {
  const result: string[] = [];
  const seen = new Set<string>();
  for (const raw of list) {
    let ext = raw.trim().toLowerCase();
    while (ext.startsWith('.')) ext = ext.substring(1);
    if (ext.length === 0 || seen.has(ext)) continue;
    seen.add(ext);
    result.push(ext);
  }
  return result;
}

// Splits an editable comma/space separated suffix list.
export function splitExtText(text: string): string[] {
  const parts = text.replace(/[,;，；、\s]+/g, ' ').split(' ');
  return normalizeExts(parts);
}

export function validateTaskPaths(sourcePath: string, targetPath: string): string {
  if (sourcePath.trim().length === 0 || targetPath.trim().length === 0) return '请填写源路径和目标路径';
  const source = normalizeDirPath(sourcePath);
  const target = normalizeDirPath(targetPath);
  if (source === target) return '源路径与目标路径不能相同';
  if (source === '/') return '源路径不能是根目录 /（目标一定在源内部，会递归自我复制）';
  if (target.startsWith(source + '/')) return '目标路径不能位于源路径内部，否则会递归自我复制';
  return '';
}

function sortPlanEntries(list: PlanEntry[]): void {
  list.sort((a: PlanEntry, b: PlanEntry): number => a.relPath < b.relPath ? -1 : (a.relPath > b.relPath ? 1 : 0));
}

function depthOf(rel: string): number {
  if (rel.length === 0) return 0;
  let n = 1;
  for (let i = 0; i < rel.length; i++) if (rel.charAt(i) === '/') n++;
  return n;
}

export function planSync(sourceFiles: SyncFileRef[], targetFiles: SyncFileRef[], options: SyncPlanOptions,
  sourceDirs: string[], targetDirs: string[]): SyncPlan {
  const targetMap = new Map<string, SyncFileRef>();
  for (const file of targetFiles) targetMap.set(file.relPath, file);
  const sourceSet = new Set<string>();
  const black = new Set<string>(normalizeExts(options.blacklistExts));
  const white = new Set<string>(normalizeExts(options.whitelistExts));

  const copy: PlanEntry[] = [];
  const skipped: PlanEntry[] = [];
  const ordered = sourceFiles.slice().sort((a: SyncFileRef, b: SyncFileRef): number =>
    a.relPath < b.relPath ? -1 : (a.relPath > b.relPath ? 1 : 0));

  for (const file of ordered) {
    sourceSet.add(file.relPath);
    const ext = extOf(file.relPath);
    if (ext.length > 0 && black.has(ext)) {
      skipped.push({ relPath: file.relPath, size: file.size, overwrite: false, reason: `黑名单后缀 .${ext}，已跳过` });
      continue;
    }
    if (options.whitelistMode && (ext.length === 0 || !white.has(ext))) {
      const reason = ext.length > 0 ? `不在白名单后缀 .${ext} 内，已跳过` : '无后缀文件不在白名单内，已跳过';
      skipped.push({ relPath: file.relPath, size: file.size, overwrite: false, reason: reason });
      continue;
    }
    const existing = targetMap.get(file.relPath);
    if (existing === undefined) {
      copy.push({ relPath: file.relPath, size: file.size, overwrite: false, reason: '目标不存在，新增' });
      continue;
    }
    if (existing.size === file.size) {
      skipped.push({ relPath: file.relPath, size: file.size, overwrite: false, reason: '目标已存在且大小一致，跳过' });
      continue;
    }
    if (options.sizeMismatch === 'overwrite') {
      copy.push({ relPath: file.relPath, size: file.size, overwrite: true,
        reason: `大小不一致（${existing.size} → ${file.size}），覆盖` });
    } else {
      skipped.push({ relPath: file.relPath, size: file.size, overwrite: false,
        reason: `大小不一致（${existing.size} → ${file.size}），按设置跳过` });
    }
  }

  const deletes: DeleteEntry[] = [];
  if (options.deleteExtra) {
    const orderedTargets = targetFiles.slice().sort((a: SyncFileRef, b: SyncFileRef): number =>
      a.relPath < b.relPath ? -1 : (a.relPath > b.relPath ? 1 : 0));
    for (const targetFile of orderedTargets) {
      if (sourceSet.has(targetFile.relPath)) continue;
      const ext = extOf(targetFile.relPath);
      if (ext.length > 0 && black.has(ext)) continue; // blacklist entries are protected from deletion
      deletes.push({ relPath: targetFile.relPath, size: targetFile.size });
    }
  }

  const targetDirSet = new Set<string>();
  for (const dir of targetDirs) targetDirSet.add(dir);
  const missingDirs: string[] = [];
  const seenDirs = new Set<string>();
  for (const dir of sourceDirs) {
    if (dir.length === 0 || targetDirSet.has(dir) || seenDirs.has(dir)) continue;
    seenDirs.add(dir);
    missingDirs.push(dir);
  }
  missingDirs.sort((a: string, b: string): number => {
    const da = depthOf(a); const db = depthOf(b);
    if (da !== db) return da - db;
    return a < b ? -1 : (a > b ? 1 : 0);
  });

  const plan: SyncPlan = { copy: copy, skipped: skipped, deletes: deletes, missingDirs: missingDirs };
  sortPlanEntries(plan.copy);
  sortPlanEntries(plan.skipped);
  return plan;
}

// 第十轮：一次运行内把全部待复制文件下发给 OpenList。按源/目标目录分组后，
// 同一批次用 /api/fs/copy 的 names[] 一次提交；单批上限 100 个，超过才分片。
// 服务器自己按 OpenList 的并发设置排队，手机端不再逐个控制提交节奏。
export const COPY_CHUNK_SIZE: number = 100;

export function buildCopyBatches(entries: PlanEntry[], sourceRoot: string, targetRoot: string,
  chunkSize: number = 20): CopyBatch[] {
  const groups = new Map<string, PlanEntry[]>();
  const order: string[] = [];
  for (const entry of entries) {
    const dir = parentRel(entry.relPath);
    let list = groups.get(dir);
    if (list === undefined) {
      list = [];
      groups.set(dir, list);
      order.push(dir);
    }
    list.push(entry);
  }
  order.sort((a: string, b: string): number => a < b ? -1 : (a > b ? 1 : 0));
  const size = chunkSize > 0 ? chunkSize : 20;
  const batches: CopyBatch[] = [];
  for (const dir of order) {
    const list = groups.get(dir) as PlanEntry[];
    for (let i = 0; i < list.length; i += size) {
      const chunk = list.slice(i, i + size);
      const names: string[] = [];
      const relPaths: string[] = [];
      let overwrite = false;
      for (const entry of chunk) {
        names.push(baseName(entry.relPath));
        relPaths.push(entry.relPath);
        if (entry.overwrite) overwrite = true;
      }
      batches.push({
        srcDir: joinRoot(sourceRoot, dir),
        dstDir: joinRoot(targetRoot, dir),
        names: names,
        relPaths: relPaths,
        overwrite: overwrite
      });
    }
  }
  return batches;
}

// 数一下这批批次一共覆盖多少个文件（下发进度 x/总数 用）。
export function countBatchFiles(batches: CopyBatch[]): number {
  let n = 0;
  for (const b of batches) n += b.names.length;
  return n;
}

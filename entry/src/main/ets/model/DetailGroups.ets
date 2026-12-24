// 第十六轮：文件明细「按文件夹折叠分组」+ 筛选 + 搜索 的纯逻辑（Node 单测可跑）。
import { RunItem } from './Models';

export interface DetailRow {
  kind: string;       // 'folder' | 'item'
  key: string;        // 列表 key（folder: 'f:'+folder；item: 'i:'+relPath）
  folder: string;     // 所属文件夹（'' = 根）
  label: string;      // 文件夹显示名
  total: number;      // 该组（筛选+搜索后）的文件数（仅 folder 行有意义）
  done: number;       // 该组已完成数（synced + skipped）
  collapsed: boolean; // 该文件夹当前是否折叠（仅 folder 行）
  item: RunItem | null;
}

export function folderOf(relPath: string): string {
  const i = relPath.lastIndexOf('/');
  return i < 0 ? '' : relPath.slice(0, i);
}

export function folderLabel(folder: string): string {
  return folder.length === 0 ? '根目录' : folder;
}

function filterByStatus(items: RunItem[], filter: string): RunItem[] {
  if (filter === 'all' || filter.length === 0) return items.slice();
  if (filter === 'failed') {
    return items.filter((i: RunItem): boolean => i.status === 'failed' || i.status === 'canceled');
  }
  return items.filter((i: RunItem): boolean => i.status === filter);
}

// 筛选 + 搜索文件名（不区分大小写；匹配相对路径/文件名）。
export function searchDetailItems(items: RunItem[], filter: string, query: string): RunItem[] {
  const base = filterByStatus(items, filter);
  const q = query.trim().toLowerCase();
  if (q.length === 0) return base;
  return base.filter((i: RunItem): boolean => i.relPath.toLowerCase().indexOf(q) >= 0);
}

export function doneCount(items: RunItem[]): number {
  let n = 0;
  for (const i of items) {
    if (i.status === 'synced' || i.status === 'skipped') n++;
  }
  return n;
}

// 把筛选/搜索后的明细按文件夹聚合（文件夹排序 + 组内按 relPath 排序），
// 再按 collapsedFolders 展开/折叠成「文件夹行 + 文件行」的扁平列表（LazyForEach 直接渲染）。
export function buildDetailRows(items: RunItem[], filter: string, query: string,
  collapsedFolders: string[]): DetailRow[] {
  const visible = searchDetailItems(items, filter, query);
  const groups: Record<string, RunItem[]> = {};
  const order: string[] = [];
  for (const item of visible) {
    const folder = folderOf(item.relPath);
    let bucket = groups[folder];
    if (bucket === undefined) {
      bucket = [];
      groups[folder] = bucket;
      order.push(folder);
    }
    bucket.push(item);
  }
  order.sort();
  const rows: DetailRow[] = [];
  for (const folder of order) {
    const bucket = groups[folder];
    bucket.sort((a: RunItem, b: RunItem): number => a.relPath < b.relPath ? -1 : (a.relPath > b.relPath ? 1 : 0));
    const collapsed = collapsedFolders.indexOf(folder) >= 0;
    rows.push({
      kind: 'folder', key: 'f:' + folder, folder: folder, label: folderLabel(folder),
      total: bucket.length, done: doneCount(bucket), collapsed: collapsed, item: null
    });
    if (!collapsed) {
      for (const item of bucket) {
        rows.push({
          kind: 'item', key: 'i:' + item.relPath, folder: folder, label: folderLabel(folder),
          total: 0, done: 0, collapsed: false, item: item
        });
      }
    }
  }
  return rows;
}

export function countVisibleItems(rows: DetailRow[]): number {
  let n = 0;
  for (const row of rows) {
    if (row.kind === 'item') n++;
  }
  return n;
}

export function countFolderRows(rows: DetailRow[]): number {
  let n = 0;
  for (const row of rows) {
    if (row.kind === 'folder') n++;
  }
  return n;
}

export function toggleCollapsed(collapsedFolders: string[], folder: string): string[] {
  const next: string[] = [];
  let found = false;
  for (const f of collapsedFolders) {
    if (f === folder) { found = true; continue; }
    next.push(f);
  }
  if (!found) next.push(folder);
  return next;
}

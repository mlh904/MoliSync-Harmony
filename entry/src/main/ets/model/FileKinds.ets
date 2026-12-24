// 文件浏览的分类 / 搜索 / 排序纯逻辑（无 ArkUI 依赖，Node 单测覆盖）。

export interface FsEntryLike {
  name: string;
  isDir: boolean;
  size: number;
  modified: string;
}

const VIDEO_EXTS: string[] = ['mp4', 'mkv', 'avi', 'mov', 'wmv', 'flv', 'webm', 'm4v', 'ts', 'm2ts', 'mpg', 'mpeg', 'rmvb', '3gp'];
const IMAGE_EXTS: string[] = ['jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp', 'heic', 'heif', 'svg', 'tif', 'tiff', 'raw'];
const AUDIO_EXTS: string[] = ['mp3', 'flac', 'wav', 'aac', 'ogg', 'm4a', 'wma', 'ape', 'opus'];
const DOC_EXTS: string[] = ['pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'md', 'epub', 'mobi', 'csv', 'rtf'];
const ARCHIVE_EXTS: string[] = ['zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'iso'];

export const FILE_KIND_FILTERS: string[] = ['all', 'folder', 'video', 'image', 'audio', 'doc', 'archive', 'other'];

export function extOf(name: string): string {
  const dot = name.lastIndexOf('.');
  if (dot <= 0 || dot === name.length - 1) return '';
  return name.slice(dot + 1).toLowerCase();
}

export function fileKindOf(name: string, isDir: boolean): string {
  if (isDir) return 'folder';
  const ext = extOf(name);
  if (VIDEO_EXTS.indexOf(ext) >= 0) return 'video';
  if (IMAGE_EXTS.indexOf(ext) >= 0) return 'image';
  if (AUDIO_EXTS.indexOf(ext) >= 0) return 'audio';
  if (DOC_EXTS.indexOf(ext) >= 0) return 'doc';
  if (ARCHIVE_EXTS.indexOf(ext) >= 0) return 'archive';
  return 'other';
}

export function fileKindLabel(kind: string): string {
  if (kind === 'folder') return '文件夹';
  if (kind === 'video') return '视频';
  if (kind === 'image') return '图片';
  if (kind === 'audio') return '音频';
  if (kind === 'doc') return '文档';
  if (kind === 'archive') return '压缩包';
  return '其他文件';
}

export function matchesTypeFilter(kind: string, filter: string): boolean {
  if (filter.length === 0 || filter === 'all') return true;
  return kind === filter;
}

export function matchesQuery(name: string, query: string): boolean {
  const q = query.trim().toLowerCase();
  if (q.length === 0) return true;
  return name.toLowerCase().indexOf(q) >= 0;
}

/** 先目录后文件；组内按 sortKey（name | size | time）与 asc 方向排序。 */
export function filterAndSortEntries<T extends FsEntryLike>(
  entries: T[], query: string, typeFilter: string, sortKey: string, asc: boolean
): T[] {
  const out: T[] = [];
  for (const entry of entries) {
    const kind = fileKindOf(entry.name, entry.isDir);
    if (!matchesTypeFilter(kind, typeFilter)) continue;
    if (!matchesQuery(entry.name, query)) continue;
    out.push(entry);
  }
  out.sort((a: T, b: T): number => {
    if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
    let cmp = 0;
    if (sortKey === 'size') cmp = a.size - b.size;
    else if (sortKey === 'time') cmp = (a.modified < b.modified ? -1 : a.modified > b.modified ? 1 : 0);
    else cmp = a.name.toLowerCase() < b.name.toLowerCase() ? -1 : a.name.toLowerCase() > b.name.toLowerCase() ? 1 : 0;
    if (cmp === 0) cmp = a.name.toLowerCase() < b.name.toLowerCase() ? -1 : a.name.toLowerCase() > b.name.toLowerCase() ? 1 : 0;
    return asc ? cmp : -cmp;
  });
  return out;
}

export function sortKeyLabel(sortKey: string): string {
  if (sortKey === 'size') return '大小';
  if (sortKey === 'time') return '时间';
  return '名称';
}

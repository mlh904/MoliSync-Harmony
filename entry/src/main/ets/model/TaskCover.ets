// 第十六轮：任务卡片「首字母封面色块」——同名稳定同色（纯逻辑，Node 单测可跑）。
export interface TaskCover {
  letter: string;
  color: string;
  index: number;
}

export const COVER_COLORS: string[] = [
  '#4C7DFF', '#2EA44F', '#D98A2B', '#7A5AF8', '#E5484D', '#12A4A4', '#D96BA0', '#5B6B7F'
];

// 稳定哈希：同名永远同一个索引（不依赖随机数 / 时间）。
export function taskCoverIndex(name: string): number {
  let h = 0;
  for (let i = 0; i < name.length; i++) {
    h = (h * 31 + name.charCodeAt(i)) >>> 0;
  }
  return h % COVER_COLORS.length;
}

export function taskCoverLetter(name: string): string {
  const trimmed = name.trim();
  if (trimmed.length === 0) return '?';
  return trimmed.slice(0, 1).toUpperCase();
}

export function taskCover(name: string): TaskCover {
  const index = taskCoverIndex(name);
  return { letter: taskCoverLetter(name), color: COVER_COLORS[index], index: index };
}

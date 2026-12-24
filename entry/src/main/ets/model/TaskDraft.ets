// 新建 / 编辑任务时「源路径 / 目标路径」草稿的纯逻辑。
// 不依赖 ArkUI，可在 Node 单测里直接加载（第三轮回归测试覆盖回填）。

import { SyncTask, cloneTask } from './Models';

export interface DraftPaths {
  sourcePath: string;
  targetPath: string;
}

/** 文件夹选择器回填：把选中的目录写回对应的输入栏（which = 'source' | 'target'）。 */
export function applyPickedPath(sourcePath: string, targetPath: string, which: string, picked: string): DraftPaths {
  if (which === 'source') {
    return { sourcePath: picked, targetPath: targetPath };
  }
  if (which === 'target') {
    return { sourcePath: sourcePath, targetPath: picked };
  }
  return { sourcePath: sourcePath, targetPath: targetPath };
}

/** 取消选择：原路径保持不变（不清空、不覆盖手动输入）。 */
export function cancelPick(sourcePath: string, targetPath: string): DraftPaths {
  return { sourcePath: sourcePath, targetPath: targetPath };
}

/** 手动输入：覆盖对应输入栏（浏览器选择与手动输入互相覆盖，后者生效）。 */
export function applyTypedPath(sourcePath: string, targetPath: string, which: string, typed: string): DraftPaths {
  return applyPickedPath(sourcePath, targetPath, which, typed);
}

/** 切换方向：源与目标互换。 */
export function swapDraftPaths(sourcePath: string, targetPath: string): DraftPaths {
  return { sourcePath: targetPath, targetPath: sourcePath };
}

/** 输入栏展示值：空串时返回空串（由 TextInput 的 placeholder 负责提示）。 */
export function draftInputValue(value: string): string {
  return value === undefined || value === null ? '' : value;
}


/** 复制任务：同配置的新任务（新 id，名字加后缀，清空上次运行结果）。 */
export function duplicateTaskCopy(task: SyncTask, newId: string, suffix: string, now: number): SyncTask {
  const copy: SyncTask = cloneTask(task);
  copy.id = newId;
  copy.name = task.name + suffix;
  copy.createdAt = now;
  copy.lastRunAt = 0;
  copy.lastRunResult = '';
  return copy;
}

// 第十五轮：桌面卡片左侧文本列的纯几何约束（不依赖 ArkUI，Node 单测直接加载）。
//
// 2*2 与 2*4（4×2 宽版）都是「2 行高」的卡片；官方互动卡片文档给的 2*2 尺寸样例是
// 158vp × 158vp，宽版同高。下面把「任务名 / 百分比 / 进度条 / 当前文件 / 预计完成 /
// 点按提示」每一行都单独占一行，并显式给出 lineHeight 与行间距 —— 总高度必须 ≤
// 卡片高度去掉内边距、区块间距与右下角刷新条后剩下的高度。
//
// 单测 (tests/unit.test.cjs) 用这些常量复核：逐行基线不交叠、总高度不超卡片预算。
// （仅为静态几何自查；真机实际卡片高度/字号缩放仍需真机确认。）

export const CARD_REFERENCE_HEIGHT_VP: number = 158;

export interface CardLeftSpec {
  // ---- text sizes (fp) and the line box each row gets (vp) ----
  titleFont: number;
  titleLine: number;
  stateFont: number;
  stateLine: number;
  percentFont: number;
  percentLine: number;
  countFont: number;
  countLine: number;
  progressHeight: number;
  fileFont: number;
  fileLine: number;
  etaFont: number;
  etaLine: number;
  hintFont: number;
  hintLine: number;
  idleStateFont: number;
  idleStateLine: number;
  idleResultFont: number;
  idleResultLine: number;
  // ---- spacing ----
  lineGap: number;      // Column({ space }) between every two lines
  outerPadding: number; // card outer padding
  sectionGap: number;   // space between content row and bottom refresh bar
  refreshBarHeight: number; // refresh button visual height (22 compact / 26 wide)
  headerHeight: number; // optional top header row (0 = removed to make room)
  // ---- derived (filled below) ----
  availableHeight: number;
  liveTotal: number;
  idleTotal: number;
  fits: boolean;
}

function makeSpec(base: CardLeftSpec): CardLeftSpec {
  const available = CARD_REFERENCE_HEIGHT_VP - base.outerPadding * 2 - base.sectionGap
    - base.refreshBarHeight - base.headerHeight;
  const live = base.titleLine + base.lineGap + base.percentLine + base.lineGap
    + base.progressHeight + base.lineGap + base.fileLine + base.lineGap
    + base.etaLine + base.lineGap + base.hintLine;
  const idle = base.titleLine + base.lineGap + base.idleStateLine + base.lineGap
    + base.idleResultLine + base.lineGap + base.hintLine;
  base.availableHeight = available;
  base.liveTotal = live;
  base.idleTotal = idle;
  base.fits = live <= available && idle <= available;
  return base;
}

// 2*2：padding 12 / 刷新条 22 → 158 - 24 - 4 - 22 = 108vp 可用高度。
export const CARD_LEFT_COMPACT: CardLeftSpec = makeSpec({
  titleFont: 12, titleLine: 15, stateFont: 9, stateLine: 12,
  percentFont: 22, percentLine: 25, countFont: 10, countLine: 13,
  progressHeight: 4,
  fileFont: 10, fileLine: 12, etaFont: 10, etaLine: 12, hintFont: 10, hintLine: 12,
  idleStateFont: 16, idleStateLine: 20, idleResultFont: 10, idleResultLine: 13,
  lineGap: 1, outerPadding: 12, sectionGap: 4, refreshBarHeight: 22, headerHeight: 0,
  availableHeight: 0, liveTotal: 0, idleTotal: 0, fits: false
});

// 2*4 宽版：padding 16 / 刷新条 26 → 158 - 32 - 4 - 26 = 96vp 可用高度。
// 原来顶部那条「Moli List + 更新时间」独立标题行已移除（任务栏已有「任务 N · HH:MM 更新」），
// 腾出高度后六行才排得开。
export const CARD_LEFT_WIDE: CardLeftSpec = makeSpec({
  titleFont: 13, titleLine: 16, stateFont: 10, stateLine: 13,
  percentFont: 24, percentLine: 27, countFont: 11, countLine: 14,
  progressHeight: 4,
  fileFont: 10, fileLine: 13, etaFont: 10, etaLine: 13, hintFont: 10, hintLine: 13,
  idleStateFont: 22, idleStateLine: 26, idleResultFont: 11, idleResultLine: 14,
  lineGap: 1, outerPadding: 16, sectionGap: 4, refreshBarHeight: 26, headerHeight: 0,
  availableHeight: 0, liveTotal: 0, idleTotal: 0, fits: false
});

export function cardLeftSpec(dimension: string): CardLeftSpec {
  return dimension === '2*4' ? CARD_LEFT_WIDE : CARD_LEFT_COMPACT;
}

// Order of the six live rows in the left column (top → bottom).
export const CARD_LEFT_ROW_KEYS: string[] = ['title', 'percent', 'progress', 'file', 'eta', 'hint'];

// Row heights in display order, used by the unit-test baseline check.
export function cardLeftRowHeights(spec: CardLeftSpec): number[] {
  return [spec.titleLine, spec.percentLine, spec.progressHeight, spec.fileLine, spec.etaLine, spec.hintLine];
}

export interface CardRightSpec {
  titleHeight: number;
  taskRowHeight: number;
  taskButtonSize: number;
  refreshWidth: number;
  refreshHeight: number;
  refreshTouchHeight: number;
  stackedNoticeHeight: number;
}

const CARD_RIGHT_COMPACT: CardRightSpec = {
  titleHeight: 14, taskRowHeight: 22, taskButtonSize: 20,
  refreshWidth: 44, refreshHeight: 28, refreshTouchHeight: 40, stackedNoticeHeight: 14
};

const CARD_RIGHT_WIDE: CardRightSpec = {
  titleHeight: 14, taskRowHeight: 24, taskButtonSize: 22,
  refreshWidth: 50, refreshHeight: 30, refreshTouchHeight: 40, stackedNoticeHeight: 0
};

export function cardRightSpec(dimension: string): CardRightSpec {
  return dimension === '2*4' ? CARD_RIGHT_WIDE : CARD_RIGHT_COMPACT;
}

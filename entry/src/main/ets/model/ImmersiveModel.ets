// Pure presentation logic for the Dock immersive-light interactions (round 4);
// round 5 removed the selected-pill indicator, so its geometry helper is gone too.
// No ArkUI imports -> unit-testable with the TypeScript compiler.
//
// Numbers mirror the official enums (kept as numbers so this module stays pure):
//   uiMaterial.MaterialLevel: EXQUISITE=0, GENTLE=1, SMOOTH=2, ADAPTIVE=10
// Offical doc: on low-compute devices only a static material style is offered.

export const MATERIAL_LEVEL_SMOOTH: number = 2;

export interface ImmersiveInput {
  motionEnabled: boolean;    // 设置里的「动效」开关
  hapticEnabled: boolean;    // 设置里的「触觉」开关
  materialSupported: boolean; // uiMaterial.isImmersiveMaterialSupported()
  materialLevel: number;     // uiMaterial.getGlobalMaterialLevel()
  reduceMotion: boolean;     // 预留：系统「减弱动效」（官方未提供公开 API，见 PROGRESS）
}

export interface ImmersivePolicy {
  motion: boolean;       // 是否播自绘动效（按压缩放 / 指尖光晕 / 弹跳）
  haptic: boolean;       // 是否允许轻触觉
  interactive: boolean;  // 官方材质的 interactive / lightEffect 是否开启
  material: boolean;     // 是否使用一层沉浸式材质（不支持时 false）
  degraded: string;      // '' | 'device-unsupported' | 'reduce-motion' | 'motion-off' | 'low-power'
}

/**
 * One place that decides the whole effect stack. 低端 / 减弱动效 / 用户关动效 时
 * 自动降级：材质保留「静态」（interactive=false, lightEffect=null），自绘动效停掉。
 * 功能（切页、选中、无障碍）不受影响。
 */
export function resolveImmersivePolicy(input: ImmersiveInput): ImmersivePolicy {
  const supported: boolean = input.materialSupported === true;
  const lowPower: boolean = input.materialLevel === MATERIAL_LEVEL_SMOOTH;
  const reduce: boolean = input.reduceMotion === true;
  const motion: boolean = input.motionEnabled === true && !reduce;
  const interactive: boolean = supported && motion && !lowPower;
  let degraded: string = '';
  if (!supported) degraded = 'device-unsupported';
  else if (reduce) degraded = 'reduce-motion';
  else if (!input.motionEnabled) degraded = 'motion-off';
  else if (lowPower) degraded = 'low-power';
  return {
    motion: motion,
    haptic: input.hapticEnabled === true && !reduce,
    interactive: interactive,
    material: supported,
    degraded: degraded
  };
}

/** 指尖光晕：距中心 distance 的强度，radius 内 1→0 线性衰减，范围 [0,1]。 */
export function glowIntensity(distance: number, radius: number): number {
  if (radius <= 0) return 0;
  const d: number = distance < 0 ? -distance : distance;
  if (d >= radius) return 0;
  return 1 - d / radius;
}

/** 按压缩放：动效关掉 / 未按压时一律 1（不改变布局，只是视觉）。 */
export function pressScaleFor(pressed: boolean, motion: boolean): number {
  if (!pressed || !motion) return 1;
  return 0.94;
}

/** 切页时选中图标的小弹跳峰值缩放（无动效时 1）。 */
export function bounceScaleFor(selected: boolean, motion: boolean): number {
  if (!selected || !motion) return 1;
  return 1.08;
}

/** 内容底部留白：Dock 的悬浮高度 + 底部安全区 + 间距，保证最后一项不被遮挡。 */
export function dockBottomReserve(navInset: number, barHeight: number, bottomMargin: number, gap: number): number {
  const n: number = navInset > 0 ? navInset : 0;
  const h: number = barHeight > 0 ? barHeight : 0;
  const m: number = bottomMargin > 0 ? bottomMargin : 0;
  const g: number = gap > 0 ? gap : 0;
  return n + h + m + g;
}

// 沉浸光感/触觉的运行时小工具（官方 API 26.0.0，查询结论见 PROGRESS.md R4-0）。
// - 材质：uiMaterial.ImmersiveMaterial（style / interactive / lightEffect）
// - 触觉：SensorServiceKit.vibrator 的预置效果 haptic.notice.success（需 ohos.permission.VIBRATE）
// 注意：官方「生效范围」限制——systemMaterial 只在 弹窗 / sheet / Toggle-Slider-Select /
// Navigation 标题栏 / 底部 TabBar 上生效；其它位置传了也没用，所以这里只给这些位置用。
import { uiMaterial } from '@kit.ArkUI';
import { vibrator } from '@kit.SensorServiceKit';

export const HAPTIC_TAP_EFFECT: string = 'haptic.notice.success';

export function immersiveSupported(): boolean {
  try {
    return uiMaterial.isImmersiveMaterialSupported();
  } catch (_) {
    return false;
  }
}

export function immersiveLevel(): number {
  try {
    const level: uiMaterial.MaterialLevel = uiMaterial.getGlobalMaterialLevel();
    return level as number;
  } catch (_) {
    return 1; // GENTLE，未知时按「非低端」处理（不让材质无故降级）
  }
}

// 官方示例（arkts-immersive-light-sense-common-capability）：interactive 开启按压弹性形变，
// lightEffect 传入对象启用「流光跟随手指」（{} = 默认白色），传 null 显式禁用。
export function buildDockMaterial(interactive: boolean): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
    interactive: interactive,
    lightEffect: interactive ? {} : null
  });
}

// 半模态 sheet（bindSheet 的 SheetOptions.systemMaterial）；官方弹窗默认样式为 ULTRA_THICK。
export function buildSheetMaterial(interactive: boolean): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.ULTRA_THICK,
    interactive: interactive,
    lightEffect: interactive ? {} : null
  });
}

// 轻触觉：设备不支持该预置效果时静默跳过；任何异常都吞掉，绝不影响点击功能。
export function tapHaptic(): void {
  try {
    if (!vibrator.isSupportEffectSync(HAPTIC_TAP_EFFECT)) return;
    vibrator.startVibration(
      { type: 'preset', effectId: HAPTIC_TAP_EFFECT, count: 1 },
      { usage: 'touch' }
    ).catch(() => {});
  } catch (_) {}
}

// 设置里的「触觉」开关（设置页保存时写入 AppStorage）。
export function hapticEnabledNow(): boolean {
  return AppStorage.get<boolean>('msHapticEnabled') === true;
}

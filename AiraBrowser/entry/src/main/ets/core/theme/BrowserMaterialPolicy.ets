import { uiMaterial } from '@kit.ArkUI';
import { hdsMaterial, HdsTabsFloatingStyle, SystemMaterialParams } from '@kit.UIDesignKit';

export const BROWSER_EXQUISITE_MATERIAL_KEY: string = 'aira.browser.experiments.exquisiteMaterial';

// ArkUI reports the fixed device tier, independent of temporary thermal changes.
// Only offer an override when HDS can improve on that tier.
export function canUpgradeToExquisiteMaterial(): boolean {
  try {
    const level = uiMaterial.getGlobalMaterialLevel();
    return (level === uiMaterial.MaterialLevel.GENTLE || level === uiMaterial.MaterialLevel.SMOOTH) &&
      hdsMaterial.getSystemMaterialTypes().includes(hdsMaterial.MaterialType.IMMERSIVE);
  } catch (_error) {
    return false;
  }
}

// Ignore a restored opt-in on devices where the switch is hidden.
export function syncBrowserMaterialPreference(requested: boolean | undefined): void {
  AppStorage.setOrCreate(BROWSER_EXQUISITE_MATERIAL_KEY, requested === true && canUpgradeToExquisiteMaterial());
}

export function resolveHdsMaterialEffect(exquisite: boolean): SystemMaterialParams {
  return {
    materialType: exquisite ? hdsMaterial.MaterialType.IMMERSIVE : hdsMaterial.MaterialType.ADAPTIVE,
    materialLevel: exquisite ? hdsMaterial.MaterialLevel.EXQUISITE : hdsMaterial.MaterialLevel.ADAPTIVE
  };
}

export function buildExquisiteFloatingStyle(surfaceWidth: number): HdsTabsFloatingStyle {
  // Single-item floating bars otherwise size themselves from their tab label.
  const width = Math.max(1, surfaceWidth);
  return {
    barWidth: { smallWidth: width, mediumWidth: width, largeWidth: width },
    barSideMargin: 0,
    barBottomMargin: 0,
    gradientMask: { maskColor: Color.Transparent },
    thermoCtrl: true,
    systemMaterialEffect: resolveHdsMaterialEffect(true)
  };
}

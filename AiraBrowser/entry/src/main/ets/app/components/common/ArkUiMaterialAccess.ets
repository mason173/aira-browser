import { uiMaterial } from '@kit.ArkUI';

export type ImmersiveMaterialHandle = uiMaterial.ImmersiveMaterial;
export type ImmersiveStyleHandle = uiMaterial.ImmersiveStyle;

export const IMMERSIVE_STYLE_STANDARD: ImmersiveStyleHandle = 1 as uiMaterial.ImmersiveStyle;
export const IMMERSIVE_STYLE_THICK: ImmersiveStyleHandle = 3 as uiMaterial.ImmersiveStyle;
export const IMMERSIVE_STYLE_ULTRA_THICK: ImmersiveStyleHandle = 4 as uiMaterial.ImmersiveStyle;

class SystemMaterialAttributeModifier implements AttributeModifier<CommonAttribute> {
  private readonly material: ImmersiveMaterialHandle | undefined;

  constructor(material: ImmersiveMaterialHandle | undefined) {
    this.material = material;
  }

  applyNormalAttribute(instance: CommonAttribute): void {
    instance.systemMaterial(this.material);
  }
}

export function createImmersiveMaterial(
  style: ImmersiveStyleHandle,
  materialColor?: ResourceColor,
  lightEffectColor: ResourceColor | null = null,
  applyShadow: boolean = true,
  interactive: boolean = true
): ImmersiveMaterialHandle {
  return new uiMaterial.ImmersiveMaterial({
    style: style,
    materialColor: materialColor,
    colorInvert: false,
    applyShadow: applyShadow,
    interactive: interactive,
    lightEffect: lightEffectColor === null ? null : {
      color: lightEffectColor
    }
  });
}

export function isKitMaterialEnabled(): boolean {
  return uiMaterial.getMaterialInfo().state !== uiMaterial.MaterialState.DISABLE;
}

/** Only the bottom toolbar opts out of foreground inversion on the two lower tiers. */
export function shouldInvertFloatingToolbarColors(): boolean {
  try {
    const level = uiMaterial.getGlobalMaterialLevel();
    return level !== uiMaterial.MaterialLevel.GENTLE && level !== uiMaterial.MaterialLevel.SMOOTH;
  } catch (_error) {
    // Preserve the existing default when the platform cannot report a level.
    return true;
  }
}

/** Use the native floating TabBar thickness, shadow and touch light, without a tint or mask. */
export function createInteractiveFloatingBarStyle(colorInvert: boolean = true): FloatingTabBarStyle | undefined {
  try {
    if (!isKitMaterialEnabled() || !uiMaterial.isImmersiveMaterialSupported()) {
      return undefined;
    }
    return {
      barSideMargin: 0,
      barBottomMargin: 0,
      maskHeight: 0,
      systemMaterial: new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        colorInvert: colorInvert,
        applyShadow: true,
        interactive: true,
        lightEffect: {}
      })
    };
  } catch (_error) {
    return undefined;
  }
}

export function applyCommonSystemMaterial(
  instance: CommonAttribute,
  material: ImmersiveMaterialHandle | undefined
): void {
  instance.systemMaterial(material);
}

export function systemMaterialModifier(
  material: ImmersiveMaterialHandle | undefined
): AttributeModifier<CommonAttribute> {
  return new SystemMaterialAttributeModifier(material);
}


import { ArkUiFloatingMaterialSurface } from './ArkUiFloatingMaterialSurface';
import { ExquisiteFloatingMaterialSurface } from './ExquisiteFloatingMaterialSurface';
import { BROWSER_EXQUISITE_MATERIAL_KEY } from '../../../core/theme/BrowserMaterialPolicy';
import { createInteractiveFloatingBarStyle } from './ArkUiMaterialAccess';
import {
  FLOATING_GLASS_MATERIAL_ADAPTIVE_OPTIONS,
  FLOATING_GLASS_MATERIAL_BLUR_STYLE,
  FLOATING_GLASS_MATERIAL_LIGHT_TINT
} from './FloatingGlassMaterialTokens';

@Component
export struct FloatingGlassMaterialSurface {
  @StorageProp(BROWSER_EXQUISITE_MATERIAL_KEY) private exquisiteMaterial: boolean = false;
  @Prop surfaceWidth: Length = 1;
  @Prop surfaceHeight: Length = 1;
  @Prop surfaceRadius: number = 0;
  @Prop tintColor: ResourceColor = FLOATING_GLASS_MATERIAL_LIGHT_TINT;
  // Keep a visible glass-like surface when API 26 material is unavailable or opt-out.
  @Prop fallbackColor: ResourceColor = $r('app.color.surface_glass_background');
  @Prop materialEnabled: boolean = false;
  // Keep adaptive glyphs in the bar. Full-width interactive content needs the entire surface.
  @Prop controlsAboveGlass: boolean = false;
  @Prop fallbackShadow: ShadowStyle | undefined = undefined;
  private barStyle: FloatingTabBarStyle | undefined = undefined;
  private checkedMaterial: boolean = false;
  @Prop backgroundBlurEnabled: boolean = false;
  @Prop overlayColor: ResourceColor | undefined = undefined;
  @Prop overlayOpacity: number = 0;
  @Prop materialBorderWidth: number = 0;
  @Prop materialBorderColor: ResourceColor = '#00000000';
  @BuilderParam content: () => void = this.emptyBuilder;

  build() {
    if (this.materialEnabled && this.exquisiteMaterial && typeof this.surfaceHeight === 'number') {
      ExquisiteFloatingMaterialSurface({
        surfaceWidth: this.surfaceWidth,
        surfaceHeight: this.surfaceHeight as number,
        surfaceRadius: this.resolveSurfaceRadius(),
        interactiveContent: this.controlsAboveGlass
      }) {
        this.content()
      }
    } else if (this.materialEnabled && typeof this.surfaceHeight === 'number' && this.hasFloatingBar()) {
      Stack({ alignContent: Alignment.Center }) {
        ArkUiFloatingMaterialSurface({
          barStyle: this.barStyle,
          surfaceWidth: this.surfaceWidth,
          surfaceHeight: this.surfaceHeight as number,
          surfaceRadius: this.resolveSurfaceRadius()
        }) {
          if (!this.controlsAboveGlass) {
            this.content()
          }
        }
        if (this.controlsAboveGlass) {
          this.content()
        }
      }
      .width(this.surfaceWidth)
      .height(this.surfaceHeight)
    } else {
      this.buildFallback()
    }
  }

  @Builder
  private buildFallback() {
    Stack({ alignContent: Alignment.Center }) {
      Stack()
        .width('100%')
        .height('100%')
        .backgroundColor(this.fallbackColor)
        .hitTestBehavior(HitTestMode.None)

      if (this.overlayColor !== undefined && this.resolveOverlayOpacity() > 0) {
        Stack()
          .width('100%')
          .height('100%')
          .backgroundColor(this.overlayColor as ResourceColor)
          .opacity(this.resolveOverlayOpacity())
          .hitTestBehavior(HitTestMode.None)
      }

      this.content()

      if (this.resolveBorderWidth() > 0) {
        Stack()
          .width('100%')
          .height('100%')
          .border({
            width: this.resolveBorderWidth(),
            color: this.materialBorderColor
          })
          .borderRadius(this.resolveSurfaceRadius())
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width(this.surfaceWidth)
    .height(this.surfaceHeight)
    .borderRadius(this.resolveSurfaceRadius())
    .clip(true)
    .backgroundBlurStyle(
      this.backgroundBlurEnabled ?
        FLOATING_GLASS_MATERIAL_BLUR_STYLE : BlurStyle.NONE,
      FLOATING_GLASS_MATERIAL_ADAPTIVE_OPTIONS
    )
    .shadow(this.fallbackShadow)
  }

  private hasFloatingBar(): boolean {
    if (!this.checkedMaterial) {
      this.barStyle = createInteractiveFloatingBarStyle();
      this.checkedMaterial = true;
    }
    return this.barStyle !== undefined;
  }

  @Builder
  private emptyBuilder() {
  }

  private resolveSurfaceRadius(): number {
    return Math.max(0, this.surfaceRadius);
  }

  private resolveBorderWidth(): number {
    return Math.max(0, this.materialBorderWidth);
  }

  private resolveOverlayOpacity(): number {
    if (!Number.isFinite(this.overlayOpacity)) {
      return 0;
    }
    return Math.max(0, Math.min(1, this.overlayOpacity));
  }
}

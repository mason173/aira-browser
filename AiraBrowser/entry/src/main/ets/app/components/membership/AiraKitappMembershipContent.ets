import { KITAPP_CONTACT_EMAIL } from 'kitapp-membership';
import { AiraKitappAppDetail } from './AiraKitappAppDetails';
import { AiraKitappIncludedApps } from './AiraKitappIncludedApps';
import { KITAPP_ICON, KITAPP_NAME, KITAPP_SAVINGS } from '../../../core/membership/AiraKitappOffer.generated';
import { AiraProMembershipOffer, AiraProMemberBenefit } from '../../../core/membership/AiraProMembershipCatalog';
import { AiraProOverviewPlanState } from '../../../core/membership/AiraProOverviewViewModel';
import { BrowserThemeViewState } from '../../../core/theme/BrowserThemeViewState';
import { SettingsScrollBody } from '../settings/SettingsLayout';

export type AiraMembershipAction = 'lifetime' | 'subscriptions' | 'manage_subscription' |
  'redeem' | 'claim' | 'donation_info' | 'self_hosting' | 'suite_terms' | 'membership_terms' |
  'auto_renewal_terms' | 'user_terms' | 'privacy';

@Component
export struct AiraKitappMembershipContent {
  @Prop offer: AiraProMembershipOffer;
  @Prop theme: BrowserThemeViewState;
  @Prop actionsEnabled: boolean = false;
  scroller?: Scroller;
  onOpenApp: (app: AiraKitappAppDetail) => void = () => {};
  onAction: (key: AiraMembershipAction) => void = () => {};
  @State private showAgreements: boolean = false;

  build() {
    SettingsScrollBody({
      scroller: this.scroller,
      topPadding: 20,
      contentSpace: 16,
      bottomPadding: 40
    }) {
      if (this.offer.showStatus) {
        this.buildStatus()
      }
      this.buildSuiteHeader()
      this.buildSuiteOffer()
      this.buildBrowserBenefits()
      if (this.offer.showRedeem || this.offer.showClaim) {
        this.buildMemberActions()
      }
      this.buildSupport()
    }
  }

  @Builder
  private buildSuiteHeader() {
    Row({ space: 12 }) {
      Image(KITAPP_ICON)
        .width(48)
        .height(48)
        .objectFit(ImageFit.Contain)
        .borderRadius(12)
        .clip(true)
        .draggable(false)
        .accessibilityLevel('no')
      Column({ space: 3 }) {
        Text(KITAPP_NAME)
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme.textPrimary)
        Text($r('app.string.aira_kitapp_lifetime'))
          .fontSize(14)
          .fontColor(this.theme.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.offer.lifetime !== undefined) {
        Column({ space: 2 }) {
          Text(this.offer.lifetime.amountText)
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme.textPrimary)
          Text($r('app.string.aira_kitapp_once'))
            .fontSize(13)
            .fontColor(this.theme.textSecondary)
            .textAlign(TextAlign.End)
        }
        .alignItems(HorizontalAlign.End)
        .constraintSize({ maxWidth: '38%' })
      }
    }
    .width('100%')
    .padding({ left: 4, right: 4 })
    .accessibilityGroup(true)
  }

  @Builder
  private buildSuiteOffer() {
    Column() {
      AiraKitappIncludedApps({ theme: this.theme, onOpenApp: this.onOpenApp })
      if (this.offer.lifetime !== undefined) {
        this.buildLifetime(this.offer.lifetime)
      }
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 18, bottom: this.offer.lifetime !== undefined ? 18 : 8 })
    .backgroundColor(this.theme.surfaceBackground)
    .borderRadius(24)
  }

  @Builder
  private buildLifetime(plan: AiraProOverviewPlanState) {
    Divider().strokeWidth(0.5).color(this.theme.divider).margin({ top: 8 })
    Row({ space: 8 }) {
      Text(plan.originalPriceText)
        .fontSize(14)
        .fontColor(this.theme.textSecondary)
        .layoutWeight(1)
      Text($r('app.string.aira_kitapp_saved', KITAPP_SAVINGS))
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.accent)
        .textAlign(TextAlign.End)
        .constraintSize({ maxWidth: '48%' })
    }
    .width('100%')
    .padding({ top: 16, bottom: 16 })
    Button($r('app.string.aira_kitapp_purchase', plan.amountText), { type: ButtonType.Capsule })
      .width('100%')
      .constraintSize({ minHeight: 50 })
      .fontSize(17)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.theme.onAccent)
      .backgroundColor(this.theme.accent)
      .enabled(this.actionsEnabled && this.offer.canPurchase)
      .onClick(() => { this.onAction('lifetime'); })
  }

  @Builder
  private buildStatus() {
    Column({ space: 6 }) {
      Text(this.offer.statusTitle)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.theme.textPrimary)
      Text(this.offer.statusDetail)
        .fontSize(14)
        .fontColor(this.theme.textSecondary)
      if (this.offer.showManageSubscription) {
        this.buildEntry($r('app.string.settings_pro_manage_subscription'), '', 'manage_subscription')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 20, right: 20, top: 18, bottom: this.offer.showManageSubscription ? 4 : 18 })
    .backgroundColor(this.theme.surfaceBackground)
    .borderRadius(24)
  }

  @Builder
  private buildBrowserBenefits() {
    Column() {
      Text($r('app.string.aira_kitapp_browser'))
        .width('100%')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.theme.textPrimary)
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        ForEach(this.offer.benefits, (benefit: AiraProMemberBenefit) => {
          Row({ space: 8 }) {
            Image(benefit.icon)
              .width(20)
              .height(20)
              .objectFit(ImageFit.Contain)
              .fillColor(this.theme.accent)
              .draggable(false)
            Text(benefit.title)
              .layoutWeight(1)
              .fontSize(15)
              .fontColor(this.theme.textPrimary)
          }
          .width('50%')
          .padding({ top: 9, bottom: 9, right: 4 })
        }, (benefit: AiraProMemberBenefit): string => benefit.id)
      }
      .width('100%')
      .margin({ top: 10, bottom: 10 })
      if (this.offer.subscriptions.length > 0) {
        Divider().strokeWidth(0.5).color(this.theme.divider)
        this.buildEntry($r('app.string.aira_kitapp_subscribe'), $r('app.string.aira_kitapp_periods'), 'subscriptions')
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 20, bottom: this.offer.subscriptions.length > 0 ? 4 : 2 })
    .backgroundColor(this.theme.surfaceBackground)
    .borderRadius(24)
  }

  @Builder
  private buildEntry(label: ResourceStr, value: ResourceStr, key: AiraMembershipAction) {
    Row({ space: 6 }) {
      Text(label)
        .layoutWeight(1)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.textPrimary)
      if (value !== '') {
        Text(value)
          .fontSize(14)
          .fontColor(this.theme.textSecondary)
          .constraintSize({ maxWidth: '42%' })
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([this.theme.textSecondary])
    }
    .width('100%')
    .constraintSize({ minHeight: 54 })
    .padding({ top: 10, bottom: 10 })
    .accessibilityGroup(true)
    .enabled(this.actionsEnabled)
    .onClick(() => { this.onAction(key); })
  }

  @Builder
  private buildMemberActions() {
    Row() {
      if (this.offer.showRedeem) {
        this.buildMemberLink($r('app.string.settings_pro_redeem'), 'redeem')
      }
      if (this.offer.showRedeem && this.offer.showClaim) {
        Divider().vertical(true).height(16).color(this.theme.divider)
      }
      if (this.offer.showClaim) {
        this.buildMemberLink($r('app.string.settings_pro_claim_dialog_title'), 'claim')
      }
    }
    .width('100%')
  }

  @Builder
  private buildMemberLink(label: ResourceStr, key: AiraMembershipAction) {
    Text(label)
      .layoutWeight(1)
      .constraintSize({ minHeight: 44 })
      .fontSize(15)
      .fontWeight(FontWeight.Medium)
      .textAlign(TextAlign.Center)
      .fontColor(this.theme.textPrimary)
      .enabled(this.actionsEnabled)
      .onClick(() => { this.onAction(key); })
  }

  @Builder
  private buildSupport() {
    Column() {
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center, alignItems: ItemAlign.Center }) {
        this.buildFooterLink($r('app.string.aira_kitapp_donation'), 'donation_info')
        this.buildFooterLink($r('app.string.settings_pro_self_hosting_guide'), 'self_hosting')
        Row({ space: 4 }) {
          Text($r('app.string.aira_kitapp_legal'))
            .fontSize(13)
            .fontColor(this.theme.textSecondary)
          SymbolGlyph($r('sys.symbol.chevron_down'))
            .fontSize(11)
            .fontColor([this.theme.textSecondary])
            .rotate({ angle: this.showAgreements ? 180 : 0 })
        }
        .constraintSize({ minHeight: 44 })
        .padding({ left: 10, right: 10 })
        .accessibilityGroup(true)
        .onClick(() => { this.showAgreements = !this.showAgreements; })
      }
      .width('100%')
      if (this.showAgreements) {
        Column() {
          this.buildFooterLink($r('app.string.aira_kitapp_terms'), 'suite_terms')
          this.buildFooterLink($r('app.string.settings_pro_legal_membership_full'), 'membership_terms')
          this.buildFooterLink($r('app.string.settings_pro_legal_renewal_full'), 'auto_renewal_terms')
          this.buildFooterLink($r('app.string.settings_pro_legal_user'), 'user_terms')
          this.buildFooterLink($r('app.string.settings_pro_legal_privacy'), 'privacy')
        }
        .width('100%')
        .backgroundColor(this.theme.surfaceBackground)
        .borderRadius(20)
        .margin({ bottom: 12 })
      }
      Text(KITAPP_CONTACT_EMAIL)
        .fontSize(12)
        .fontColor(this.theme.textSecondary)
        .copyOption(CopyOptions.LocalDevice)
    }
    .width('100%')
  }

  @Builder
  private buildFooterLink(label: ResourceStr, key: AiraMembershipAction) {
    Text(label)
      .constraintSize({ minHeight: 44 })
      .padding({ left: 10, right: 10 })
      .fontSize(13)
      .fontColor(this.theme.textSecondary)
      .textAlign(TextAlign.Center)
      .onClick(() => { this.onAction(key); })
  }
}

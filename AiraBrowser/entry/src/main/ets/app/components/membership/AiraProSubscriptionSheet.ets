import { AiraProOverviewPlanState } from '../../../core/membership/AiraProOverviewViewModel';
import { BrowserThemeViewState } from '../../../core/theme/BrowserThemeViewState';
import { SelectedCheckIndicator } from '../common/SelectedCheckIndicator';

@Component
export struct AiraProSubscriptionSheet {
  @Prop plans: AiraProOverviewPlanState[] = [];
  @Prop theme: BrowserThemeViewState;
  onContinue: (planId: string) => void = () => {};
  @State private selectedId: string = '';

  private selectedPlan(): AiraProOverviewPlanState | undefined {
    return this.plans.find((plan: AiraProOverviewPlanState): boolean => plan.id === this.selectedId);
  }

  private actionLabel(): ResourceStr {
    const plan = this.selectedPlan();
    if (plan === undefined) { return $r('app.string.aira_kitapp_choose'); }
    return plan.id === 'yearly'
      ? $r('app.string.aira_kitapp_continue_year', plan.amountText)
      : $r('app.string.aira_kitapp_continue_month', plan.amountText);
  }

  build() {
    Column({ space: 18 }) {
      Text($r('app.string.aira_kitapp_subscription_only'))
        .width('100%')
        .fontSize(15)
        .fontColor(this.theme.textPrimary)
      Row({ space: 12 }) {
        ForEach(this.plans, (plan: AiraProOverviewPlanState) => {
          this.buildPlan(plan)
        }, (plan: AiraProOverviewPlanState): string => plan.id + plan.amountText)
      }
      .width('100%')
      Text($r('app.string.aira_kitapp_renew'))
        .width('100%')
        .fontSize(13)
        .fontColor(this.theme.textSecondary)
      Button(this.actionLabel(), { type: ButtonType.Capsule })
        .width('100%')
        .constraintSize({ minHeight: 50 })
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.onAccent)
        .backgroundColor(this.theme.accent)
        .enabled(this.selectedPlan() !== undefined)
        .onClick(() => {
          const plan = this.selectedPlan();
          if (plan !== undefined) { this.onContinue(plan.id); }
        })
    }
    .width('100%')
    .padding({ top: 12, bottom: 6 })
  }

  @Builder
  private buildPlan(plan: AiraProOverviewPlanState) {
    Column({ space: 16 }) {
      Row({ space: 6 }) {
        Text(plan.title)
          .layoutWeight(1)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.textPrimary)
        if (this.selectedId === plan.id) {
          SelectedCheckIndicator({
            indicatorSize: 20, checkmarkSize: 12, indicatorColor: this.theme.accent, checkmarkColor: this.theme.onAccent
          })
        } else {
          Row()
            .width(20)
            .height(20)
            .borderRadius(10)
            .border({ color: this.theme.outline, width: 1.5 })
        }
      }
      .width('100%')
      Text() {
        Span(plan.amountText)
          .fontSize(25)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.theme.textPrimary)
        Span(' ')
        Span(plan.periodText)
          .fontSize(13)
          .fontColor(this.theme.textSecondary)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    .padding({ left: 14, right: 12, top: 16, bottom: 16 })
    .backgroundColor(this.theme.controlBackground)
    .borderRadius(18)
    .border({ color: this.selectedId === plan.id ? this.theme.accent : Color.Transparent, width: 2 })
    .accessibilityGroup(true)
    .accessibilityDescription(this.selectedId === plan.id ? $r('app.string.aira_kitapp_selected') :
      $r('app.string.aira_kitapp_unselected'))
    .onClick(() => { this.selectedId = plan.id; })
  }
}

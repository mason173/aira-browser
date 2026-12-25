import { AiraProOverviewBenefitState, AiraProOverviewPlanState, AiraProOverviewViewState } from './AiraProOverviewViewModel';
import { AIRA_SUITE_LIFETIME_PLAN_ID } from '../../services/membership/HuaweiIapProductCatalog';

export interface AiraProMemberBenefit {
  id: string;
  title: ResourceStr;
  icon: Resource;
}

export interface AiraProMembershipOffer {
  benefits: AiraProMemberBenefit[];
  lifetime?: AiraProOverviewPlanState;
  subscriptions: AiraProOverviewPlanState[];
  canPurchase: boolean;
  showRedeem: boolean;
  showClaim: boolean;
  showManageSubscription: boolean;
  showStatus: boolean;
  statusTitle: ResourceStr;
  statusDetail: ResourceStr;
}

function browserBenefit(benefit: AiraProOverviewBenefitState): AiraProMemberBenefit {
  switch (benefit.id) {
    case 'page_handoff':
      return { id: benefit.id, title: $r('app.string.aira_kitapp_handoff'), icon: $r('app.media.link_01') };
    case 'cross_device_tabs':
      return { id: benefit.id, title: $r('app.string.aira_kitapp_tabs'), icon: $r('app.media.grid_view') };
    case 'aira_cloud_history':
      return { id: benefit.id, title: $r('app.string.aira_kitapp_history'), icon: $r('app.media.ic_clock') };
    case 'cross_system_bookmark_sync':
      return { id: benefit.id, title: $r('app.string.aira_kitapp_bookmarks'), icon: $r('app.media.ic_bookmark') };
    default:
      return { id: benefit.id, title: benefit.title, icon: $r('app.media.calendar_sync') };
  }
}

export function createAiraProMembershipOffer(state: AiraProOverviewViewState, suiteOwned: boolean): AiraProMembershipOffer {
  // A legacy permanent Aira grant prevents a repeat sale but does not prove suite ownership.
  const permanent = suiteOwned || state.isLongTermMember;
  const lifetime = permanent ? undefined : state.plans.find((plan: AiraProOverviewPlanState): boolean =>
    plan.id === AIRA_SUITE_LIFETIME_PLAN_ID && plan.purchaseKind === 'one_time');
  return {
    benefits: state.benefits.map(browserBenefit),
    lifetime: lifetime,
    subscriptions: permanent || state.showManageSubscription || !state.proActionsEnabled ? [] :
      state.plans.filter((plan: AiraProOverviewPlanState): boolean =>
        plan.purchaseKind === 'subscription' && plan.action === 'purchase'),
    canPurchase: state.proActionsEnabled && state.showPurchaseButton && lifetime?.action === 'purchase',
    showRedeem: !permanent && state.showMembershipRedeem,
    showClaim: !permanent && state.complimentaryClaim.entryVisible,
    showManageSubscription: state.showManageSubscription,
    showStatus: suiteOwned || state.showMembershipStatus,
    statusTitle: suiteOwned ? $r('app.string.aira_kitapp_owned') : state.membershipStatusTitle,
    statusDetail: suiteOwned ? $r('app.string.aira_kitapp_same_account') : state.membershipStatusDetail
  };
}

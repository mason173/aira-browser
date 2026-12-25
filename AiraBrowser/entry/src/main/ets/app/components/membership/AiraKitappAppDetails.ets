import { KITAPP_APPS } from '../../../core/membership/AiraKitappOffer.generated';
import { AIRA_PRO_BENEFITS, AiraProBenefitDefinition } from '../../../core/membership/AiraProBenefitCatalog';
import { AppRecommendationEntry, AppRecommendationFeature, appRecommendationCatalog } from '../onboarding/AppRecommendationContent';

export interface AiraKitappAppDetail {
  id: string;
  storeId: string;
  icon: Resource;
  name: ResourceStr;
  tagline: ResourceStr;
  price: ResourceStr;
  details: ResourceStr[];
}

function purpose(app: AppRecommendationEntry): ResourceStr {
  switch (app.id) {
    case 'aira': return $r('app.string.aira_kitapp_about_aira');
    case 'pinecone': return $r('app.string.aira_kitapp_about_pinecone');
    case 'shengxi': return $r('app.string.aira_kitapp_about_shengxi');
    case 'subdock': return $r('app.string.aira_kitapp_about_subdock');
    case 'glimmerclock': return $r('app.string.aira_kitapp_about_glimmerclock');
    case 'weiguangmusic': return $r('app.string.aira_kitapp_about_weiguangmusic');
    case 'toki': return $r('app.string.aira_kitapp_about_toki');
    default: return app.tagline;
  }
}

/** The product owns inclusion, order, artwork and price. Aira supplies localized descriptions. */
export function buildAiraKitappIncludedApps(): AiraKitappAppDetail[] {
  const guide = appRecommendationCatalog('');
  const apps: AiraKitappAppDetail[] = [];
  for (const item of KITAPP_APPS) {
    const app = guide.find((entry: AppRecommendationEntry): boolean => entry.id === item.id);
    if (app === undefined) { continue; }
    const details = item.id === 'aira'
      ? AIRA_PRO_BENEFITS.map((benefit: AiraProBenefitDefinition): ResourceStr => benefit.title)
      : app.features.map((feature: AppRecommendationFeature): ResourceStr => feature.title);
    if (details.length === 0 && app.faqs.length > 0) {
      details.push(app.faqs[0].text);
    }
    apps.push({
      id: item.id,
      storeId: app.storeId,
      icon: item.icon,
      name: app.name,
      tagline: purpose(app),
      price: item.price,
      details: details
    });
  }
  return apps;
}

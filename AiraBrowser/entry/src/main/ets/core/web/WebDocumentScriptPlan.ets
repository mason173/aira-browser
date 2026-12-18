import { WEB_DOCUMENT_ACTIVITY_SCRIPT } from '../../services/web/WebDocumentActivityScript';
import { WEB_DOCUMENT_RESTRICTED_EXPRESSION } from '../../services/web/WebDocumentInjectionPolicy';

// Separate app-owned optional helpers from site permissions and explicitly
// requested content. Never suppress a clipboard block or widen a user rule.
export interface WebDocumentStartInputs {
  interaction: string;
  installLinks: string;
  appearance?: string;
  supplied: ScriptItem[];
}

export function buildWebDocumentStartPlan(input: WebDocumentStartInputs): ScriptItem[] {
  // Evaluate document eligibility once for this group. ArkWeb may reuse the
  // previous site's plan after a redirect, so do not trust the initial URL.
  const main = `(function(){
    if (window !== window.top || ${WEB_DOCUMENT_RESTRICTED_EXPRESSION}) return;
    ${input.interaction}
    if (/(^|[.])(?:greasyfork|sleazyfork)[.]org$/i.test(location.hostname)) {
      ${input.installLinks}
    }
    ${input.appearance ?? ''}
  })();`;
  const startup: ScriptItem[] = [
    { script: WEB_DOCUMENT_ACTIVITY_SCRIPT, scriptRules: ['*'] },
    { script: main, scriptRules: ['*'] }
  ];
  return startup.concat(input.supplied);
}

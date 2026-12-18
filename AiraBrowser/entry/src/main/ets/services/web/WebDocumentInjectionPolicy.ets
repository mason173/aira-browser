// Shared by native scheduling and the receiving document. Inspect the hostname,
// route and field types only. Redirect parameters and field contents stay private.
export const PROTECTED_HOST: RegExp =
  /(?:^|[.])(?:login[a-z0-9-]*|sign-?in|passport|accounts?|auth|oauth2?|sso|idp|verify|captcha|cashier|checkout|pay|payment|alipay)[.]/i;
export const PROTECTED_PATH: RegExp =
  /[/](?:login|log-in|sign-?in|passport|auth|oauth2?|sso|otp|verify|verification|captcha|challenge|passkey|cashier|checkout|pay|payment)(?:[.][a-z0-9]+)?(?:[/]|$)/i;
export const PROTECTED_FIELDS: string = 'input[type="password"],input[autocomplete~="current-password" i],' +
  'input[autocomplete~="new-password" i],input[autocomplete~="one-time-code" i],' +
  'input[autocomplete~="cc-number" i],input[autocomplete~="cc-csc" i]';

export function isRestrictedWebDocument(url: string): boolean {
  const match = /^https?:[/][/]([^/?#]+)([^?#]*)/i.exec((url ?? '').trim());
  if (!match) return false;
  const host = match[1].slice(match[1].lastIndexOf('@') + 1).split(':')[0];
  return PROTECTED_HOST.test(host) || PROTECTED_PATH.test(match[2]);
}

// A redirect may reuse a Web node. Check again in the document that actually
// runs the helper, including inherited blank frames and accessible ancestors.
export const WEB_DOCUMENT_RESTRICTED_EXPRESSION: string = `(function(){
  var frame = window;
  for (var i = 0; i <= 32; i++) {
    try {
      var loc = frame.location;
      if (loc && (${PROTECTED_HOST.toString()}.test(loc.hostname) ||
        ${PROTECTED_PATH.toString()}.test(loc.pathname))) return true;
      var doc = frame.document;
      if (doc && doc.querySelector && doc.querySelector('${PROTECTED_FIELDS}')) return true;
    } catch (_) { if (frame === window) return true; }
    var parent = frame.parent;
    if (!parent || parent === frame) return false;
    frame = parent;
  }
  return true;
})()`;

import { AIRA_NATIVE_WEB_CHECK } from '../../common/config/BuildVariantFlags';

export const WEB_CHECK_MOBILE_URL: string = 'https://m.weibo.cn/';
export const WEB_CHECK_DESKTOP_URL: string = 'https://weibo.com/';

export function canShowNativeWebCheck(ephemeral: boolean): boolean {
  return AIRA_NATIVE_WEB_CHECK && !ephemeral;
}

// Restrict the top-level document and display only its origin in the native header.
export function nativeWebCheckOrigin(url: string): string {
  const match = /^https:[/][/]((?:[a-z0-9-]+[.])*(?:weibo[.](?:com|cn)|sina[.]com[.]cn|sina[.]cn))(?=[/?#]|$)/i.exec(url);
  return match === null ? '' : 'https://' + match[1].toLowerCase();
}

// Do not accept pasted authentication endpoints, callbacks, query strings or fragments as entry URLs.
export function publicWeiboPost(input: string): string {
  const path = input.trim().split(/[?#]/, 1)[0];
  return /^https:[/][/](?:m[.]weibo[.]cn[/](?:detail|status)|(?:www[.])?weibo[.]com[/][0-9]+)[/][a-zA-Z0-9]+[/]?$/.test(path)
    ? path : '';
}

export function allowNativeWebCheck(value: string, javaScriptEnabled: boolean, clipboardBlocked: boolean): boolean {
  return AIRA_NATIVE_WEB_CHECK && javaScriptEnabled && !clipboardBlocked && nativeWebCheckOrigin(value).length > 0;
}

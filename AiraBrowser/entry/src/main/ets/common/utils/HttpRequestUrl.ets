import urlUtils from '@ohos.url';

// Compare the network request, without changing the address used for display, history or retry.
// Keep escaped separators and query values intact. Fragments are not sent to the server.
export function isSameHttpRequestUrl(left: string, right: string): boolean {
  const first = left.trim();
  const second = right.trim();
  if (!/^https?:\/\//i.test(first) || !/^https?:\/\//i.test(second)) {
    return false;
  }
  if (first === second) {
    return true;
  }
  try {
    return urlUtils.URL.parseURL(first).href.split('#')[0] === urlUtils.URL.parseURL(second).href.split('#')[0];
  } catch (_error) {
    return false;
  }
}

// Offline tests for the optional local ArkWeb comparison. Never contact a login service.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require('./lib/deveco-typescript.cjs');
const root = path.resolve(__dirname, '../AiraBrowser/entry/src/main/ets');
const read = name => fs.readFileSync(path.join(root, name + '.ets'), 'utf8');

function policy(enabled = true) {
  const exports = {};
  const source = read('core/settings/NativeWebCheckPolicy');
  const code = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  vm.runInNewContext(code, { exports, require(name) {
    assert.ok(name.endsWith('/BuildVariantFlags'));
    return { AIRA_NATIVE_WEB_CHECK: enabled };
  } });
  return exports;
}

test('the comparison requires an opt-in build and a regular About screen', () => {
  assert.match(read('common/config/BuildVariantFlags'), /AIRA_NATIVE_WEB_CHECK: boolean = false;/);
  for (const enabled of [false, true]) for (const ephemeral of [true, false]) {
    assert.equal(policy(enabled).canShowNativeWebCheck(ephemeral), enabled && !ephemeral);
  }
  const script = fs.readFileSync(path.resolve(__dirname, 'build-aira-browser.sh'), 'utf8');
  assert.match(script, /AIRA_NATIVE_WEB_CHECK:-0[\s\S]*BUILD_VARIANT[\s\S]*backup_release_file[\s\S]*AIRA_NATIVE_WEB_CHECK: boolean = false;/);
});

test('native chrome displays only the actual allowed HTTPS origin, never the path, parameters or fragments', () => {
  const { nativeWebCheckOrigin } = policy();
  for (const host of ['m.weibo.cn', 'weibo.com', 'passport.weibo.com', 'passport.weibo.cn', 'login.sina.com.cn']) {
    assert.equal(nativeWebCheckOrigin('https://' + host + '/login?code=synthetic#test'), 'https://' + host);
  }
  for (const value of ['http://passport.weibo.com/', 'https://passport.weibo.com.example.org',
    'https://weibo.com@invalid.test', 'https://x@weibo.com', 'https://weibo.com:8080', 'https://badweibo.cn',
    'weibo://native', 'file:///weibo.com', 'javascript:alert(1)', 'data:text/html,weibo.com',
    'https://invalid.test/#https://weibo.com', 'https://invalid.test\\@weibo.com', '']) {
    assert.equal(nativeWebCheckOrigin(value), '', value);
  }
});

test('public post links only, with no auth callbacks, redirect URLs or tracking parameters', () => {
  const { publicWeiboPost } = policy();
  for (const url of ['https://m.weibo.cn/detail/123456', 'https://m.weibo.cn/status/Abc123',
    'https://weibo.com/123456/AbC123', 'https://www.weibo.com/123456/AbC123']) {
    assert.equal(publicWeiboPost(' ' + url + '?from=search#test '), url);
  }
  for (const url of ['https://passport.weibo.com/login?url=x', 'http://m.weibo.cn/detail/123',
    'https://m.weibo.cn/status/../../login', 'https://weibo.com/123/4/extra', 'https://weibo.com@invalid.test/123/4',
    'https://weibo.com/123/456%2fredirect', 'https://example.org/123/456', 'javascript:alert(1)', '']) {
    assert.equal(publicWeiboPost(url), '');
  }
});

test('the diagnostic cannot send disabled JavaScript or clipboard sites into an unguarded Web', () => {
  const { allowNativeWebCheck } = policy();
  const scope = 'https://passport.weibo.com/';
  assert.equal(allowNativeWebCheck(scope, true, false), true);
  assert.equal(allowNativeWebCheck(scope, false, false), false);
  assert.equal(allowNativeWebCheck(scope, true, true), false);
  assert.equal(allowNativeWebCheck('https://not-allowed.test/', true, false), false);
  assert.equal(policy(false).allowNativeWebCheck(scope, true, false), false);
});

test('no normal tab runtime, arbitrary entry URL, request replay, script, web proxy or credential inspection', () => {
  const page = read('app/debug/NativeWebCheckContent');
  assert.match(page, /new webview\.WebviewController\(\)/);
  assert.match(page, /\.domStorageAccess\(true\)/);
  assert.match(page, /\.onLoadIntercept\(/);
  assert.match(page, /\.isMainFrame\(\)/);
  assert.match(page, /nativeWebCheckOrigin/);
  assert.doesNotMatch(page, /HostedWebNode|runJavaScript|[jJ]avaScriptProxy|\.onInterceptRequest|setCustomUserAgent|WebCookieManager|[hH]ilog|console\.|\.getRequestHeader|\.getRequestBody|\.onSslErrorEvent|\.loadUrl\(|\.onConsole|\.onShowFileSelector|\.getParams\(/);
  const shell = read('app/pages/SettingsDetailPage');
  assert.match(shell, /canShowNativeWebCheck\(this\.isPrivateContext\(\)\)/);
  assert.match(shell, /NativeWebCheckContent\(/);
  assert.match(shell, /onBackPress\(\)/);
});

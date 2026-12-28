import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import test from 'node:test';
import { setImmediate as flush } from 'node:timers/promises';
import vm from 'node:vm';

// Exercise the actual ArkTS class against the two platform boundaries without
// touching a real clipboard. Use the same toolchain as run_domain_tests.mjs.
const require = createRequire(import.meta.url);
const ts = require(process.env.TYPESCRIPT_PATH ??
  '/Volumes/DevEco-Studio/DevEco-Studio.app/Contents/plugins/openharmony/ace-server/node_modules/typescript/lib/typescript.js');
const source = name => readFileSync(new URL('../entry/src/main/ets/' + name, import.meta.url), 'utf8');
const compiled = ts.transpileModule(source('state/PairingClipboard.ets'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 }
}).outputText;
const player = 'https://app.englishpod.local/index.html?epHost=harmonyos#/';

function fixture() {
  const state = {
    frame: player, page: player, text: '', bounds: null, reads: 0, writes: [], replies: [], scripts: [], warnings: []
  };
  const controller = {
    getUrl: () => state.page,
    getLastJavascriptProxyCallingFrameUrl: () => state.frame,
    runJavaScript: async script => {
      state.scripts.push(script);
      vm.runInNewContext(script, {
        location: new URL(state.page),
        window: { __epClipboardResult: (...args) => state.replies.push(args) }
      });
    }
  };
  const board = {
    getData: async () => { state.reads++; return { getPrimaryText: () => state.text }; },
    setData: async data => { state.writes.push(data); }
  };
  const pasteboard = {
    getSystemPasteboard: () => board,
    MIMETYPE_TEXT_PLAIN: 'text/plain',
    createData: (mime, value) => ({ mime, value })
  };
  const kits = {
    '@kit.ArkTS': { url: { URLParams: URLSearchParams } },
    '@kit.BasicServicesKit': { pasteboard },
    '@kit.PerformanceAnalysisKit': { hilog: { warn: (_, tag, message) => state.warnings.push(message) } },
    '@kit.ArkWeb': {}
  };
  const exports = {};
  vm.runInNewContext(compiled, {
    exports, require: name => kits[name], PasteButtonOnClickResult: { SUCCESS: 0 }
  });
  const api = new exports.PairingClipboard(controller, bounds => { state.bounds = bounds; });
  api.setSheetVisible(true);
  const show = id => api.setPasteBounds(id, .35, .48, .3, .05, false);
  return { api, show, state, board, controller, permission: JSON.parse(exports.PAIRING_PERMISSION) };
}

test('native paste authorization stays full-size while Flutter owns label and animation', () => {
  const page = source('pages/MainShellPage.ets');
  const button = page.match(/PasteButton\(\{[\s\S]*?\.onClick\(/)?.[0];
  assert.ok(button);
  assert.equal(page.match(/\bPasteButton\(\{/g).length, 1);
  assert.match(page, /\.enabled\(!!this\.store\.pasteBounds\?\.id\)/);
  assert.match(page, /\.accessibilityLevel\(this\.store\.pasteBounds\?\.id \? 'auto' : 'no-hide-descendants'\)/);
  assert.match(button, /icon: PasteIconStyle\.LINES/);
  assert.doesNotMatch(button, /text: PasteDescription\.PASTE|\.opacity/);
  assert.match(button, /\.width\('100%'\)\s*\.height\('100%'\)/);
  assert.match(button, /\.align\(Alignment\.Start\)/);
  assert.match(button, /\.iconSize\(18\)/);
  assert.match(button, /\.padding\(\{ left: 21, right: 69,/);
  assert.match(button, /\.backgroundColor\(.*'#332B2C36' : '#33EFE8DE'\)/);
});

test('only two methods are exposed to the local player and neither reads clipboard data', () => {
  const { api, show, state, permission } = fixture();
  const page = source('pages/MainShellPage.ets');
  assert.match(page, /name: 'epPairing',\s*methodList: \['copyPairingCode', 'setPasteBounds'\],/);
  assert.match(page, /PasteButton\(\{[\s\S]*?\.onClick\([\s\S]*?\.onNativePaste\(/);
  assert.match(page, /permission: PAIRING_PERMISSION/);
  assert.deepEqual(permission.javascriptProxyPermission.urlPermissionList, [
    { scheme: 'https', host: 'app.englishpod.local', port: '', path: '/index.html' }
  ]);
  for (const location of ['frame', 'page']) {
    for (const address of ['https://app.englishpod.local/index.html.extra',
      'https://app.englishpod.local:8443/index.html',
      'https://app.englishpod.local.example/index.html', 'http://app.englishpod.local/index.html']) {
      state[location] = address;
      assert.equal(show('1'), false);
      api.copyPairingCode('2', 'K7M9-P2XR');
      state[location] = player;
    }
  }
  assert.equal(state.bounds, null);
  assert.deepEqual(state.writes, []);
  assert.deepEqual(state.replies, []);
  assert.equal(show('3'), true);
  assert.deepEqual({ ...state.bounds }, { id: '3', left: .35, top: .48, width: .3, height: .05, dark: false });
  assert.equal(state.reads, 0);
  assert.equal(api.setPasteBounds('3', NaN, 0, 1, 1, true), false);
  assert.equal(state.bounds, null);
  api.setPasteBounds('4', 0, .9, .2, .2, true);
  assert.equal(state.bounds, null);
});

test('after a rejected slot the readiness check cannot display or authorize a paste', async () => {
  const { api, state, show } = fixture();
  const probe = () => api.setPasteBounds('5', .35, .48, .3, .05, false, true);
  api.setSheetVisible(false);
  assert.equal(show('5'), false);
  assert.equal(probe(), false);
  api.setSheetVisible(true);
  assert.equal(probe(), true);
  assert.equal(state.bounds, null);
  await api.onNativePaste('5', 0);
  assert.equal(state.reads, 0);
  assert.equal(show('5'), true);
  assert.equal(state.bounds.id, '5');
});

test('scanning keeps the native glyph in place without authorizing a read', async () => {
  const { api, state, board, show } = fixture();
  assert.equal(show('7'), true);
  const bounds = { ...state.bounds };
  const read = Promise.withResolvers();
  board.getData = () => { state.reads++; return read.promise; };
  const pending = api.onNativePaste('7', 0);
  await flush();
  assert.equal(show('display'), true);
  assert.deepEqual({ ...state.bounds }, { ...bounds, id: '' });
  for (const id of ['7', 'display', state.bounds.id]) await api.onNativePaste(id, 0);
  assert.equal(state.reads, 1);
  assert.equal(show('8'), true);
  assert.deepEqual({ ...state.bounds }, { ...bounds, id: '8' });
  read.resolve({ getPrimaryText: () => 'K7M9-P2XR' });
  await pending;
  assert.deepEqual(state.replies, []);
  await api.onNativePaste('8', 0);
  assert.deepEqual(state.replies, [['8', 'pasted', 'K7M9P2XR']]);
  assert.equal(show('display'), true);
  api.setSheetVisible(false);
  assert.equal(state.bounds, null);
  assert.equal(show('display'), false);
});

test('copy writes only a valid formatted pairing code and acknowledges successful writes without reading', async () => {
  const { api, board, state, show } = fixture();
  const pending = Promise.withResolvers();
  board.setData = async data => { state.writes.push(data); await pending.promise; };
  api.copyPairingCode('1', 'K7M9-P2XR');
  assert.deepEqual(state.replies, []);
  assert.deepEqual(state.writes, [{ mime: 'text/plain', value: 'K7M9-P2XR' }]);
  show('');
  pending.resolve();
  await flush();
  assert.deepEqual(state.replies, [['1', 'copied', '']]);
  for (const bad of ['ABCD-0123', 'K7M9-P2XL', 'https://example.org', 'K7M9P2XR']) {
    api.copyPairingCode('2', bad);
    assert.deepEqual(state.replies.at(-1), ['2', 'error', '']);
  }
  assert.equal(state.writes.length, 1);
  board.setData = async () => { throw new Error('unavailable'); };
  api.copyPairingCode('3', 'K7M9-P2XR');
  await flush();
  assert.deepEqual(state.replies.at(-1), ['3', 'error', '']);
  assert.equal(state.reads, 0);
});

test('paste access requires native authorization and returns only valid normalized codes', async () => {
  const { api, state, show } = fixture();
  show('7');
  await api.onNativePaste('7', 1);
  assert.deepEqual(state.replies.pop(), ['7', 'denied', '']);
  assert.equal(state.reads, 0);
  await api.onNativePaste('7', 0);
  assert.deepEqual(state.replies.pop(), ['7', 'empty', '']);
  assert.equal(state.reads, 1);
  for (const text of [' K7M9-P2XR ', 'k7m9p2xr', 'epsync://v1/pair?c=K7M9P2XR',
    'epsync://v1/pair?c=K7M9%2DP2XR']) {
    state.text = text;
    await api.onNativePaste('7', 0);
    assert.deepEqual(state.replies.pop(), ['7', 'pasted', 'K7M9P2XR']);
  }
  for (const bad of ['arbitrary private text', 'https://site.invalid/?c=K7M9P2XR',
    'epsync://v2/pair?c=K7M9P2XR', 'epsync://v1/other?c=K7M9P2XR', 'K7M9-00IL']) {
    state.text = bad;
    await api.onNativePaste('7', 0);
    assert.deepEqual(state.replies.pop(), ['7', 'invalid', '']);
    assert.ok(!state.scripts.at(-1).includes(bad));
  }
});

test('hidden, replaced and closed slots cannot accept late clipboard results', async () => {
  const { api, state, board, show } = fixture();
  state.text = 'K7M9-P2XR';
  show('1');
  const read = Promise.withResolvers();
  board.getData = () => { state.reads++; return read.promise; };
  const result = api.onNativePaste('1', 0);
  await flush();
  show('');
  show('2');
  read.resolve({ getPrimaryText: () => state.text });
  await result;
  await api.onNativePaste('1', 0);
  assert.deepEqual(state.replies, []);
  assert.equal(state.reads, 1);
  const write = Promise.withResolvers();
  board.setData = () => write.promise;
  api.copyPairingCode('3', state.text);
  api.setSheetVisible(false);
  assert.equal(state.bounds, null);
  api.setSheetVisible(true);
  write.resolve();
  await flush();
  assert.deepEqual(state.replies, []);
});

test('a detached Web view clears the slot, blocks reads and never logs clipboard contents', async () => {
  const { api, show, controller, state } = fixture();
  show('9');
  controller.getUrl = () => { throw new Error('detached'); };
  await api.onNativePaste('9', 0);
  assert.equal(state.bounds, null);
  assert.equal(state.reads, 0);
  assert.deepEqual(state.replies, []);
  assert.deepEqual(state.warnings, ['Pairing clipboard could not verify the active Web view']);
});

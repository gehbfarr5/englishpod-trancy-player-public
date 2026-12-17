import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import vm from 'node:vm';

const here = dirname(fileURLToPath(import.meta.url));

test('sync modal visibility does not replace playback metadata', () => {
  const source = readFileSync(resolve(here, 'build_flutter_web.py'), 'utf8');
  const scripts = [...source.matchAll(/<script>([\s\S]*?)<\/script>/g)];
  const bridgeScript = scripts.map((match) => match[1]).find((script) => script.includes('window.epMediaElements = []'));
  assert.ok(bridgeScript);
  const forwarded = [];
  const mediaSession = { setActionHandler() {} };
  const mediaElement = function () {};
  mediaElement.prototype.load = function () {};
  mediaElement.prototype.play = function () {};
  const context = {
    window: { location: { origin: 'https://app.englishpod.local' } },
    navigator: { mediaSession },
    HTMLMediaElement: mediaElement,
    MediaMetadata: class { constructor(values) { Object.assign(this, values); } },
    console: { log: (...args) => forwarded.push(args[0]) },
    setInterval() {},
  };
  vm.createContext(context);
  vm.runInContext(bridgeScript, context);
  const state = { title: 'Lesson', subtitle: 'Podcast', isPlaying: true };
  context.console.log('[EP_BRIDGE]' + JSON.stringify(state));
  const original = context.window.epBridgeState;
  assert.equal(mediaSession.playbackState, 'playing');
  assert.equal(mediaSession.metadata.title, 'Lesson');
  context.console.log('[EP_SYNC_MODAL]open');
  context.console.log('[EP_SYNC_MODAL]closed');
  assert.equal(context.window.epBridgeState, original);
  assert.equal(mediaSession.playbackState, 'playing');
  assert.equal(mediaSession.metadata.title, 'Lesson');
  assert.deepEqual(forwarded.slice(-2), ['[EP_SYNC_MODAL]open', '[EP_SYNC_MODAL]closed']);
});

test('system back reaches Flutter while the sync sheet is open', () => {
  const store = readFileSync(resolve(here, '../entry/src/main/ets/state/PlayerStore.ets'), 'utf8');
  const page = readFileSync(resolve(here, '../entry/src/main/ets/pages/MainShellPage.ets'), 'utf8');
  assert.match(store, /msg === '\[EP_SYNC_MODAL\]open' \|\| msg === '\[EP_SYNC_MODAL\]closed'/);
  assert.match(store, /this\.syncModalVisible = msg === '\[EP_SYNC_MODAL\]open'/);
  assert.match(page, /this\.store\.syncModalVisible \|\| this\.store\.activeScreen === 'player'/);
  assert.match(page, /this\.store\.navigateBackInWeb\(\)/);
  const webBuild = readFileSync(resolve(here, 'build_flutter_web.py'), 'utf8');
  const backCommand = webBuild.slice(webBuild.indexOf('if (cmd == \'back\')'), webBuild.indexOf('if (cmd == \'play\')'));
  assert.match(backCommand, /nav\.maybePop\(\)/, 'system back must respect pairing subview navigation');
  assert.doesNotMatch(backCommand, /nav\.pop\(\)/);
});

test('Harmony host passes only the public model name before Flutter starts', () => {
  const store = readFileSync(resolve(here, '../entry/src/main/ets/state/PlayerStore.ets'), 'utf8');
  const url = store.slice(store.indexOf('buildInitialWebUrl(): string'), store.indexOf('private updateSystemBarStyle'));
  assert.match(url, /deviceInfo\.marketName/);
  assert.match(url, /deviceInfo\.productModel/);
  assert.match(url, /encodeURIComponent\(name\)/);
  assert.match(url, /epDeviceName=\$\{model\}/);
  assert.doesNotMatch(url, /serial|udid/i);
});

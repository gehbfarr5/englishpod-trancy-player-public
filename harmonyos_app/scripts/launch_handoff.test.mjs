import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const read = path => readFileSync(new URL(path, import.meta.url), 'utf8');
const scripts = [...read('build_flutter_web.py').matchAll(/<script>([\s\S]*?)<\/script>/g)];
const bridge = scripts.map(m => m[1]).find(s => s.includes('window.epMediaElements = []'));
const bootstrap = read('../../flutter_app/web/flutter_bootstrap.js').replace(/^\{\{.*\}\}/gm, '');

function prepare() {
  const paint = [];
  const events = [];
  const context = {
    window: {
      location: {origin: 'https://app.englishpod.local'},
      addEventListener(name, listener) { this[name] = listener; },
    },
    _flutter: {loader: {load(callbacks) { this.run = callbacks.onEntrypointLoaded; }}},
    HTMLMediaElement: class { load() {} play() {} },
    document: {getElementById() { return {remove() { events.push('hide'); }}; }},
    console: {log(message) { events.push(message); }},
    navigator: {},
    requestAnimationFrame(callback) { paint.push(callback); },
    setInterval() {},
  };
  vm.createContext(context);
  vm.runInContext(bridge, context);
  vm.runInContext(bootstrap, context);
  return {
    events,
    init: () => context._flutter.loader.run({initializeEngine: async () => ({runApp: async () => {}})}),
    notify: ready => context.console.log('[EP_BRIDGE]' + JSON.stringify({ready})),
    firstFrame: context.window['flutter-first-frame'],
    nextPaint: () => paint.splice(0).forEach(callback => callback()),
  };
}

for (const libraryFirst of [false, true]) {
  test('native handoff waits for library data and real frame, libraryFirst=' + libraryFirst, async () => {
    const {init, notify, events, nextPaint, firstFrame} = prepare();
    const started = init();
    const handedOff = () => events.filter(event => event === '[EP_LIBRARY_PAINTED]').length;
    notify(libraryFirst);
    await new Promise(resolve => setImmediate(resolve));
    nextPaint();
    nextPaint();
    assert.equal(events.includes('hide'), false, 'runApp is not a painted frame');
    assert.equal(handedOff(), 0);
    firstFrame();
    nextPaint();
    assert.equal(events.includes('hide'), false);
    nextPaint();
    await started;
    assert.equal(events.includes('hide'), true);
    assert.equal(handedOff(), 0);
    if (!libraryFirst) {
      nextPaint();
      nextPaint();
      assert.equal(handedOff(), 0, 'first frame alone may still show the empty library');
      notify(true);
    }
    nextPaint();
    assert.equal(handedOff(), 0);
    nextPaint();
    assert.equal(handedOff(), 1);
    notify(true);
    nextPaint();
    nextPaint();
    assert.equal(handedOff(), 1, 'no repeat during playback');
  });
}

test('NativeSmileySplash scale is strictly monotonic with no pre-zoom bounce-back', () => {
  const src = read('../entry/src/main/ets/components/NativeSmileySplash.ets');
  assert.equal(src.includes('pulseScale'), false, 'must not apply a pre-zoom scale bounce that snaps back');
  assert.equal(src.includes('Math.sin(Math.PI * pulseT)'), false, 'must not oscillate scale before zoom');
  assert.equal(src.includes('const nextScale = 1.0 + 2.8 * curvedZoom;'), true, 'exit zoom must scale monotonically from 1.0');
  assert.equal(src.includes("clockMode: 'none' | 'displaySync' | 'wall'"), true, 'must keep a single monotonic clock domain');
  const shell = read('../entry/src/main/ets/pages/MainShellPage.ets');
  assert.equal(shell.includes('if (!this.store.splashDismissed)'), true, 'onPageBegin must not replay splash after dismissal');
});

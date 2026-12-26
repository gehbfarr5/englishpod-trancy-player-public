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
  assert.equal(src.includes('DRAW_DURATION_MS = 1440'), true, 'draw duration must align with 1800ms total splash');
  assert.equal(src.includes('PHASE3_DURATION_MS = 360'), true, 'exit zoom duration must align with 1800ms total splash');
  assert.equal(src.includes('new OffscreenCanvas('), true, 'bloom halo must be pre-rendered to an offscreen canvas');
  assert.equal(src.includes('transferToImageBitmap()'), true, 'bloom halo must be cached as an ImageBitmap');
  assert.equal(
    src.indexOf('this.ctx.drawImage(bloomImg') < src.indexOf('// 1. Head as a single continuous CCW spiral'),
    true,
    'bloom halo must be drawn BEHIND the crisp smiley glyph strokes'
  );
  assert.equal(src.includes('LAUNCH_TIMEOUT_MS = 12000'), true, 'splash must enforce a 12-second launch timeout');
  assert.equal(src.includes('onLaunchTimeout'), true, 'splash must surface launch timeout to MainShellPage');
  assert.equal(src.includes('applyHeadOuterLoopClip'), true, 'head reveal must isolate outer start loop from inner ending tail');
  assert.equal(src.includes('applyHeadInnerTailClip'), true, 'head reveal must draw inner ending tail after completing the outer loop');

  const shell = read('../entry/src/main/ets/pages/MainShellPage.ets');
  assert.equal(shell.includes('if (!this.store.splashDismissed)'), true, 'onPageBegin must not replay splash after dismissal');
  assert.equal(shell.includes('onAnimationStarted: () =>'), true, 'ArkWeb must boot in parallel shortly after opening frames so draw->zoom has no pause');
  assert.equal(shell.includes('.onErrorReceive('), true, 'MainShellPage must handle main-frame WebView load errors');
  assert.equal(shell.includes('isMainFrame()'), true, 'onErrorReceive must filter to main-frame errors');
  assert.equal(shell.includes('.onRenderExited('), true, 'MainShellPage must handle WebView render exits');
  assert.equal(shell.includes("Button('Retry')"), true, 'MainShellPage must render a Retry recovery button on launch failure');
  assert.equal(shell.includes('this.store.invalidateScan()'), true, 'onPageBegin and retry must invalidate in-flight QR scans');

  const store = read('../entry/src/main/ets/state/PlayerStore.ets');
  assert.equal(store.includes('getRawFileContentSync'), false, 'handleWebIntercept must not read rawfiles synchronously on the UI thread');
  assert.equal(store.includes('response.setResponseIsReady(false)'), true, 'handleWebIntercept must serve rawfiles asynchronously');
  assert.equal(store.includes('no-cache, no-store, must-revalidate'), true, 'unhashed ArkWeb entrypoints must not be cached immutably');
  assert.equal(store.includes('[EP_BOOT_ERROR]'), true, 'PlayerStore must handle bootstrap error signals');
  assert.equal(store.includes('EnglishPod bootstrap failed'), true, 'PlayerStore must handle flutter_bootstrap failure logs');
  assert.equal(store.includes('evalJsForTest'), false, 'PlayerStore must not expose arbitrary JS execution');
  assert.equal(store.includes('invalidateScan()'), true, 'PlayerStore must invalidate scan epochs cleanly');

  const ability = read('../entry/src/main/ets/entryability/EntryAbility.ets');
  assert.equal(ability.includes('ep_eval_js'), false, 'exported EntryAbility must not accept ep_eval_js intents');
  assert.equal(ability.includes("deviceInfo.deviceType === '2in1'"), true, 'setPreferredOrientation must be skipped on 2in1 devices');
});

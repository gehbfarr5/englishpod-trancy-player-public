import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import test from 'node:test';
import { setImmediate as flush } from 'node:timers/promises';
import vm from 'node:vm';

const ts = createRequire(import.meta.url)(process.env.TYPESCRIPT_PATH ??
  '/Volumes/DevEco-Studio/DevEco-Studio.app/Contents/plugins/openharmony/ace-server/node_modules/typescript/lib/typescript.js');
const signal = '[EP_PLAYBACK_HAPTIC]tick';

// Exercise the real host dispatcher and vibration wrapper without a device.
function fixture() {
  const state = {
    page: 'https://app.englishpod.local/index.html?epHost=harmonyos#/',
    pulses: [], warnings: []
  };
  const kits = {
    '@kit.ArkWeb': { webview: { WebviewController: class { getUrl() { return state.page; } } } },
    '@englishpod/ep_audio': {
      BackgroundAudioKeeper: class {},
      AvSessionController: class { async updateMetadata() {} async updatePlaybackState() {} }
    },
    '@kit.SensorServiceKit': { vibrator: { startVibration: async (effect, attributes) => {
      state.pulses.push({ ...effect, ...attributes });
      if (state.unavailable) throw new Error('No motor');
    } } },
    '@kit.PerformanceAnalysisKit': { hilog: {
      info() {}, warn: (_, tag) => state.warnings.push(tag)
    } }
  };
  function load(path) {
    const source = readFileSync(new URL('../' + path, import.meta.url), 'utf8');
    const exports = {};
    const compiled = ts.transpileModule(source, { compilerOptions: {
      module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, experimentalDecorators: true
    } });
    vm.runInNewContext(compiled.outputText, {
      exports, require: name => kits[name], Trace() {}, ObservedV2() {}
    });
    return exports;
  }
  kits['./PairingClipboard'] = load('entry/src/main/ets/state/PairingClipboard.ets');
  kits['@englishpod/ep_design'] = load('packages/ep_design/src/main/ets/haptics/HapticEngine.ets');
  state.haptics = kits['@englishpod/ep_design'].HapticEngine;
  const { PlayerStore } = load('entry/src/main/ets/state/PlayerStore.ets');
  state.store = PlayerStore.getInstance();
  return state;
}

test('only local button acknowledgements trigger one soft tick each', () => {
  const { store, pulses } = fixture();
  for (const playing of [true, false]) {
    const before = pulses.length;
    store.handleWebConsole('[EP_BRIDGE]' + JSON.stringify({ isPlaying: playing }));
    store.handleWebConsole('[EP_AUDIO_TICK]' + JSON.stringify({ paused: !playing }));
    assert.equal(pulses.length, before);
    store.handleWebConsole(signal);
    assert.equal(store.isPlaying, playing);
    assert.equal(pulses.length, before + 1);
    assert.deepEqual(pulses.at(-1), { type: 'preset', effectId: 'haptic.effect.soft', count: 1, usage: 'touch' });
  }
});

test('hold milestones and confirmation match the soft transport tick', () => {
  const { store, haptics, pulses } = fixture();
  store.handleWebConsole(signal);
  for (const progress of [0, 25, 50, 75, 100]) haptics.pulseProgressMilestone(progress);
  assert.equal(pulses.length, 5);
  for (const pulse of pulses) assert.deepEqual(pulse, pulses[0]);
});

test('unrelated messages and other pages cannot trigger playback feedback', () => {
  const state = fixture();
  state.store.handleWebConsole(signal + 'x');
  state.store.handleWebConsole('log ' + signal);
  state.page = 'https://app.englishpod.local/index.html.extra';
  state.store.handleWebConsole(signal);
  state.store.webController.getUrl = () => { throw new Error('Detached'); };
  state.store.handleWebConsole(signal);
  assert.deepEqual(state.warnings, ['EpFlutterHost']);
  assert.equal(state.pulses.length, 0);
});

test('a rejected vibration is reported once without retrying or toggling playback', async () => {
  const state = fixture();
  state.unavailable = true;
  state.store.handleWebConsole(signal);
  await flush();
  assert.deepEqual(state.warnings, ['HapticEngine']);
  assert.equal(state.pulses.length, 1);
  assert.equal(state.store.isPlaying, false);
});

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, test } from 'node:test';

const mpRoot = join(__dirname, '..');

describe('MP-04 · player onShow() clears stale isPlaying when audio is paused', () => {
  test('syncs data.isPlaying=false and calls stopTick() when detail is ready and audio is paused', () => {
    const globals = globalThis as unknown as { Page: unknown; wx: unknown };
    const prevPage = globals.Page;
    const prevWx = globals.wx;
    let pageDef: any;
    globals.Page = (def: unknown) => {
      pageDef = def;
    };
    globals.wx = {
      getStorageSync: () => undefined,
      setStorageSync: () => {},
      removeStorageSync: () => {},
      getWindowInfo: () => ({ windowWidth: 390, windowHeight: 844, statusBarHeight: 44, safeArea: { top: 44 } }),
      getMenuButtonBoundingClientRect: () => ({ top: 48, bottom: 80, left: 281, right: 368, width: 87, height: 32 }),
    };

    try {
      require('../pages/player/index');
      let stopCalls = 0;
      const patches: Array<Record<string, unknown>> = [];
      const instance: any = {
        ...pageDef,
        data: {
          ...pageDef.data,
          activeTrack: 'pb',
          isAudioLoading: false,
          isPlaying: true,
        },
        currentLessonId: '0001',
        detail: { lessonId: '0001' },
        progressSuspended: false,
        playRequested: true,
        audio: { isPaused: () => true },
        localDiagnostics: null,
        setData(patch: Record<string, unknown>) {
          patches.push(patch);
          Object.assign(this.data, patch);
        },
        stopTick() {
          stopCalls += 1;
        },
        startTick() {},
      };

      pageDef.onShow.call(instance);
      assert.equal(instance.playRequested, false);
      assert.equal(instance.data.isPlaying, false);
      assert.equal(stopCalls, 1);
      assert.ok(patches.some((p) => p.isPlaying === false));
    } finally {
      globals.Page = prevPage;
      globals.wx = prevWx;
    }
  });
});

describe('MP-03 / MP-06 / MP-08 / MP-10 · template and stylesheet invariants', () => {
  test('MP-03 Dialogue section header keeps tap-to-seek, highlight, and non-collapsible structure', () => {
    const wxml = readFileSync(join(mpRoot, 'components/transcript/index.wxml'), 'utf8');
    assert.match(wxml, /<block wx:for="\{\{item\.lines\}\}" wx:for-item="ln" wx:key="segIdx">/);
    assert.match(wxml, /wx:if="\{\{item\.lines\[0\]\.isSection\}\}"[\s\S]*hl\.lineClass\(item\.lines\[0\]\.segIdx, activeSegIdx\)[\s\S]*data-idx="\{\{item\.lines\[0\]\.segIdx\}\}"[\s\S]*bindtap="onLineTap"/);
    const dialogueBlock = wxml.match(/<view[^>]*class="tr__dialogue"[\s\S]*?<\/view>\s*\n\s*<!--/)?.[0] ?? '';
    assert.ok(dialogueBlock.length > 0);
    assert.doesNotMatch(dialogueBlock, /toggle/i);
  });

  test('MP-06 .sync-btn uses min-height: 44px with vertical padding and StadiumBorder', () => {
    const wxss = readFileSync(join(mpRoot, 'components/sync-modal/index.wxss'), 'utf8');
    const btnBlock = wxss.match(/\.sync-btn\s*\{([^}]+)\}/)?.[1] ?? '';
    assert.match(btnBlock, /min-height:\s*44px/);
    assert.match(btnBlock, /padding-top:\s*8px/);
    assert.match(btnBlock, /padding-bottom:\s*8px/);
    assert.match(btnBlock, /border-radius:\s*9999px/);
    assert.doesNotMatch(btnBlock, /(?:^|[\s;])height:\s*44px/);
  });

  test('MP-08 .deck__completion uses min-height: 28px', () => {
    const wxss = readFileSync(join(mpRoot, 'components/pinned-top-deck/index.wxss'), 'utf8');
    const block = wxss.match(/\.deck__completion\s*\{([^}]+)\}/)?.[1] ?? '';
    assert.match(block, /min-height:\s*28px/);
    assert.doesNotMatch(block, /(?:^|[\s;])height:\s*28px/);
  });

  test('MP-10 sync-progress-target ID is scoped exclusively to the active page view', () => {
    const wxml = readFileSync(join(mpRoot, 'components/sync-modal/index.wxml'), 'utf8');
    const staticIds = wxml.match(/id="sync-progress-target"/g) ?? [];
    assert.equal(staticIds.length, 0, 'must not unconditionally mount duplicate id="sync-progress-target"');
    const dynamicIds = wxml.match(/id="\{\{[^}]*sync-progress-target[^}]*\}\}"/g) ?? [];
    assert.equal(dynamicIds.length, 2);
  });
});

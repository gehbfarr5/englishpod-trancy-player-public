/**
 * `core/highlightCursor.ts` 单测（句级）。
 *
 * 关键断言：
 *   1. 「索引不变则不产出更新」——同一时间点连续调用只产出一次；
 *   2. 稳定播放 30 秒的产出次数 = 句切换次数（句级，实测远低于词级）；
 *   3. payload 仅含 `{ activeSegIdx }` 且序列化后 < 100B。
 */

import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import { HighlightCursorTracker } from './highlightCursor';
import { Segment } from './types';

/** 构造 `count` 个等长片段（每个 `segSeconds` 秒），首尾相接。 */
function buildSegments(count: number, segSeconds: number): Segment[] {
  const out: Segment[] = [];
  for (let i = 0; i < count; i += 1) {
    const start = i * segSeconds;
    out.push({
      id: i,
      speaker: 'M',
      text: `line ${i}`,
      isSection: false,
      inDialogueBlock: false,
      start,
      end: start + segSeconds,
      words: [],
    });
  }
  return out;
}

describe('HighlightCursorTracker · 句级变化才产出', () => {
  test('空片段集：首个游标为 -1，之后不再产出', () => {
    const t = new HighlightCursorTracker([]);
    assert.deepEqual(t.update(2), { segIdx: -1 });
    assert.equal(t.update(2), null);
    assert.equal(t.update(3), null);
  });

  test('首次 update 必产出', () => {
    const t = new HighlightCursorTracker(buildSegments(3, 5));
    const first = t.update(0);
    assert.ok(first);
    assert.equal(first.segIdx, 0);
  });

  test('同一时间点连续多次调用 → 只产出一次', () => {
    const t = new HighlightCursorTracker(buildSegments(3, 5));
    assert.ok(t.update(6));
    assert.equal(t.update(6), null);
    assert.equal(t.update(6), null);
  });

  test('同一句内时间推进 → 不产出（句下标未变）', () => {
    const t = new HighlightCursorTracker(buildSegments(3, 5));
    t.update(6); // seg 1
    assert.equal(t.update(6.5), null);
    assert.equal(t.update(7.0), null);
    assert.equal(t.update(9.9), null);
  });

  test('跨句 → 产出一次且 segIdx 前进', () => {
    const t = new HighlightCursorTracker(buildSegments(3, 5));
    t.update(6);
    const next = t.update(10); // seg 2
    assert.ok(next);
    assert.equal(next.segIdx, 2);
  });

  test('setSegments 后下一次 update 重新产出', () => {
    const t = new HighlightCursorTracker(buildSegments(3, 5));
    t.update(6);
    t.setSegments(buildSegments(3, 5));
    assert.ok(t.update(6));
  });
});

describe('HighlightCursorTracker · setData 预算（句级）', () => {
  test('稳定播放 30 秒：每秒变化 ≤ 4 次，且 payload < 100B', () => {
    const seconds = 30;
    // 6 个 5 秒片段：30s 内共 6 次切换 → 0.20 次/秒
    const tracker = new HighlightCursorTracker(buildSegments(6, 5));

    const TICK_MS = 250;
    const ticks = (seconds * 1000) / TICK_MS;

    let emissions = 0;
    let maxPayloadBytes = 0;
    for (let i = 0; i <= ticks; i += 1) {
      const positionSec = (i * TICK_MS) / 1000;
      const changed = tracker.update(positionSec);
      if (changed) {
        emissions += 1;
        maxPayloadBytes = Math.max(
          maxPayloadBytes,
          Buffer.byteLength(JSON.stringify(tracker.toPayload()), 'utf8'),
        );
      }
    }

    const perSecond = emissions / seconds;
    console.log(
      `[highlightCursor budget] ${seconds}s 内产出变化 ${emissions} 次 → ${perSecond.toFixed(2)} 次/秒；` +
        `payload 最大 ${maxPayloadBytes}B`,
    );

    assert.ok(perSecond <= 4, `每秒变化应 ≤ 4，实际 ${perSecond}`);
    assert.ok(maxPayloadBytes < 100, `payload 应 < 100B，实际 ${maxPayloadBytes}B`);
  });

  test('payload 字段仅为 activeSegIdx', () => {
    const tracker = new HighlightCursorTracker(buildSegments(3, 5));
    tracker.update(6);
    assert.deepEqual(Object.keys(tracker.toPayload()), ['activeSegIdx']);
  });
});

// Wire the actual WXS callbacks through the control dock and Page methods.
// The audio adapter and journal are deliberately isolated from WeChat/storage.
test('scrub preview follows the latest finger location without moving the playback cursor', async (t) => {
  const env = globalThis as any;
  const original = {wx: env.wx, Page: env.Page, Component: env.Component};
  let player: any, dock: any;
  env.wx = {getStorageSync: () => undefined};
  env.Page = (d: unknown) => { player = d; };
  env.Component = (d: unknown) => { dock = d; };
  t.after(() => Object.assign(env, original));
  await import('../pages/player/index');
  require('../components/control-dock/index');
  const wxs = require('../components/control-dock/progress.wxs');
  const {progressJournal} = await import('../services/progressJournal');
  const seeks: number[] = [], commits: number[] = [], rows: number[] = [];
  t.mock.method(progressJournal, 'setPlayheadAnchor', () => {});
  t.mock.method(progressJournal, 'commit', (entry: {positionMs: number}) => commits.push(entry.positionMs));

  function setData(this: any, patch: object) { Object.assign(this.data, patch); }
  const segments = buildSegments(10, 10);
  const tracker = new HighlightCursorTracker(segments);
  tracker.update(2);
  const page: any = {
    ...player, data: {...player.data, collapsedBoxIds: [4]}, setData,
    audio: {seek: (s: number) => seeks.push(s), isPaused: () => true, getPositionSec: () => 2},
    currentLessonId: '0001', detail: {lessonId: '0001'}, segmentsByTrack: {pb: segments},
    durations: {pb: 100}, tracker, segBoxIds: [-1,-1,-1,-1,-1,-1,4],
    scrollToSegment(seg: number) { rows.push(seg); },
  };
  const {methods, data} = dock;
  const owner: any = {
    ...methods, setData, data: {...data},
    callMethod(name: string, detail: object) { this[name](detail); },
    triggerEvent(name: string, detail: object) {
      page['on' + name[0].toUpperCase() + name.slice(1)]({detail});
    },
    selectComponent() { return {setStyle() {}}; },
  };
  const touch = (x: number) => ({
    currentTarget: {dataset: {left: 20, width: 100}},
    changedTouches: [{clientX: 20 + x}],
  });
  wxs.touchstart(touch(15), owner);
  wxs.touchmove(touch(33), owner);
  wxs.touchmove(touch(66), owner);
  await new Promise(resolve => setTimeout(resolve, 50));
  assert.deepEqual(page.data.scrubPreview, {label: '1:06', segIdx: 6});
  assert.deepEqual(page.data.collapsedBoxIds, []);
  assert.equal(tracker.current().segIdx, 0);
  assert.deepEqual(rows, [1,6]);
  assert.deepEqual(seeks, []);
  assert.deepEqual(commits, []);

  page.clockSample = {positionSec: 29, atMs: Date.now()};
  page.tick(true);
  assert.equal(tracker.current().segIdx, 2);
  assert.equal(page.data.scrubPreview.segIdx, 6);
  assert.deepEqual(rows, [1,6]);
  page.armSettle(98);
  wxs.touchmove(touch(45), owner);
  wxs.touchend(touch(80), owner);
  wxs.touchend(touch(90), owner);
  await new Promise(resolve => setTimeout(resolve, 50));
  assert.equal(page.data.scrubPreview, null);
  assert.equal(page.data.isPlaying, false);
  assert.equal(page.data.activeSegIdx, 8);
  assert.equal(page.data.positionLabel, '1:20');
  assert.equal(page.effectivePositionSec(), 80);
  assert.deepEqual(seeks, [80]);
  assert.deepEqual(commits, [80000]);
  assert.deepEqual(rows, [1,6,8]);

  page.data.isLessonLocked = true;
  page.maxAllowedSegIdx = 5;
  wxs.touchstart(touch(98), owner);
  assert.equal(page.data.scrubPreview.segIdx, 5);
  wxs.touchmove(touch(10), owner);
  wxs.touchcancel(touch(0), owner);
  await new Promise(resolve => setTimeout(resolve, 50));
  assert.equal(page.data.scrubPreview, null);
  assert.equal(page.data.positionLabel, '1:20');
  assert.deepEqual(seeks, [80]);
  assert.deepEqual(commits, [80000]);

  page.segmentsByTrack.pb = [];
  wxs.touchstart(touch(50), owner);
  assert.deepEqual(page.data.scrubPreview, {label: '0:50', segIdx: -1});
  wxs.touchcancel(touch(0), owner);
});

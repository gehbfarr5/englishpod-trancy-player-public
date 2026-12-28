import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setTimeout as wait } from 'node:timers/promises';
import { LearningStore, RECORD_KEY_PREFIX } from '../adapters/wechat/learningStore';
import { HighlightCursorTracker } from './highlightCursor';
import { createLearningRecord } from './learningRecord';
import { isValidCanonicalLessonId, SYNC_STATE_STORAGE_KEY } from './syncModels';
import { TrackStateMachine } from './trackStateMachine';
import type { TranscriptBlockVM } from './transcriptView';
import type { LessonDetail, Segment } from './types';

const lessonIds = Array.from({ length: 365 }, (_, i) => String(i + 1).padStart(4, '0'))
  .filter(isValidCanonicalLessonId);

function lesson(lessonId: string): LessonDetail {
  // A dialogue block straddles the old six-line boundary.
  const pb: Segment[] = Array.from({ length: 12 }, (_, id) => ({
    id, speaker: 'M', text: `Line ${id + 1}`, start: id * 2, end: id * 2 + 2,
    isSection: false, inDialogueBlock: id >= 4 && id <= 7, words: [],
  }));
  return {
    lessonId, lessonNumber: Number(lessonId), code: 'B' + lessonId, level: 'Elementary',
    title: lessonId, rawTitle: lessonId, vocabulary: [],
    audio: { pb: `audio/${lessonId}/pb.mp3`, dg: `audio/${lessonId}/dg.mp3`, rv: null },
    tracks: { pb, dg: pb.slice(0, 8) },
  };
}

test('the library links all 335 lessons without an account lookup', async (t) => {
  const host = globalThis as unknown as { App: unknown; Page: unknown; wx: unknown };
  const previous = { App: host.App, Page: host.Page, wx: host.wx };
  t.after(() => Object.assign(host, previous));
  const storage = new Map<string, string>();
  const legacyKey = 'ep_user_entitlement_v1';
  const accountReads: string[] = [];
  const calls: string[] = [];
  const routes: string[] = [];
  const events: Record<string, () => void> = {};
  const audio = {
    src: '', duration: 24, currentTime: 0, paused: true,
    play() { this.paused = false; events.onPlay(); },
    pause() { this.paused = true; },
    seek(seconds: number) { this.currentTime = seconds; },
  };
  for (const event of ['Canplay', 'Play', 'Pause', 'Stop', 'Ended', 'TimeUpdate',
    'Seeked', 'Waiting', 'Error', 'Prev', 'Next']) {
    const key = 'on' + event;
    Object.assign(audio, { [key]: (handler: () => void) => { events[key] = handler; } });
  }
  host.wx = {
    getStorageSync: (key: string) => {
      if (key === legacyKey) accountReads.push(key);
      return storage.get(key);
    },
    setStorageSync: (key: string, value: string) => storage.set(key, value),
    removeStorageSync: (key: string) => storage.delete(key),
    getStorageInfoSync: () => ({ keys: [...storage.keys()] }),
    navigateTo: ({ url }: { url: string }) => routes.push(url),
    createSelectorQuery: () => ({
      select() { return this; }, boundingClientRect() { return this; },
      fields() { return this; }, exec() {},
    }),
    getBackgroundAudioManager: () => audio,
    cloud: {
      init() {},
      async callFunction({ name }: { name: string }) {
        calls.push(name);
        throw new Error('No account service available');
      },
    },
  };
  // Services read the resume anchor on first import, so install wx before loading them.
  const { AUDIO_LOAD_UNLOCK_DELAY_MS } = await import('../services/playbackSession');
  const { syncService } = await import('../services/syncService');
  let app: any, library: any, player: any;
  host.App = (definition: unknown) => { app = definition; };
  const initSync = t.mock.method(syncService, 'init', () => syncService.getSnapshot());
  t.mock.method(console, 'info', () => {});
  require('../app.ts');
  app.onLaunch();
  assert.equal(app.globalData.cloudReady, true);
  assert.equal(initSync.mock.callCount(), 1);

  host.Page = (definition: unknown) => { library = definition; };
  require('../pages/library/index.ts');
  library.lessons = lessonIds.map(lesson);
  const cards = library.buildVisibleLessons();
  assert.equal(cards.length, 335);
  assert.deepEqual(cards.map((card: { lessonId: string }) => card.lessonId), lessonIds);
  assert.ok(cards.every((card: { statusLabel: string }) => card.statusLabel === 'New'));
  for (const card of cards) library.onLessonTap({ detail: { lessonId: card.lessonId } });
  assert.deepEqual(routes, lessonIds.map(id => `/pages/player/index?lessonId=${id}&intent=library`));

  host.Page = (definition: unknown) => { player = definition; };
  require('../pages/player/index.ts');
  Object.assign(player, {
    lessonIds,
    adapter: {
      getLessonDetail: async (id: string) => lesson(id),
      resolveAudioFileId: (id: string, track: string) => `https://example.invalid/${id}/${track}.mp3`,
    },
    tracker: new HighlightCursorTracker(),
    machine: new TrackStateMachine('pb', 1),
    setData(patch: object) { Object.assign(player.data, patch); },
    startTick() {}, // Drive media time explicitly.
    scrollToSegment() {},
  });
  player.setupAudio();
  for (const id of ['0006', '0335', '0365']) {
    await t.test(`${id} keeps the entire transcript, playback, seeking and saved progress`, async () => {
      // Fresh install, old non-VIP cache, then a past purchase on upgrade.
      const cached = id === '0006' ? undefined : JSON.stringify({ isVip: id === '0365' });
      if (cached) storage.set(legacyKey, cached);
      // The last lesson starts with old learning data and an existing sync pairing.
      if (id === '0365') {
        storage.set(SYNC_STATE_STORAGE_KEY, 'existing pairing');
        storage.set(RECORD_KEY_PREFIX + id, JSON.stringify({
          ...createLearningRecord(id), revision: 3,
          podcast: { committedPositionMs: 14000, committedSegmentIndex: 7, durationMs: 24000 },
          dialogue: { committedPositionMs: 3000, committedSegmentIndex: 1, durationMs: 16000 },
        }));
        app.onLaunch();
      }
      await player.loadLessonDetail(id, 'library');
      assert.equal(player.data.playerErrorMsg, '');
      assert.equal(audio.src, `https://example.invalid/${id}/pb.mp3`);
      events.onCanplay();
      await wait(AUDIO_LOAD_UNLOCK_DELAY_MS + 1);
      assert.equal(audio.paused, false);
      assert.equal(player.data.isPlaying, true);
      assert.equal(player.data.hasNextLesson, id !== '0365');
      assert.equal(audio.currentTime, id === '0365' ? 14 : 0);
      const rows = (player.data.blocksPb as TranscriptBlockVM[]).flatMap(
        block => block.kind === 'host' ? [block.line] : block.lines,
      );
      assert.deepEqual(rows.map(line => line.segIdx), Array.from({ length: 12 }, (_, i) => i));

      player.onLineTap({ detail: { segIdx: 5 } });
      player.onNextSentence();
      assert.equal(audio.currentTime, 12);
      player.onLineTap({ detail: { segIdx: 5 } });
      audio.currentTime = 12.5;
      events.onTimeUpdate();
      player.tick(true);
      assert.equal(audio.paused, false);
      assert.equal(player.data.activeSegIdx, 6);
      player.onToggle();
      events.onPause();
      assert.equal(player.data.isPlaying, false);
      player.onToggle();
      assert.equal(player.data.isPlaying, true);
      player.onLineTap({ detail: { segIdx: 10 } });
      assert.equal(audio.currentTime, 20);
      const scrub = { detail: { ratio: 0.75 } };
      player.onScrubStart(scrub);
      assert.equal(player.data.scrubPreview.segIdx, 9);
      assert.equal(audio.currentTime, 20);
      player.onScrubEnd(scrub);
      assert.equal(audio.currentTime, 18);
      assert.equal(player.data.activeSegIdx, 9);
      assert.equal(storage.get(legacyKey), cached);
      const saved = new LearningStore().loadRecord(id);
      assert.equal(saved.podcast?.committedPositionMs, 18000);
      assert.equal(saved.podcast?.committedSegmentIndex, 9);
      if (id === '0365') {
        assert.equal(saved.dialogue?.committedPositionMs, 3000);
        assert.ok(saved.revision > 3);
        assert.equal(storage.get(SYNC_STATE_STORAGE_KEY), 'existing pairing');
      }
    });
  }
  assert.deepEqual(accountReads, []);
  assert.deepEqual(calls, []);
});

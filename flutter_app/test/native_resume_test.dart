import 'dart:async';
import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/native_resume.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const before = LessonProgressRecord(
    pbPosSec: 113,
    pbDurSec: 954,
    pbSegIdx: 28,
    progressPct: 11,
    dgPosSec: 7,
    dgDurSec: 60,
    dgSegIdx: 2,
  );
  SyncTrackPoint point(int ms) =>
      SyncTrackPoint(positionMs: ms, updatedAtMs: 42);
  SyncLessonDelta delta({int? pb, int? dg}) => SyncLessonDelta(
        lessonId: '0014',
        lessonCompleted: false,
        pb: pb == null ? null : point(pb),
        dg: dg == null ? null : point(dg),
      );

  test('cold start restores a duration only from the requested track', () {
    final saved = before.copyWith(lastTrack: 'dg');
    expect(saved.cachedDurationFor('pb', 38), 954);
    expect(saved.cachedDurationFor('dg', 7), 60);
    expect(saved.cachedDurationFor('dg', 60), 60);
    expect(saved.copyWith(dgDurSec: 0).cachedDurationFor('dg', 7), 0);
    expect(saved.cachedDurationFor('pb', 0), 954);
  });

  test('unknown, placeholder and inconsistent totals stay unknown', () {
    for (final invalid in [0.0, -1.0, 1.0, 37.9, double.nan, double.infinity]) {
      final saved = before.copyWith(pbDurSec: invalid);
      expect(saved.cachedDurationFor('pb', 38), 0);
      expect(saved.cachedDurationFor('dg', 7), 60);
    }
    expect(before.copyWith(pbDurSec: 1).cachedDurationFor('pb', 0), 0);
  });

  test('a remote change cannot flash over the active Podcast row', () {
    final newer = mergeRemoteLesson(before, delta(pb: 114000));
    expect(newer.progressPct, 11);
    int visible(double? live) => libraryPodcastPercent(
          savedPercent: newer.progressPct,
          liveSeconds: live,
          durationSeconds: 954,
        );
    expect(visible(33.672), 3);
    expect(visible(null), 11);
    expect(newer.pbPosSec, 114);
  });

  test('a remote rewind stays pending while the local audio runs ahead', () {
    expect(
        libraryPodcastPercent(
            savedPercent: 3, liveSeconds: 114.2, durationSeconds: 954),
        11);
    expect(
        libraryPodcastPercent(
            savedPercent: 3, liveSeconds: null, durationSeconds: 954),
        3);
    expect(
        libraryPodcastPercent(
            savedPercent: 3, liveSeconds: 114.2, durationSeconds: 0),
        3);
  });

  test('scrubbing into the last 5% does not complete or discard a checkpoint',
      () {
    final saved = nextLessonProgressSnapshot(
      prev: before,
      track: 'pb',
      currentPositionSec: 930,
      currentSegmentIndex: 46,
      durationSec: 954,
      playing: false,
      viewingPlayer: true,
      markPbComplete: false,
      nowMs: 1,
      isSeeking: true,
    );
    final restored = LessonProgressRecord.fromJson(saved.toJson());
    expect([restored.isCompleted, restored.progressPct, restored.pbPosSec],
        [false, 97, 930]);
    expect(mergeRemoteLesson(restored, delta(dg: 13000)).isCompleted, false);
  });
  test('a playback advance may complete the same course after a seek', () {
    final saved = nextLessonProgressSnapshot(
      prev: before,
      track: 'pb',
      currentPositionSec: 930.5,
      currentSegmentIndex: 46,
      durationSec: 954,
      playing: true,
      viewingPlayer: true,
      markPbComplete: false,
      nowMs: 2,
    );
    expect(saved.isCompleted, true);
    final rewound = mergeRemoteLesson(saved, delta(pb: 0));
    expect([rewound.isCompleted, rewound.pbPosSec, rewound.dgPosSec],
        [true, 0, 7]);
  });

  test(
      'the exact checkpoint can go backwards and forwards within the same lesson',
      () {
    final back = mergeRemoteLesson(before, delta(pb: 32825));
    expect([back.pbPosSec, back.progressPct, back.dgPosSec], [32.825, 3, 7]);
    final forward = mergeRemoteLesson(back, delta(pb: 114200));
    expect([forward.pbPosSec, forward.progressPct], [114.2, 11]);
    expect(forward.updatedAtMs, 42);
  });
  test('dialogue never overwrites podcast or revokes completion', () {
    final record =
        mergeRemoteLesson(before.copyWith(isCompleted: true), delta(dg: 22000));
    expect([
      record.dgPosSec,
      record.pbPosSec,
      record.progressPct,
      record.isCompleted
    ], [
      22,
      113,
      11,
      true
    ]);
  });
  test(
      'missing duration uses the loaded track, near-zero remains a valid resume point',
      () {
    final item = mergeRemoteLesson(
        const LessonProgressRecord(), delta(pb: 113050),
        pbDuration: 954);
    expect([item.pbDurSec, item.progressPct], [954, 11]);
    final rewound = mergeRemoteLesson(item, delta(pb: 80));
    expect([rewound.pbPosSec, rewound.progressPct], [.08, 0]);
  });
  test(
      'active or paused on transcript defers seek, no replay of a passive change',
      () async {
    final s = NativeResume();
    var idle = false;
    final events = <int>[];
    Future<bool> reconcile() => s.align(
          canSeek: () => idle,
          seek: (ms) async {
            events.add(ms);
          },
          onAligned: events.add,
        );
    s.acceptRemote(32000);
    expect(await reconcile(), false);
    expect(events, isEmpty);
    idle = true;
    expect(await reconcile(), true);
    expect(events, [32000, 32000]);
    expect(s.hasLocalChange, false);
    expect(await reconcile(), true);
    expect(events.length, 2);
  });
  test('tapping play mid-seek joins it, only most recent target is published',
      () async {
    final s = NativeResume()..acceptRemote(113000);
    final gate = Completer<void>();
    final events = <String>[];
    Future<bool> reconcile() => s.align(
          canSeek: () => true,
          seek: (ms) async {
            events.add('seek $ms');
            await gate.future;
          },
          onAligned: (ms) => events.add('show $ms'),
        );
    final first = reconcile();
    await Future<void>.delayed(Duration.zero);
    final tap = reconcile().then((ok) {
      if (ok) events.add('play');
    });
    s.acceptRemote(32000);
    expect(events, ['seek 113000']);
    gate.complete();
    await Future.wait([first, tap]);
    expect(events, ['seek 113000', 'seek 32000', 'show 32000', 'play']);
  });
  test('load replacement invalidates a slow seek and any waiting play',
      () async {
    final s = NativeResume()..acceptRemote(113000);
    final gate = Completer<void>();
    final job = s.align(
        canSeek: () => true,
        seek: (_) => gate.future,
        onAligned: (_) => fail('stale alignment'));
    await Future<void>.delayed(Duration.zero);
    s.resetSource();
    gate.complete();
    expect(await job, false);
    expect(s.pendingMs, isNull);
  });
  test('failed seek is retriable and never authorizes stale playback',
      () async {
    final s = NativeResume()..acceptRemote(32000);
    await expectLater(
        s.align(
            canSeek: () => true,
            seek: (_) async => throw StateError('seek'),
            onAligned: (_) => fail('failed seek')),
        throwsStateError);
    expect(s.pendingMs, 32000);
    expect(
        await s.align(
            canSeek: () => true, seek: (_) async {}, onAligned: (_) {}),
        true);
  });
  test('only real local progress after a remote checkpoint may supersede it',
      () {
    final s = NativeResume();
    expect(s.hasLocalChange, false);
    s.recordLocalChange();
    s.acceptRemote(32000);
    expect(s.hasLocalChange, false);
    s.recordLocalChange();
    expect(s.pendingMs, isNull);
    expect(s.hasLocalChange, true);
    s.didFlush();
    expect(s.hasLocalChange, false);
  });
}

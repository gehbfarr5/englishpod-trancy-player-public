import 'dart:async';

import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show FakeAudio, detail;

class _Media extends FakeAudio {
  int starts = 0;
  @override
  Future<void> play() {
    starts++;
    return super.play();
  }
}

void main() {
  late Completer<void> frame;
  late ContractPlayer p;
  late List<_Media> media;
  late int yields;

  setUp(() async {
    media = [];
    frame = Completer<void>();
    yields = 0;
    p =
        ContractPlayer(
            audioFactory: () {
              media.add(_Media());
              return media.last;
            },
            readLesson: (id) async => detail(id),
            write: (_) async {},
            beforeFirstEntryPlay: () {
              yields++;
              return frame.future;
            },
          )
          ..lessons = [
            for (final id in ['0001', '0002'])
              LessonSummary.fromJson({'lesson_id': id}),
          ];
    await p.open('0001', EntryIntent.preload);
  });

  tearDown(() {
    if (!media.last.disposed) p.dispose();
  });

  for (final intent in [EntryIntent.library, EntryIntent.resume]) {
    test(
      'Web first prepared $intent yields one frame and keeps its cue',
      () async {
        await p.seek(13);
        await p.open('0001', EntryIntent.resume);
        expect(yields, 0);
        final pending = p.open('0001', intent, requestPlay: true);
        expect(p.wantsPlay, isTrue);
        expect(media.single.starts, 0);
        frame.complete();
        await pending;
        expect(media.single.starts, 1);
        expect(media.single.pos, 13);
        await p.setPlaying(false);
        await p.open('0001', intent, requestPlay: true);
        expect(media.single.starts, 2);
        expect(yields, 1);
      },
    );
  }

  for (final action in ['pause', 'switch', 'dispose', 'replace']) {
    test('Web first media start cannot overtake $action', () async {
      final pending = p.open('0001', EntryIntent.library, requestPlay: true);
      final first = media.single;
      expect(first.starts, 0);
      switch (action) {
        case 'pause':
          await p.setPlaying(false);
        case 'switch':
          await p.open('0002', EntryIntent.library, requestPlay: true);
          expect(media.last.audible, isTrue);
        case 'dispose':
          p.dispose();
        case 'replace':
          await p.setPlaying(false);
          await p.setPlaying(true);
      }
      frame.complete();
      await pending;
      expect(first.starts, action == 'replace' ? 1 : 0);
      expect(first.audible, action == 'replace');
    });
  }

  for (final position in [13.0, 100.0]) {
    test(
      'Web seek to $position during first frame preserves the final intent',
      () async {
        final pending = p.open('0001', EntryIntent.library, requestPlay: true);
        await p.seek(position);
        frame.complete();
        await pending;
        expect(media.single.pos, position);
        expect(media.single.audible, position < 100);
        expect(p.playing, media.single.audible);
      },
    );
  }

  for (final action in ['seek', 'restart', 'pause', 'end']) {
    test('Web delayed first-play denial after $action', () async {
      final gate = Completer<void>();
      media.single.playGate = gate;
      frame.complete();
      await p.open('0001', EntryIntent.library, requestPlay: true);
      switch (action) {
        case 'seek':
          await p.seek(14);
        case 'restart':
          await p.restart();
        case 'pause':
          await p.setPlaying(false);
        case 'end':
          await p.seek(100);
      }
      gate.completeError(StateError('NotAllowedError'));
      await Future<void>.delayed(Duration.zero);
      expect(media.single.starts, 1);
      expect(p.waitingGesture, action == 'seek' || action == 'restart');
      expect(p.playing, isFalse);
      expect(p.wantsPlay, isFalse);
    });
  }

  test('Web user playback from an open player stays immediate', () async {
    await p.open('0001', EntryIntent.resume);
    await p.setPlaying(true);
    expect(yields, 0);
    expect(media.single.starts, 1);
  });

  test(
    'Web denied first play offers direct retry without auto-retrying',
    () async {
      media.single.playFailure = StateError('NotAllowedError');
      final pending = p.open('0001', EntryIntent.library, requestPlay: true);
      frame.complete();
      await pending;
      await Future<void>.delayed(Duration.zero);
      expect(p.waitingGesture, isTrue);
      expect(media.single.starts, 1);
      media.single.playFailure = null;
      await p.setPlaying(true);
      expect(media.single.audible, isTrue);
      expect(p.waitingGesture, isFalse);
      expect(yields, 1);
    },
  );
}

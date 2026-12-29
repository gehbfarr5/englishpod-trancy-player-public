import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show FakeAudio, make;

class _Audio extends FakeAudio {
  int plays = 0;

  @override
  Future<void> play() {
    plays++;
    return super.play();
  }
}

void main() {
  for (final playing in [true, false]) {
    test(
        'Ready PB enters from list without interrupting media (playing=$playing)',
        () async {
      final audio = _Audio();
      final player = make(factory: () => audio);
      addTearDown(player.dispose);
      await player.open('0001', EntryIntent.preload);
      if (playing) {
        await player.setPlaying(true);
        player.tick(29);
      } else {
        await player.seek(29);
      }
      await player.switchTrack('vocab');
      final before = player.generation;
      final states = <(bool, double)>[];
      player.addListener(() => states.add((player.loading, player.duration)));
      await player.open('0001', EntryIntent.library, requestPlay: true);
      expect(states, isNotEmpty);
      expect(states, everyElement((false, 100.0)));
      expect(player.generation, before);
      expect(player.tab, 'pb');
      expect(player.lastOpened, '0001');
      expect(player.position, 29);
      expect(player.playing, isTrue);
      expect(audio.disposed, isFalse);
      expect(audio.plays, 1);
    });
  }

  test('List respects pending checkpoints, completed replay and failed loads',
      () async {
    final player = make();
    addTearDown(player.dispose);
    await player.open('0001', EntryIntent.preload);
    final record = player.record('0001');
    record.tracks['pb']!.position = 32;
    await player.open('0001', EntryIntent.library, requestPlay: true);
    expect(player.position, 32);
    player.tick(34);
    record.completed = true;
    await player.open('0001', EntryIntent.library, requestPlay: true);
    expect(player.position, 0);
    expect(record.completed, isTrue);
    expect(record.tracks['pb']!.position, 34);
    final failed =
        make(factory: () => FakeAudio()..failure = StateError('404'));
    addTearDown(failed.dispose);
    await failed.open('0001', EntryIntent.preload);
    final before = failed.generation;
    await failed.open('0001', EntryIntent.library, requestPlay: true);
    expect(failed.generation, greaterThan(before));
    expect(failed.error, isNotNull);
    expect(failed.playing, isFalse);
  });
}

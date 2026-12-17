import 'dart:async';

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:englishpod_trancy/widgets/player_transport_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show FakeAudio, make;

class _Audio extends FakeAudio {
  Completer<void>? pauseGate;

  @override
  Future<void> pause() async {
    await pauseGate?.future;
    await super.pause();
  }
}

Future<(ContractPlayer, _Audio, List<String>)> _open(
  WidgetTester tester, {
  bool library = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  late _Audio audio;
  final player = make(factory: () => audio = _Audio());
  await tester.pumpWidget(MaterialApp(
    home: ImmersivePlayerScreen(
      webPlayer: player,
      initialPreference: AppThemePreference.light,
    ),
  ));
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
  if (!library) {
    await tester.tap(find.text('START LISTENING').first);
    await tester.pumpAndSettle();
    await player.setPlaying(false);
    await tester.pumpAndSettle();
  }
  final haptics = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') {
      haptics.add(call.arguments as String);
    }
    return null;
  });
  addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return (player, audio, haptics);
}

void main() {
  const tick = 'HapticFeedbackType.selectionClick';
  final hero = find.byKey(const ValueKey('web_audio_hero'));

  testWidgets('a track tap ticks once and the Library button stays silent',
      (tester) async {
    final (player, _, haptics) = await _open(tester);
    await tester.tap(find.text('Dialogue'));
    await tester.pumpAndSettle();
    expect(player.track, 'dg');
    expect(haptics, [tick]);
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('web_player')), findsNothing);
    expect(haptics, [tick]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a theme tap produces only one selection tick', (tester) async {
    final (_, _, haptics) = await _open(tester, library: true);
    await tester.tap(find.text('Light'));
    expect(haptics, [tick]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('one tick after playback advances and one after pause succeeds',
      (tester) async {
    final (player, audio, haptics) = await _open(tester);
    await tester.tap(hero);
    await tester.pump();
    expect(player.playing, isTrue);
    expect(haptics, isEmpty);
    player.tick(0);
    expect(haptics, isEmpty);
    player.tick(.05);
    player.tick(.1);
    await tester.pump();
    expect(haptics, [tick]);

    audio.pauseGate = Completer<void>();
    await tester.tap(hero);
    await tester.pump();
    expect(haptics, [tick]);
    audio.pauseGate!.complete();
    await tester.pumpAndSettle();
    expect(haptics, [tick, tick]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('right play button on the library card waits for real progress',
      (tester) async {
    final (player, _, haptics) = await _open(tester, library: true);
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('top_live_card_0001')),
      matching: find.byType(EpMorphingPlayPauseIcon),
    ));
    await tester.pumpAndSettle();
    expect(haptics, isEmpty);
    player.tick(.1);
    await tester.pump();
    expect(haptics, [tick]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failed play, external commands and replaced audio remain silent',
      (tester) async {
    final (player, audio, haptics) = await _open(tester);
    audio.playFailure = StateError('NotAllowed');
    await tester.tap(hero);
    await tester.pumpAndSettle();
    expect(player.waitingGesture, isTrue);
    audio.playFailure = null;
    await player.setPlaying(true);
    player.tick(.2);
    await player.setPlaying(false);
    await tester.pumpAndSettle();
    await tester.tap(hero);
    await tester.pump();
    await player.switchTrack('dg');
    player.tick(.5);
    await tester.pump();
    expect(haptics, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'drag and cancelled hold are silent, replay ticks once at completion',
      (tester) async {
    final (player, _, haptics) = await _open(tester);
    final drag = await tester.startGesture(tester.getCenter(hero));
    await drag.moveBy(const Offset(30, 0));
    await drag.up();
    await tester.pumpAndSettle();
    final cancel = await tester.startGesture(tester.getCenter(hero));
    await tester.pump(const Duration(milliseconds: 250));
    await cancel.up();
    await tester.pumpAndSettle();
    expect(player.playing, isFalse);
    expect(haptics, isEmpty);
    final hold = await tester.startGesture(tester.getCenter(hero));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 1000));
    expect(haptics, [tick]);
    await hold.up();
    await tester.pumpAndSettle();
    player.tick(.2);
    await tester.pump();
    expect(haptics, [tick]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

import 'dart:ui' show SemanticsAction;

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:englishpod_trancy/widgets/motion/player_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import 'tesla_contract_test.dart' show FakeAudio, make;

class _RecordingAudio extends FakeAudio {
  final seeks = <double>[];

  @override
  Future<void> seek(double p) {
    seeks.add(p);
    return super.seek(p);
  }
}

Future<(ContractPlayer, _RecordingAudio)> _open(WidgetTester t,
    {int count = 10,
    bool section = false,
    bool wide = false,
    int? dialogueStart}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = wide ? const Size(1256, 706) : const Size(390, 844);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final audio = _RecordingAudio();
  final player = make(
    factory: () => audio,
    read: (id) async => LessonDetail.fromJson({
      'LessonId': id,
      'title': 'Preview',
      'audio': {'pb': 'pb.mp3', 'dg': 'dg.mp3'},
      'tracks': {
        for (final track in ['pb', 'dg'])
          track: [
            if (section && track == 'pb')
              {'text': 'Dialogue', 'is_section': true},
            for (var i = 0; i < count; i++)
              {
                'text': 'Line $i',
                'start': 100 * i / count,
                'end': 100 * (i + .95) / count,
                'in_dialogue_block': section ||
                    (dialogueStart != null &&
                        i >= dialogueStart &&
                        i < dialogueStart + 8),
              },
          ]
      },
    }),
  );
  await t.pumpWidget(MaterialApp(
      home: ImmersivePlayerScreen(
    webPlayer: player,
    initialPreference: AppThemePreference.dark,
  )));
  await t.pump(const Duration(seconds: 3));
  await t.pumpAndSettle();
  await t.tap(find.text('START LISTENING').first);
  await t.pumpAndSettle();
  audio.seeks.clear();
  return (player, audio);
}

final _slider = find.byType(Slider);
final _list = find.byType(ScrollablePositionedList);
final _indicator = find.byType(EpSentenceIndicator);

Future<TestGesture> _holdCenter(WidgetTester t) async {
  final finger = await t.startGesture(t.getCenter(_slider));
  await t.pump(const Duration(milliseconds: 140));
  await t.pump();
  return finger;
}

void _expectActive(WidgetTester t, int index) {
  expect(t.widget<EpSentenceIndicator>(_indicator).key, ValueKey(index));
  expect(t.getRect(_list).contains(t.getCenter(_indicator)), isTrue);
}

void main() {
  testWidgets('drag previews time and animated focus while audio keeps playing',
      (t) async {
    final (player, audio) = await _open(t);
    await player.setPlaying(true);
    await t.pumpAndSettle();
    final line = find.text('Line 5', findRichText: true);
    final initial = t.getTopLeft(line).dy;
    final finger = await _holdCenter(t);
    expect(find.text('00:50 / 01:40'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 45));
    final middle = t.getTopLeft(line).dy;
    player.tick(11);
    await t.pumpAndSettle();
    expect(middle, inExclusiveRange(t.getTopLeft(line).dy, initial));
    _expectActive(t, 5);
    expect(find.text('00:50 / 01:40'), findsOneWidget);
    expect(player.position, 11);
    expect(audio.seeks, isEmpty);
    await finger.up();
    await t.pumpAndSettle();
    expect(audio.seeks, [closeTo(50, .01)]);
    expect(player.playing, isTrue);
    _expectActive(t, 5);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('rapid wide slider reversals follow only the latest paused cue',
      (t) async {
    final (player, audio) = await _open(t, count: 100, wide: true);
    await player.setPlaying(false);
    await t.pumpAndSettle();
    final finger = await _holdCenter(t);
    await t.pump();
    await t.pump();
    _expectActive(t, 50);
    final stagingY = t.getTopLeft(_indicator).dy;
    await t.pumpAndSettle();
    expect(t.getTopLeft(_indicator).dy, lessThan(stagingY - 10));
    for (final dx in [25.0, 45.0, -120.0, 90.0, -80.0]) {
      await finger.moveBy(Offset(dx, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpAndSettle();
    final target = t.widget<Slider>(_slider).value * 100;
    expect(target, lessThan(45));
    _expectActive(t, (target + .02).floor());
    expect(audio.seeks, isEmpty);
    expect(player.position, 0);
    await finger.up();
    await t.pumpAndSettle();
    expect(audio.seeks, [closeTo(target, .01)]);
    expect(player.playing, isFalse);
    _expectActive(t, player.activeIndex);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('cancel returns to the real cue without committing a seek',
      (t) async {
    final (player, audio) = await _open(t);
    final finger = await _holdCenter(t);
    await finger.moveBy(const Offset(22, 0));
    await t.pumpAndSettle();
    player.tick(20);
    await finger.cancel();
    await t.pumpAndSettle();
    expect(audio.seeks, isEmpty);
    expect(find.text('00:20 / 01:40'), findsOneWidget);
    _expectActive(t, 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('changing tracks invalidates a held preview', (t) async {
    final (player, audio) = await _open(t);
    final finger = await _holdCenter(t);
    await player.switchTrack('dg');
    await t.pumpAndSettle();
    audio.seeks.clear();
    await finger.moveBy(const Offset(24, 0));
    await finger.up();
    await t.pumpAndSettle();
    expect(audio.seeks, isEmpty);
    expect(find.text('00:00 / 01:40'), findsOneWidget);
    _expectActive(t, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'a quick tap into a closed scene commits once with reduced motion',
      (t) async {
    t.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        t.binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final (_, audio) = await _open(t, count: 80, section: true);
    await t.tap(find.text('Scene Transcript'));
    await t.pumpAndSettle();
    expect(find.text('Tap to expand'), findsOneWidget);
    await t.tap(_slider);
    await t.pumpAndSettle();
    _expectActive(t, 41);
    expect(audio.seeks, [closeTo(50, .01)]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('keyboard and accessibility adjustments each commit exactly once',
      (t) async {
    final (player, audio) = await _open(t, count: 100, wide: true);
    final focus = find.descendant(
        of: _slider, matching: find.byType(FocusableActionDetector));
    t.widget<FocusableActionDetector>(focus).focusNode!.requestFocus();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(audio.seeks, hasLength(1));
    expect(player.position, greaterThan(0));
    _expectActive(t, player.activeIndex);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(audio.seeks, hasLength(2));
    expect(player.position, closeTo(0, .001));
    _expectActive(t, 0);
    t.semantics.increase(find.semantics.byAction(SemanticsAction.increase));
    await t.pumpAndSettle();
    expect(audio.seeks, hasLength(3));
    expect(player.position, greaterThan(0));
    _expectActive(t, player.activeIndex);
    t.semantics.decrease(find.semantics.byAction(SemanticsAction.decrease));
    await t.pumpAndSettle();
    expect(audio.seeks, hasLength(4));
    expect(player.position, closeTo(0, .001));
    _expectActive(t, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('empty transcript still previews and commits the time',
      (t) async {
    final (_, audio) = await _open(t, count: 0);
    final finger = await _holdCenter(t);
    await t.pumpAndSettle();
    expect(find.text('00:50 / 01:40'), findsOneWidget);
    expect(_indicator, findsNothing);
    expect(audio.seeks, isEmpty);
    await finger.up();
    await t.pumpAndSettle();
    expect(audio.seeks, [closeTo(50, .01)]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('scrubbing into a collapsed scene reveals its actual target',
      (t) async {
    final (_, audio) = await _open(t, count: 80, section: true);
    await t.tap(find.text('Scene Transcript'));
    await t.pumpAndSettle();
    expect(find.text('Tap to expand'), findsOneWidget);
    final finger = await _holdCenter(t);
    await t.pumpAndSettle();
    _expectActive(t, 41);
    expect(audio.seeks, isEmpty);
    await finger.up();
    await t.pumpAndSettle();
    _expectActive(t, 41);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'a Dialogue above the list anchor stays under the finger while toggling',
      (t) async {
    final (player, audio) = await _open(t, count: 100, dialogueStart: 40);
    await player.setPlaying(false);
    await t.pumpAndSettle();
    // A backward scrub can leave the positioned list anchored farther down
    // the transcript than the visible header. Reproduce that layout directly.
    final list = t.widget<ScrollablePositionedList>(_list);
    list.itemScrollController!.jumpTo(index: 45, alignment: .84);
    await t.pumpAndSettle();
    final header = find.text('Scene Transcript');
    final y = t.getCenter(header).dy;
    expect(t.getRect(_list).contains(t.getCenter(header)), isTrue);
    final position = player.position;
    for (final state in ['Tap to expand', 'Scene Transcript']) {
      await t.tapAt(Offset(t.getCenter(_list).dx, y));
      await t.pump();
      final label = find.text(state);
      for (var frame = 0; frame < 16; frame++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getCenter(label).dy, closeTo(y, 1.0));
      }
      await t.pumpAndSettle();
      expect(t.getCenter(label).dy, closeTo(y, 1.0));
    }
    expect(audio.seeks, isEmpty);
    expect(player.position, position);
    await t.pumpWidget(const SizedBox());
  });

  for (final track in ['pb', 'dg']) {
    testWidgets('$track stage outer corners stay round throughout both motions',
        (t) async {
      final (player, _) = await _open(t, count: 3, section: true);
      if (track == 'dg') {
        await player.switchTrack('dg');
        await t.pumpAndSettle();
      }
      final stage = find.byWidgetPredicate((w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == AppPalette.dark.stageBoxBg);
      final lastBody = find
          .descendant(of: stage.last, matching: find.byType(AnimatedSize))
          .first;
      final bodyWidth = t.getSize(lastBody).width;
      expect(bodyWidth, greaterThan(0));
      double checkCorners() {
        expect(t.getSize(lastBody).width, closeTo(bodyWidth, .01));
        final boxes = t.widgetList<DecoratedBox>(stage);
        final first = boxes.first.decoration as BoxDecoration;
        final last = boxes.last.decoration as BoxDecoration;
        const radius = Radius.circular(20);
        final top = first.borderRadius!.resolve(TextDirection.ltr);
        final bottom = last.borderRadius!.resolve(TextDirection.ltr);
        expect(
            [top.topLeft, top.topRight, bottom.bottomLeft, bottom.bottomRight],
            everyElement(radius));
        expect(t.getSize(stage.last).height, greaterThanOrEqualTo(20));
        for (var i = 1; i < boxes.length; i++) {
          expect(t.getBottomLeft(stage.at(i - 1)).dy,
              closeTo(t.getTopLeft(stage.at(i)).dy, .01));
        }
        return t.getBottomLeft(stage.last).dy - t.getTopLeft(stage.first).dy;
      }

      final expanded = checkCorners();
      final subtitle = track == 'dg' ? 'Original Scene' : 'Scene Transcript';
      await t.tap(find.text(subtitle));
      await t.pump(); // Anchor the header before changing row heights.
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      final closing = checkCorners();
      await t.pumpAndSettle();
      final collapsed = checkCorners();
      expect(closing, inExclusiveRange(collapsed, expanded));
      await t.tap(find.text('Tap to expand'));
      await t.pump(); // Anchor the header before changing row heights.
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(checkCorners(), inExclusiveRange(collapsed, expanded));
      await t.pumpAndSettle();
      expect(checkCorners(), closeTo(expanded, .01));
      await t.pumpWidget(const SizedBox());
    });
  }
}

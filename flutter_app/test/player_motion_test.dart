import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/widgets/motion/player_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gesture_feedback_test.dart' show openPlayer;

void main() {
  testWidgets(
      'one playing indicator follows the active sentence and the pinned card',
      (tester) async {
    final player = await openPlayer(tester);
    final equalizer = find.byType(EpLiveEqualizer);
    final line = find.text('Sentence 0', findRichText: true);
    final before = tester.getRect(line);
    await player.setPlaying(true);
    await tester.pumpAndSettle();
    expect(equalizer, findsOneWidget);
    expect(tester.getRect(line), before);
    player.tick(10.1);
    await tester.pump();
    final bar = find.byType(EpSentenceIndicator);
    final scale = find.descendant(of: bar, matching: find.byType(Transform));
    expect(tester.widget<Transform>(scale).transform.entry(1, 1), lessThan(.5));
    await tester.pumpAndSettle();
    expect(tester.widget<Transform>(scale).transform.entry(1, 1), 1);
    expect(tester.getCenter(equalizer).dy,
        greaterThan(tester.getBottomLeft(line).dy));
    await tester.tap(find.text('Library').first);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('top_live_card_0001')),
            matching: equalizer),
        findsOneWidget);
    await player.setPlaying(false);
    await tester.pumpAndSettle();
    expect(equalizer, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'audio pulses repaint locally, settle on a stall and respect reduced motion',
      (tester) async {
    final pulse = ValueNotifier<int>(0);
    Widget bars({bool reduced = false}) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Center(
              child: EpLiveEqualizer(pulse: pulse, color: Colors.orange)),
        );
    await tester.pumpWidget(bars());
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    pulse.value++;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    await tester.pumpWidget(bars(reduced: true));
    await tester.pumpAndSettle();
    pulse.value++;
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    pulse.dispose();
  });

  testWidgets(
      'sentence and episode glyphs spring in the chosen direction and return',
      (tester) async {
    await openPlayer(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    for (final (icon, direction) in [
      (Icons.skip_next_rounded, 1),
      (Icons.skip_previous_rounded, -1),
      (Icons.fast_forward_rounded, 1),
      (Icons.fast_rewind_rounded, -1),
    ]) {
      final glyph = find.byIcon(icon);
      final start = tester.getCenter(glyph);
      await tester.tap(glyph);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(
          (tester.getCenter(glyph).dx - start.dx) * direction, greaterThan(2));
      await tester.pumpAndSettle();
      expect(tester.getCenter(glyph), start);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'speed options arrive in order, apply immediately and show the new check before closing',
      (tester) async {
    final player = await openPlayer(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speed 1.0x'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    final rows = find.byType(EpPlayerEntry);
    expect(rows, findsNWidgets(5));
    double opacityAt(int i) => tester
        .widget<Opacity>(
          find.descendant(of: rows.at(i), matching: find.byType(Opacity)).first,
        )
        .opacity;
    expect(opacityAt(0), greaterThan(opacityAt(4)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('0.9x · Slightly Slower'));
    await tester.pump();
    expect(player.rate, .9);
    final mark = find.descendant(
        of: rows.at(1), matching: find.byIcon(Icons.check_rounded));
    expect(mark, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 85));
    expect(tester.getRect(mark).height, greaterThan(20));
    await tester.pumpAndSettle();
    expect(find.text('Speed 0.9x'), findsOneWidget);
    expect(find.byType(EpSpeedOptions), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'expanded examples slide down in sequence without changing word position',
      (tester) async {
    await openPlayer(tester,
        read: (id) async => LessonDetail.fromJson({
              'lesson_id': id,
              'title': 'Test lesson',
              'audio': {'pb': 'pb.mp3', 'dg': 'dg.mp3'},
              'tracks': {
                'pb': [
                  for (var i = 0; i < 3; i++)
                    {
                      'id': i,
                      'text': 'Example $i',
                      'start': i * 10,
                      'end': i * 10 + 9
                    }
                ],
                'dg': []
              },
              'vocabulary': [
                {
                  'type': 'key',
                  'word': 'example',
                  'pos': 'n.',
                  'definition': 'A case'
                }
              ],
            }));
    await tester.tap(find.text('Vocab'));
    await tester.pumpAndSettle();
    final word = find.text('example');
    final position = tester.getCenter(word);
    await tester.tap(word);
    await tester.pump();
    final first = find.text('Example 0');
    final last = find.text('Example 2');
    final firstY = tester.getCenter(first).dy;
    final lastY = tester.getCenter(last).dy;
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getCenter(first).dy, greaterThan(firstY));
    expect(tester.getCenter(last).dy, lastY);
    await tester.pumpAndSettle();
    expect(tester.getCenter(last).dy, greaterThan(lastY));
    expect(tester.getCenter(word), position);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

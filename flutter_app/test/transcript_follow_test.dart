import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/transcript_navigation.dart';
import 'package:englishpod_trancy/widgets/motion/transcript_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'gesture_feedback_test.dart' show openPlayer;

void main() {
  Finder line(int index) =>
      find.text('Sentence $index', findRichText: true).first;
  double top(WidgetTester t, int i) => t.getTopLeft(line(i)).dy;
  Future<void> frame(WidgetTester t, int ms) =>
      t.pump(Duration(milliseconds: ms));

  testWidgets('a natural cue moves gradually and keeps text geometry',
      (t) async {
    final player = await openPlayer(t);
    final before = top(t, 3);
    final size = t.getSize(line(3));
    player.tick(30);
    await t.pump();
    await t.pump();
    await frame(t, 110);
    final early = top(t, 3);
    await frame(t, 145);
    final middle = top(t, 3);
    await frame(t, 320);
    final settled = top(t, 3);
    expect(before - settled, greaterThan(75));
    expect((before - early) / (before - settled), inExclusiveRange(.06, .43));
    expect((before - middle) / (before - settled), inExclusiveRange(.5, .92));
    expect(t.getSize(line(3)), size);
    expect(find.bySemanticsLabel('Manual transcript reading. Current sentence'),
        findsNothing);
    await t.pumpAndSettle();
    expect(top(t, 3), closeTo(settled, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('rapid reversal follows the latest cue from the current offset',
      (t) async {
    final player = await openPlayer(t);
    player.tick(40);
    await t.pump();
    await t.pump();
    await frame(t, 210);
    final moving = top(t, 2);
    player.tick(50);
    player.tick(20);
    await t.pump();
    expect(top(t, 2), closeTo(moving, 1));
    await t.pumpAndSettle();
    final dest = top(t, 2);
    expect(dest, greaterThan(moving));
    player.tick(30);
    await t.pumpAndSettle();
    expect(top(t, 3), closeTo(dest, 2));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'finger interrupts automatic travel and reading survives new ticks',
      (t) async {
    final player = await openPlayer(t);
    player.tick(30);
    await t.pump();
    await t.pump();
    await frame(t, 130);
    final gesture = await t.startGesture(const Offset(190, 460));
    await gesture.moveBy(const Offset(0, -90));
    await t.pump();
    final held = top(t, 4);
    player.tick(40);
    await t.pump();
    await frame(t, 650);
    expect(top(t, 4), closeTo(held, 1));
    await gesture.up();
    await t.pumpAndSettle();
    final stopped = top(t, 4);
    player.tick(50);
    await t.pumpAndSettle();
    expect(top(t, 4), closeTo(stopped, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('when docked the last visible lines highlight without a bounce',
      (t) async {
    final player = await openPlayer(t);
    player.tick(80);
    await t.pumpAndSettle();
    final y = top(t, 9);
    expect(
        y, lessThan(t.getBottomLeft(find.byType(ScrollablePositionedList)).dy));
    player.tick(90);
    await t.pump();
    await frame(t, 220);
    expect(top(t, 9), closeTo(y, 1));
    await t.pumpAndSettle();
    expect(top(t, 9), closeTo(y, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'tapping a distant visible sentence moves immediately but settles gently',
      (t) async {
    final player = await openPlayer(t);
    final y = top(t, 4);
    await t.tap(line(4));
    await t.pump();
    await t.pump();
    await frame(t, 110);
    final during = top(t, 4);
    expect(player.position, closeTo(40, .05));
    await frame(t, 300);
    final after = top(t, 4);
    expect(during, inExclusiveRange(after + 10, y - 10));
    await t.pumpAndSettle();
    expect(top(t, 4), closeTo(after, 1));
    await t.pumpWidget(const SizedBox());
  });

  test(
      'short replies respect the next early cue, playback rate and section skips',
      () {
    final lines = LessonDetail.fromJson({
      'LessonId': '0001',
      'tracks': {
        'pb': [
          {'text': 'Hello', 'start': 0, 'end': .35},
          {'text': 'Section', 'start': .37, 'end': .7, 'is_section': true},
          {'text': 'Next', 'start': 1, 'end': 1.2},
        ]
      }
    }).pbSegments;
    final next = nextTranscriptCue(lines, 0)!;
    expect(next, closeTo(.48, .001));
    expect(
        TranscriptMotion.travel(
                distance: .6, automatic: true, secondsUntilNext: next, speed: 2)
            .inMilliseconds,
        lessThan(240));
    expect(nextTranscriptCue(lines, 2), isNull);
    expect(
        TranscriptMotion.travel(distance: 1, automatic: false).inMilliseconds,
        400);
  });
}

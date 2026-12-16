import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/widgets/motion/library_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show make;

Future<void> library(WidgetTester tester, {bool reduced = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = make()
    ..lessons = List.generate(
        80,
        (i) => LessonSummary.fromJson({
              'lesson_id': (i + 1).toString().padLeft(4, '0'),
              'title': 'Lesson ${i + 1}',
            }));
  await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
    data:
        MediaQueryData(size: const Size(390, 844), disableAnimations: reduced),
    child: ImmersivePlayerScreen(
      webPlayer: player,
      initialPreference: AppThemePreference.dark,
    ),
  )));
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
}

void main() {
  final list = find.byKey(const ValueKey('course_list_view'));
  final card = find.byKey(const ValueKey('course_card_0001'));
  final reveals = find.byType(LibraryReveal);

  testWidgets('empty filter leads back to staggered visible rows only',
      (t) async {
    await library(t);
    await t.tap(find.text('Completed'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    expect(find.byIcon(Icons.task_alt_rounded), findsOneWidget);
    expect(t.widget<LibraryReveal>(reveals).animation.value,
        inExclusiveRange(0, 1));
    await t.pumpAndSettle();
    await t.tap(find.text('Browse all lessons'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 70));
    double opacity(int i) => t
        .widget<Opacity>(find
            .descendant(of: reveals.at(i), matching: find.byType(Opacity))
            .first)
        .opacity;
    expect(opacity(0), greaterThan(opacity(2)));
    final scroll = t.widget<ListView>(list).controller!;
    scroll.jumpTo(88 * 25);
    await t.pump();
    expect(opacity(0), 1);
    await t.pumpAndSettle();
    await t.tap(find.text('Completed'));
    await t.pumpAndSettle();
    await t.tap(find.text('All (80)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 64));
    expect(scroll.offset, closeTo(88 * 25, .1));
    expect(opacity(0), greaterThan(opacity(2)));
    await t.pumpAndSettle();
  });

  testWidgets('drag leaves no hold work; a genuine hold still retracts',
      (t) async {
    await library(t);
    final hold = find.descendant(
        of: list,
        matching:
            find.byKey(const ValueKey('card_slot_hold'), skipOffstage: false),
        skipOffstage: false);
    expect(hold, findsNothing);
    final drag = await t.startGesture(t.getCenter(card));
    await drag.moveBy(const Offset(0, -12));
    await t.pump(const Duration(milliseconds: 200));
    expect(hold, findsNothing);
    await drag.cancel();
    await t.pumpAndSettle();
    final finger = await t.startGesture(t.getCenter(card));
    await t.pump(const Duration(milliseconds: 190));
    await t.pump(const Duration(milliseconds: 320));
    expect(hold, findsNWidgets(2));
    await finger.cancel();
    await t.pumpAndSettle();
    expect(hold, findsNothing);
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets(
      'navigation ticks preserve both page widgets and rapid tab reversal',
      (t) async {
    await library(t);
    await t.tap(card);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final reading = find.byKey(const ValueKey('web_reading_area'));
    final before = t.widget(reading);
    final original = t.widget(list);
    await t.pump(const Duration(milliseconds: 40));
    expect(t.widget(list), same(original));
    expect(t.widget(reading), same(before));
    await t.pumpAndSettle();
    await t.tap(find.text('Vocab'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(find.text('Podcast'));
    await t.pumpAndSettle();
    expect(find.text('Sentence 2', findRichText: true), findsOneWidget);
    await t.tap(find.text('Library').first);
    await t.pumpAndSettle();
    expect(card, findsOneWidget);
  });

  testWidgets('reduced motion skips filter waves', (t) async {
    await library(t, reduced: true);
    await t.tap(find.text('Completed'));
    await t.pump();
    expect(t.widget<LibraryReveal>(reveals).animation.value, 1);
    await t.pumpAndSettle();
  });
}

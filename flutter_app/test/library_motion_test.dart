import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/widgets/motion/library_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show make;

Future<void> library(WidgetTester tester,
    {bool reduced = false, bool populated = false}) async {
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
  if (populated) {
    for (var i = 1; i <= 80; i++) {
      final row = player.record(i.toString().padLeft(4, '0'));
      row.completed = i.isEven;
      row.tracks['pb']!
        ..position = 10
        ..duration = 100;
    }
  }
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

  Finder layer(int index) =>
      find.byKey(PageStorageKey('library-filter-$index'));
  double opacity(WidgetTester tester, int index) => tester
      .widget<Opacity>(find
          .descendant(of: layer(index), matching: find.byType(Opacity))
          .first)
      .opacity;
  Offset shift(WidgetTester tester, int index) {
    final vector = tester
        .widget<Transform>(find
            .descendant(of: layer(index), matching: find.byType(Transform))
            .first)
        .transform
        .getTranslation();
    return Offset(vector.x, vector.y);
  }

  testWidgets(
      'returning to a deep offset only builds nearby rows and leaves '
      'the rest of the player untouched', (t) async {
    await library(t, populated: true);
    final top = find.byKey(const ValueKey('screen_library'));
    final librarySurface = t.widget(top);
    final controller = t.widget<ListView>(list).controller!;
    controller.jumpTo(88 * 65.0);
    await t.pumpAndSettle();
    final visible = find.byKey(const ValueKey('course_card_0067'));
    final before = t.getRect(visible);
    await t.tap(find.text('Completed'));
    await t.pumpAndSettle();
    final built = <Key>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final key = element.widget.key;
      if (!builtOnce &&
          key is ValueKey<String> &&
          key.value.startsWith('course_card_')) {
        built.add(key);
      }
    };
    try {
      await t.tap(find.text('All (80)'));
      await t.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(t.getRect(visible), before);
    expect(built, contains(const ValueKey('course_card_0067')));
    expect(built.length, lessThan(16));
    expect(t.widget(top), same(librarySurface));
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets('B moves only the viewport along the filter axis over 260 ms',
      (t) async {
    await library(t, populated: true);
    final title = find.text('EnglishPod').first;
    final top = t.getRect(title);
    await t.tap(find.text('In Progress'));
    await t.pump();
    expect(find.byType(LibraryFilterTransition), findsOneWidget);
    expect(shift(t, 1), const Offset(28, 0));
    expect(opacity(t, 1), 0);
    expect(shift(t, 0), Offset.zero);
    expect(t.widget<IgnorePointer>(layer(0)).ignoring, isTrue);
    await t.pump(const Duration(milliseconds: 55));
    expect(shift(t, 0).dx, closeTo(-11, .15));
    expect(shift(t, 0).dy, 0);
    expect(opacity(t, 0), closeTo(.5, .01));
    expect(opacity(t, 1), 0);
    await t.pump(const Duration(milliseconds: 24));
    expect(opacity(t, 1), inExclusiveRange(0, 1));
    expect(shift(t, 1).dx, inExclusiveRange(0, 28));
    expect(shift(t, 1).dy, 0);
    expect(t.getRect(title), top);
    final visibleList = t.widget(find.descendant(of: layer(1), matching: list));
    await t.pump(const Duration(milliseconds: 32));
    expect(layer(0), findsNothing);
    expect(t.widget(list), same(visibleList));
    await t.pump(const Duration(milliseconds: 149));
    expect(shift(t, 1), Offset.zero);
    expect(opacity(t, 1), 1);
    expect(t.getRect(title), top);
    await t.tap(find.text('All (80)'));
    await t.pump();
    expect(shift(t, 0), const Offset(-28, 0));
    await t.pump(const Duration(milliseconds: 55));
    expect(shift(t, 1).dx, closeTo(11, .15));
    await t.pumpAndSettle();
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets('interrupted layers continue from their painted positions',
      (t) async {
    await library(t, populated: true);
    for (final target in ['Completed', 'All (80)']) {
      await t.tap(find.text('In Progress'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 86));
      final x = shift(t, 1);
      final alpha = opacity(t, 1);
      final oldX = shift(t, 0);
      final oldAlpha = opacity(t, 0);
      await t.tap(find.text(target));
      await t.pump();
      expect(shift(t, 1), x);
      expect(opacity(t, 1), closeTo(alpha, .001));
      if (target == 'All (80)') {
        expect(shift(t, 0), oldX);
        expect(opacity(t, 0), closeTo(oldAlpha, .001));
      }
      await t.pumpAndSettle();
      await t.tap(find.text('All (80)'));
      await t.pumpAndSettle();
    }
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets('empty filter restores the scrolled viewport on the first frame',
      (t) async {
    await library(t);
    final scroll = t.widget<ListView>(list).controller!;
    scroll.jumpTo(88 * 25);
    await t.pump();
    await t.tap(find.text('Completed'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 75));
    expect(find.byIcon(Icons.task_alt_rounded), findsOneWidget);
    expect(opacity(t, 2), inExclusiveRange(0, 1));
    await t.pumpAndSettle();
    expect(scroll.hasClients, isFalse);
    await t.tap(find.text('Browse all lessons'));
    await t.pump();
    expect(scroll.offset, closeTo(88 * 25, .1));
    expect(shift(t, 0).dx, -28);
    await t.pumpAndSettle();
    expect(scroll.offset, closeTo(88 * 25, .1));
    expect(find.byType(ListView), findsOneWidget);
    expect(t.binding.transientCallbackCount, 0);
  });

  testWidgets('filters retain independent offsets and coalesce rapid reversals',
      (t) async {
    await library(t, populated: true);
    final labels = ['All (80)', 'In Progress', 'Completed'];
    final offsets = [1635.0, 419.0, 690.0];
    for (final i in [0, 1, 2]) {
      if (i != 0) {
        await t.tap(find.text(labels[i]));
        await t.pumpAndSettle();
      }
      final scroll = t.widget<ListView>(list).controller!;
      scroll.jumpTo(offsets[i]);
      await t.pump();
      expect(scroll.offset, closeTo(offsets[i], .1));
    }
    for (final i in [0, 1, 2]) {
      await t.tap(find.text(labels[i]));
      await t.pump();
      await t.pumpAndSettle();
      expect(
          t.widget<ListView>(list).controller!.offset, closeTo(offsets[i], .1));
    }
    for (final ms in [25, 80, 130]) {
      for (final i in [1, 2, 1, 0, 2, 0]) {
        await t.tap(find.text(labels[i]));
        await t.pump();
        await t.pump(Duration(milliseconds: ms));
        expect(list.evaluate().length, lessThanOrEqualTo(2));
        expect(t.takeException(), isNull);
      }
    }
    await t.pumpAndSettle();
    expect(list, findsOneWidget);
    expect(
        t.widget<ListView>(list).controller!.offset, closeTo(offsets[0], .1));
    await t.tap(find.text('All (80)'));
    await t.pump();
    expect(shift(t, 0), Offset.zero);
    await t.pumpAndSettle();
    expect(t.widget<ListView>(list).controller!.offset, 0);
    expect(t.binding.transientCallbackCount, 0);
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

  testWidgets('reduced motion skips both layers and leaves one active list',
      (t) async {
    await library(t, reduced: true);
    await t.tap(find.text('Completed'));
    await t.pump();
    expect(opacity(t, 2), 1);
    expect(shift(t, 2), Offset.zero);
    expect(layer(0), findsNothing);
    await t.pumpAndSettle();
  });
}

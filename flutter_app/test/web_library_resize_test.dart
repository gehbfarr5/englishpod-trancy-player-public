import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'library_motion_test.dart' show library;

void main() {
  const single = Size(699, 844);
  const doubleWidth = Size(700, 844);
  const compact = Size(1100, 519);
  final list = find.byKey(const ValueKey('course_list_view'));
  Finder course(int number) =>
      find.byKey(ValueKey('course_card_${number.toString().padLeft(4, '0')}'));

  Future<void> scroll(WidgetTester t, double offset) async {
    t.widget<ListView>(list).controller!.jumpTo(offset);
    await t.pumpAndSettle();
  }

  double inset(WidgetTester t, int number) =>
      t.getTopLeft(course(number)).dy - t.getTopLeft(list).dy;

  Future<void> resize(WidgetTester t, Size size, int number, double y) async {
    t.view.physicalSize = size;
    await t.pump();
    for (var frame = 0; frame < 6; frame++) {
      expect(course(number).hitTestable(), findsOneWidget,
          reason: '$size frame $frame lesson $number');
      expect(inset(t, number), closeTo(y, .5),
          reason: '$size frame $frame lesson $number');
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  for (final number in [11, 12]) {
    testWidgets('Web reflow preserves lesson $number and its row inset',
        (t) async {
      await library(t);
      t.view.physicalSize = single;
      await t.pumpAndSettle();
      await scroll(t, 88.0 * (number - 1) + 14);
      final y = inset(t, number);
      await resize(t, doubleWidth, number, y);
      await resize(t, single, number, y);
      await resize(t, doubleWidth, number, y);
      await resize(t, compact, number, y);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Web filters remember independent rows across layout changes',
      (t) async {
    await library(t, populated: true);
    await scroll(t, 880);
    final allY = inset(t, 11);
    await t.tap(find.text('Completed'));
    await t.pumpAndSettle();
    await scroll(t, 528);
    final doneY = inset(t, 14);
    await resize(t, doubleWidth, 14, doneY);
    await t.tap(find.text('All (80)'));
    await t.pumpAndSettle();
    expect(inset(t, 11), closeTo(allY, .5));
    await t.tap(find.text('Completed'));
    await t.pumpAndSettle();
    expect(inset(t, 14), closeTo(doneY, .5));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Web reflow clamps the last row on the first frame', (t) async {
    await library(t);
    final controller = t.widget<ListView>(list).controller!;
    t.view.physicalSize = doubleWidth;
    await t.pumpAndSettle();
    // The extent is estimated until the last row is laid out.
    await scroll(t, controller.position.maxScrollExtent);
    await scroll(t, controller.position.maxScrollExtent);
    expect(course(80).hitTestable(), findsOneWidget);
    for (final size in [single, doubleWidth]) {
      t.view.physicalSize = size;
      await t.pump();
      expect(course(80).hitTestable(), findsOneWidget);
      expect(
          controller.offset, closeTo(controller.position.maxScrollExtent, .5));
      final y = inset(t, 80);
      await t.pumpAndSettle();
      expect(inset(t, 80), closeTo(y, .5));
    }
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Web compact landscape keeps the first visible lesson',
      (t) async {
    await library(t);
    t.view.physicalSize = const Size(1100, 520);
    await t.pumpAndSettle();
    await scroll(t, 440);
    await resize(t, compact, 11, inset(t, 11));
    await t.pumpWidget(const SizedBox.shrink());
  });
}

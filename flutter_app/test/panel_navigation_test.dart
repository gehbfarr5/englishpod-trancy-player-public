import 'package:englishpod_trancy/widgets/motion/page_side_by_side.dart';
import 'package:englishpod_trancy/widgets/motion/panel_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gesture_feedback_test.dart' show openPlayer;

void main() {
  testWidgets('More and Speed share one panel and one barrier', (tester) async {
    final player = await openPlayer(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    final panel = find.byType(EpPanelReveal);
    final original = tester.element(panel);
    final more = find.text('Speed 1.0x');
    final speed = find.text('Playback Speed');
    for (final action in ['system', 'back', 'select', 'scrim']) {
      await tester.tap(more);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.element(panel), same(original));
      expect(find.byType(AnimatedModalBarrier), findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.byType(EpPageSideBySide)),
        findsOneWidget,
      );
      expect(more, findsOneWidget);
      expect(speed, findsOneWidget);
      await tester.pumpAndSettle();
      expect(more, findsNothing);
      if (action == 'system') {
        await tester.binding.handlePopRoute();
      } else if (action == 'back') {
        await tester.tap(find.byType(BackButton));
      } else if (action == 'select') {
        await tester.tap(find.text('1.0x · Normal Speed (Default)'));
      } else {
        await tester.tapAt(const Offset(16, 32));
      }
      await tester.pumpAndSettle();
      if (action == 'scrim') {
        expect(panel, findsNothing);
      } else {
        expect(tester.element(panel), same(original));
        expect(more, findsOneWidget);
        expect(speed, findsNothing);
      }
    }
    expect(player.rate, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

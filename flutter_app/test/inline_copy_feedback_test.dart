import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';

import 'sync_qr_render_test.dart' show tokens;

void main() {
  testWidgets(
      'M02 acknowledges clipboard only after success and preserves bounds',
      (tester) async {
    var pending = Completer<bool>();
    var calls = 0;
    Widget view(String payload, bool enabled) => MaterialApp(
            home: Scaffold(
                body: Center(
                    child: InlineCopyFeedback(
          payload: payload,
          enabled: enabled,
          tokens: tokens(false),
          onCopy: () {
            calls++;
            return pending.future;
          },
        ))));
    await tester.pumpWidget(view('K7M9-P2XR', true));
    final button = find.byType(InlineCopyFeedback);
    final bounds = tester.getRect(button);
    expect(bounds.size, const Size(108, 36));
    await tester.tap(button);
    await tester.pump();
    expect(find.byKey(const ValueKey('copy_check')), findsNothing);
    pending.complete(true);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('copy_check')), findsOneWidget);
    expect(tester.getRect(button), bounds);
    pending = Completer<bool>();
    await tester.tap(button);
    await tester.pump();
    expect(calls, 2);
    await tester.pumpWidget(view('NEW-CODE', false));
    pending.complete(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('copy_icon')), findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(calls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('M02 failed copy stays retryable', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: InlineCopyFeedback(
      payload: 'A',
      enabled: true,
      tokens: tokens(false),
      onCopy: () async => false,
    )))));
    await tester.tap(find.byType(InlineCopyFeedback));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Copy failed. Try again'), findsOneWidget);
    expect(find.byKey(const ValueKey('copy_check')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });
}

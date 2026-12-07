import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';

void main() {
  testWidgets('M02 acknowledges clipboard only after success and preserves bounds', (tester) async {
    var pending = Completer<bool>();
    var calls = 0;
    Widget view(String payload, bool enabled) => MaterialApp(home:Scaffold(body:Center(child:InlineCopyFeedback(
      payload:payload, enabled:enabled, surface:Colors.white,border:Colors.grey,accent:Colors.green,
      onCopy:(){calls++;return pending.future;},
    ))));
    await tester.pumpWidget(view('K7M9-P2XR',true));
    final button=find.byType(InlineCopyFeedback);
    final bounds=tester.getRect(button);
    await tester.tap(button); await tester.pump();
    expect(find.text('✓ Copied'),findsNothing);
    pending.complete(true);await tester.pump();await tester.pumpAndSettle();
    expect(find.text('✓ Copied'),findsOneWidget);
    expect(tester.getRect(button),bounds);
    pending=Completer<bool>();
    await tester.tap(button);await tester.pump();
    expect(calls,2);
    await tester.pumpWidget(view('NEW-CODE',false));
    pending.complete(true);await tester.pumpAndSettle();
    expect(find.text('Copy'),findsOneWidget);
    await tester.tap(button);await tester.pump();
    expect(calls,2);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('M02 failed copy stays retryable', (tester) async {
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Center(child:InlineCopyFeedback(
      payload:'A',enabled:true,surface:Colors.white,border:Colors.grey,accent:Colors.green,onCopy:()async=>false,
    )))));
    await tester.tap(find.byType(InlineCopyFeedback));await tester.pumpAndSettle();
    expect(find.text('Retry'),findsOneWidget);
    expect(find.text('✓ Copied'),findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

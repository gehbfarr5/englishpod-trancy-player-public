import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/widgets/motion/inline_action_feedback.dart';

void main() {
  testWidgets('M01 preserves the surface, coalesces taps, and interrupts success', (tester) async {
    var calls=0;
    var pending=Completer<bool>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: InlineActionFeedback(
      onAction:(){calls++;return pending.future;}, surface:Colors.white,border:Colors.grey,muted:Colors.grey,accent:Colors.green,
    )))));
    final action=find.byType(InkWell);
    final glyph=find.byKey(const ValueKey('inline_action_glyph'));
    final rect=tester.getRect(action);
    await tester.tap(action); await tester.pump(); await tester.pump(const Duration(milliseconds:100));
    await tester.tap(action); expect(calls,1);
    expect(tester.getRect(action),rect);
    pending.complete(true);
    await tester.pump(); await tester.pump(const Duration(milliseconds:75));
    final intermediate=(tester.widget<CustomPaint>(glyph).painter! as InlineSyncGlyphPainter).morph;
    expect(intermediate,greaterThan(0)); expect(intermediate,lessThan(1));
    await tester.pump(const Duration(milliseconds:155));
    expect((tester.widget<CustomPaint>(glyph).painter! as InlineSyncGlyphPainter).morph,1);
    pending=Completer<bool>();
    await tester.tap(action); await tester.pump(); expect(calls,2);
    pending.complete(false); await tester.pump(); await tester.pump(const Duration(milliseconds:220));
    expect((tester.widget<CustomPaint>(glyph).painter! as InlineSyncGlyphPainter).morph,0);
    expect(tester.getRect(action),rect);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('M01 reduced motion never rotates and closed view ignores late result', (tester) async {
    final pending=Completer<bool>();
    await tester.pumpWidget(MaterialApp(home: MediaQuery(data: const MediaQueryData(disableAnimations:true),
      child: Scaffold(body: InlineActionFeedback(onAction:()=>pending.future,
        surface:Colors.white,border:Colors.grey,muted:Colors.grey,accent:Colors.green)))));
    await tester.tap(find.byType(InkWell));
    await tester.pump(); await tester.pump(const Duration(milliseconds:400));
    final transforms=tester.widgetList<Transform>(find.descendant(of:find.byType(InlineActionFeedback),matching:find.byType(Transform)));
    for(final t in transforms) { expect(t.transform.isIdentity(),isTrue); }
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(true); await tester.pump();
    expect(tester.takeException(),isNull);
  });
}

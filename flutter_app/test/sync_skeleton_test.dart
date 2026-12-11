import 'package:englishpod_trancy/widgets/sync/sync_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('QR sheen pauses in background and respects reduced motion', (tester) async {
    Future<void> show(bool reduced) => tester.pumpWidget(MaterialApp(home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: const Center(child: SyncQrSkeleton(size: 180, color: Colors.grey, accent: Colors.green)))));
    await show(false);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.hasRunningAnimations, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(true);
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'loading highlight travels across the placeholder and respects reduced motion',
      (tester) async {
    Future<void> show({bool reduced = false}) => tester.pumpWidget(MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: const Center(
                child:
                    SyncSkeleton(width: 160, height: 160, color: Colors.grey)),
          ),
        ));
    BoxDecoration decoration() {
      final finder = find.descendant(
          of: find.byType(SyncSkeleton), matching: find.byType(Container));
      return tester.widget<Container>(finder).decoration! as BoxDecoration;
    }

    await show();
    final first = decoration().gradient! as LinearGradient;
    await tester.pump(const Duration(milliseconds: 350));
    final next = decoration().gradient! as LinearGradient;
    expect(
        (next.begin as Alignment).x, greaterThan((first.begin as Alignment).x));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final paused = decoration().gradient! as LinearGradient;
    await tester.pump(const Duration(seconds: 2));
    expect((decoration().gradient! as LinearGradient).begin, paused.begin);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(reduced: true);
    expect(decoration().gradient, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(decoration().gradient, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

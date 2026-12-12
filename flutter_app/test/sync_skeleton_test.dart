import 'dart:ui' as ui;

import 'package:englishpod_trancy/widgets/sync/sync_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('QR highlight sweeps from left to right', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: RepaintBoundary(
          key: boundaryKey,
          child: const SyncQrSkeleton(
              size: 180, color: Colors.grey, isDark: false),
        ),
      ),
    ));
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));

    Future<(int, int)> qrBrightness() async {
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final pixels =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int sample(int x) => pixels.getUint8((90 * image.width + x) * 4);
        final result = (sample(30), sample(150));
        image.dispose();
        return result;
      }))!;
    }

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 850));
    final (earlyLeft, earlyRight) = await qrBrightness();
    expect(earlyLeft, greaterThan(earlyRight));

    await tester.pump(const Duration(milliseconds: 100));
    final (lateLeft, lateRight) = await qrBrightness();
    expect(lateRight, greaterThan(lateLeft));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('QR shimmer pauses in background and respects reduced motion',
      (tester) async {
    Future<void> show(bool reduced) => tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: MediaQueryData.fromView(tester.view)
                .copyWith(disableAnimations: reduced),
            child: const Center(
                child: SyncQrSkeleton(
                    size: 180, color: Colors.grey, isDark: false)))));
    await show(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.hasRunningAnimations, isTrue);
    expect(tester.getSize(find.byType(SyncQrSkeleton)), const Size(180, 242));
    expect(tester.takeException(), isNull);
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

import 'dart:ui' as ui;

import 'package:englishpod_trancy/widgets/sync/sync_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_qr_render_test.dart' show tokens;

void main() {
  testWidgets(
      'one neutral highlight crosses the matrix, label and slots together',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final boundaryKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Center(
        child: RepaintBoundary(
          key: boundaryKey,
          child: SyncQrSkeleton(size: 180, tokens: tokens(false)),
        ),
      )),
    ));
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));

    // Compare the same pixels over time. The QR dots and the glyphs are
    // asymmetric, so comparing raw left/right brightness would be misleading.
    Future<List<int>> capture() async {
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final pixels =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        image.dispose();
        return pixels.buffer.asUint8List();
      }))!;
    }

    await tester.pump();
    final idle = await capture();
    await tester.pump(const Duration(milliseconds: 680));
    final left = await capture();
    await tester.pump(const Duration(milliseconds: 440));
    final right = await capture();
    for (final (start, end) in [(0, 180), (188, 206), (212, 242)]) {
      var onLeft = 0, onRight = 0;
      for (int y = start; y < end; ++y) {
        for (int x = 0; x < 180; ++x) {
          final i = (y * 180 + x) * 4;
          if (idle[i + 3] == 0) continue;
          final earlier = left[i] - idle[i];
          final later = right[i] - idle[i];
          if (x < 90 && earlier > later + 2) onLeft++;
          if (x >= 90 && later > earlier + 2) onRight++;
          // The fixture's accent is orange; a neutral sweep preserves grey.
          for (final frame in [left, right]) {
            if ((frame[i] - frame[i + 2]).abs() > 2) {
              fail('Unexpected tint at ($x,$y)');
            }
          }
        }
      }
      expect(onLeft, greaterThan(12), reason: 'rows $start..$end');
      expect(onRight, greaterThan(12), reason: 'rows $start..$end');
    }
    // The upper edge of the caption line remains transparent (no pill).
    expect(left[(187 * 180 + 90) * 4 + 3], 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('QR shimmer pauses in background and respects reduced motion',
      (tester) async {
    Future<void> show(bool reduced) => tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: MediaQueryData.fromView(tester.view)
                .copyWith(disableAnimations: reduced),
            child: Center(
                child: SyncQrSkeleton(size: 180, tokens: tokens(false))))));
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

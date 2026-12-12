import 'package:englishpod_trancy/widgets/motion/page_side_by_side.dart';
import 'package:englishpod_trancy/widgets/motion/panel_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('bottom panel travels 93.5 px with one opening and closing ease',
      (tester) async {
    const panelKey = ValueKey('panel');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showEpBottomPanel<void>(
              context: context,
              builder: (_) =>
                  const SizedBox(key: panelKey, height: 180, width: 300),
            ),
            child: const Text('Open panel'),
          ),
        ),
      ),
    ));

    final panel = find.byKey(panelKey);
    final viewportBottom =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    await tester.tap(find.text('Open panel'));
    await tester.pump();
    expect(tester.getBottomLeft(panel).dy, closeTo(viewportBottom + 93.5, .01));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
        tester.getBottomLeft(panel).dy,
        closeTo(
            viewportBottom + 93.5 * (1 - epRevealCurve.transform(.25)), .01));
    final element = tester.element(panel);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getBottomLeft(panel).dy, closeTo(viewportBottom, .01));
    expect(tester.element(panel), same(element));

    Navigator.of(element).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 87, microseconds: 500));
    expect(tester.getBottomLeft(panel).dy,
        closeTo(viewportBottom + 93.5 * epRevealCurve.transform(.25), .02));
    expect(tester.element(panel), same(element));
    await tester.pump(const Duration(milliseconds: 263));
    expect(panel, findsNothing);
  });

  testWidgets('subpages crossfade together and can reverse mid-transition',
      (tester) async {
    final page = ValueNotifier<int>(1);
    addTearDown(page.dispose);
    await tester.pumpWidget(MaterialApp(
      home: ValueListenableBuilder<int>(
        valueListenable: page,
        builder: (context, value, _) => Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: 300,
            height: 200,
            child: EpPageSideBySide(
              page: value,
              forward: value == 2,
              reducedMotion: false,
              child: Text('Page $value', textDirection: TextDirection.ltr),
            ),
          ),
        ),
      ),
    ));

    final firstPage = find.text('Page 1');
    final secondPage = find.text('Page 2');
    final origin = tester.getTopLeft(firstPage).dx;
    final firstElement = tester.element(firstPage);
    page.value = 2;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final elapsed = epRevealCurve.transform(.2);
    expect(tester.getTopLeft(firstPage).dx, closeTo(origin - 8 * elapsed, .01));
    expect(tester.getTopLeft(secondPage).dx,
        closeTo(origin + 8 * (1 - elapsed), .01));

    page.value = 1;
    await tester.pump();
    expect(tester.getTopLeft(firstPage).dx, closeTo(origin - 8 * elapsed, .01));
    expect(tester.element(firstPage), same(firstElement));
    // Reverse only the distance travelled (.674 * 250ms), not a fresh 250ms.
    await tester.pump(const Duration(milliseconds: 171));
    expect(secondPage, findsNothing);
    expect(tester.getTopLeft(firstPage).dx, closeTo(origin, .01));
    expect(tester.element(firstPage), same(firstElement));
  });

  testWidgets('the panel and dimmer reverse from the rendered CSS frame',
      (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Center(
          child: TextButton(
        onPressed: () => showEpBottomPanel<void>(
          context: context,
          builder: (_) => const SizedBox(width: 300, height: 180),
        ),
        child: const Text('Open'),
      ));
    })));
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final frame = find.byType(EpRevealFrame);
    final quarter = tester.widget<EpRevealFrame>(frame);
    // Cubic Bézier (.22,1,.36,1), sampled independently at elapsed = .25.
    expect(quarter.opacity, closeTo(.764865, .003));
    expect(quarter.offset.dy, closeTo(21.985, .3));
    expect(quarter.blur, closeTo(.47027, .006));
    final barrier =
        tester.widget<AnimatedModalBarrier>(find.byType(AnimatedModalBarrier));
    expect(barrier.color.value!.a / const Color(0x80000000).a,
        closeTo(quarter.opacity, .01));
    Navigator.of(tester.element(frame)).pop();
    await tester.pump();
    expect(tester.widget<EpRevealFrame>(frame).offset, quarter.offset);
    // 350ms * .764865 = 268ms. At 134ms we are halfway through the reversal.
    await tester.pump(const Duration(milliseconds: 134));
    expect(tester.widget<EpRevealFrame>(frame).opacity, closeTo(.0295, .002));
    await tester.pump(const Duration(milliseconds: 137));
    await tester.pump();
    expect(frame, findsNothing);
  });

  testWidgets(
      'changing page height keeps the departing page laid out, in both directions',
      (tester) async {
    final page = ValueNotifier<bool>(false);
    addTearDown(page.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
          width: 350,
          child: ValueListenableBuilder<bool>(
            valueListenable: page,
            builder: (context, tall, _) => EpPageSideBySide(
              page: tall,
              forward: tall,
              reducedMotion: false,
              child: SizedBox(
                key: ValueKey(tall ? 'tall' : 'short'),
                width: 350,
                height: tall ? 490 : 165,
              ),
            ),
          )),
    )));
    final short = find.byKey(const ValueKey('short'));
    final tall = find.byKey(const ValueKey('tall'));
    final pages = find.byType(EpPageSideBySide);
    final bottom = tester.getBottomLeft(pages).dy;
    for (final next in [true, false]) {
      page.value = next;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getSize(tall).height, 490);
      expect(tester.getSize(short).height, 165);
      expect(tester.getSize(pages).height, inExclusiveRange(165, 490));
      expect(tester.getBottomLeft(pages).dy, bottom);
      final frames =
          tester.widgetList<EpRevealFrame>(find.byType(EpRevealFrame)).toList();
      expect(frames, hasLength(2));
      final visible = frames[next ? 1 : 0];
      final hidden = frames[next ? 0 : 1];
      expect(visible.opacity, closeTo(.674, .003));
      expect(visible.blur, closeTo(.978, .01));
      expect(visible.offset.dx, closeTo(next ? 2.608 : -2.608, .03));
      expect(hidden.offset.dx, closeTo(next ? -5.392 : 5.392, .03));
      expect(hidden.opacity + visible.opacity, closeTo(1, .001));
      await tester.pump(const Duration(milliseconds: 201));
      expect(next ? short : tall, findsNothing);
    }
  });

  testWidgets(
      'reduced motion opens, switches and closes without a moving frame',
      (tester) async {
    final page = ValueNotifier<bool>(false);
    addTearDown(page.dispose);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Builder(
          builder: (context) => Center(
                  child: TextButton(
                onPressed: () => showEpBottomPanel<void>(
                  context: context,
                  builder: (context) => ValueListenableBuilder<bool>(
                    valueListenable: page,
                    builder: (context, second, _) => EpPageSideBySide(
                      page: second,
                      forward: second,
                      reducedMotion: MediaQuery.disableAnimationsOf(context),
                      child: Text(second ? 'second' : 'first'),
                    ),
                  ),
                ),
                child: const Text('Open'),
              ))),
    ));
    await tester.tap(find.text('Open'));
    await tester.pump();
    expect(find.text('first'), findsOneWidget);
    page.value = true;
    await tester.pump();
    expect(find.text('first'), findsNothing);
    for (final f
        in tester.widgetList<EpRevealFrame>(find.byType(EpRevealFrame))) {
      expect(f.offset, Offset.zero);
      expect(f.opacity, 1);
      expect(f.blur, 0);
    }
    Navigator.of(tester.element(find.text('second'))).pop();
    await tester.pump();
    expect(find.text('second'), findsNothing);
  });
}

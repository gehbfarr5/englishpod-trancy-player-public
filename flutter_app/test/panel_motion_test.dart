import 'package:englishpod_trancy/widgets/motion/page_side_by_side.dart';
import 'package:englishpod_trancy/widgets/motion/panel_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'bottom sheet slides by its own height, with separate opening and closing curves',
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
    expect(tester.getTopLeft(panel).dy, closeTo(viewportBottom, .01));
    expect(find.byType(EpRevealFrame), findsNothing);
    await tester.pump(const Duration(milliseconds: 85));
    expect(tester.getBottomLeft(panel).dy,
        closeTo(viewportBottom + 180 * (1 - .56432), .35));
    final element = tester.element(panel);
    await tester.pump(const Duration(milliseconds: 255));
    expect(tester.getBottomLeft(panel).dy, closeTo(viewportBottom, .01));
    expect(tester.element(panel), same(element));

    Navigator.of(element).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getBottomLeft(panel).dy,
        closeTo(viewportBottom + 180 * .21470, .35));
    expect(tester.element(panel), same(element));
    await tester.pump(const Duration(milliseconds: 121));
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

  const panel = ValueKey('drag-surface');

  Future<void> openPanel(WidgetTester tester, {Widget? content}) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Center(
        child: TextButton(
          onPressed: () => showEpBottomPanel<void>(
            context: context,
            builder: (_) => SizedBox(
              key: panel,
              width: 300,
              height: 300,
              child: content ?? const ColoredBox(color: Colors.white),
            ),
          ),
          child: const Text('Open'),
        ),
      );
    })));
    await tester.tap(find.text('Open'));
    await tester.pump();
  }

  double shade(WidgetTester tester) =>
      tester
          .widget<AnimatedModalBarrier>(find.byType(AnimatedModalBarrier))
          .color
          .value!
          .a /
      const Color(0x80000000).a;

  testWidgets(
      'reversing early keeps the sheet and dimmer at the rendered fraction',
      (tester) async {
    await openPanel(tester);
    final surface = find.byKey(panel);
    await tester.pump(const Duration(milliseconds: 85));
    final before = tester.getTopLeft(surface);
    expect(shade(tester), closeTo(.56432, .003));
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    expect(tester.getTopLeft(surface), before);
    // A quarter of the opening time gives 56.43% travel and a 163ms reverse.
    await tester.pump(const Duration(milliseconds: 81));
    final fraction =
        (tester.view.physicalSize.height / tester.view.devicePixelRatio -
                tester.getTopLeft(surface).dy) /
            300;
    expect(fraction, closeTo(.443, .006));
    expect(shade(tester), closeTo(fraction, .003));
    await tester.pump(const Duration(milliseconds: 85));
    await tester.pump();
    expect(surface, findsNothing);
  });

  testWidgets(
      'a short drag controls the scrim and returns in 235ms without rebuilding content',
      (tester) async {
    var builds = 0;
    await openPanel(tester, content: Builder(builder: (_) {
      builds++;
      return const ColoredBox(color: Colors.white);
    }));
    await tester.pumpAndSettle();
    final surface = find.byKey(panel);
    final start = tester.getTopLeft(surface);
    final before = builds;
    final drag = await tester.startGesture(tester.getCenter(surface));
    await drag.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(shade(tester), closeTo(.90, .003));
    await drag.moveBy(const Offset(0, 45));
    await tester.pump();
    expect(tester.getTopLeft(surface).dy, closeTo(start.dy + 75, .01));
    expect(shade(tester), closeTo(.75, .003));
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 117));
    expect(tester.getTopLeft(surface).dy - start.dy, closeTo(9, .5));
    await tester.pump(const Duration(milliseconds: 118));
    expect(tester.getTopLeft(surface), start);
    expect(shade(tester), 1);
    expect(builds, before);
  });

  testWidgets(
      'a cancelled pull restores the sheet, a short fast flick dismisses',
      (tester) async {
    await openPanel(tester);
    await tester.pumpAndSettle();
    final surface = find.byKey(panel);
    final start = tester.getTopLeft(surface);
    final drag = await tester.startGesture(tester.getCenter(surface));
    await drag.moveBy(const Offset(0, 180));
    await tester.pump();
    expect(shade(tester), closeTo(.4, .003));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface), start);
    await tester.fling(surface, const Offset(0, 60), 1200);
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  testWidgets('reversing a deep pull upward cancels the dismissal',
      (tester) async {
    await openPanel(tester);
    await tester.pumpAndSettle();
    final surface = find.byKey(panel);
    final start = tester.getTopLeft(surface);
    final drag = await tester.startGesture(start + const Offset(150, 40));
    await drag.moveBy(const Offset(0, 190),
        timeStamp: const Duration(milliseconds: 150));
    for (var i = 1; i <= 3; i++) {
      await drag.moveBy(const Offset(0, -20),
          timeStamp: Duration(milliseconds: 150 + 20 * i));
    }
    await tester.pump();
    expect(tester.getTopLeft(surface).dy, closeTo(start.dy + 130, .01));
    await drag.up(timeStamp: const Duration(milliseconds: 210));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface), start);
    expect(shade(tester), 1);
  });

  testWidgets(
      'a scroll gesture keeps ownership through the top edge, including on a compact sheet',
      (tester) async {
    final scroll = ScrollController(initialScrollOffset: 60);
    addTearDown(scroll.dispose);
    await openPanel(tester,
        content: SingleChildScrollView(
          controller: scroll,
          physics: const ClampingScrollPhysics(),
          child: const EpPanelScrollContent(
              child: SizedBox(width: 300, height: 650)),
        ));
    await tester.pumpAndSettle();
    final surface = find.byKey(panel);
    await tester.drag(surface, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    expect(shade(tester), 1);
    await tester.drag(surface, const Offset(0, 89));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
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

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
    await tester.pump(const Duration(milliseconds: 251));
    expect(secondPage, findsNothing);
    expect(tester.getTopLeft(firstPage).dx, closeTo(origin, .01));
    expect(tester.element(firstPage), same(firstElement));
  });
}

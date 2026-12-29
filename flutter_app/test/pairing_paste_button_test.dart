import 'package:englishpod_trancy/widgets/motion/clipboard_morph_icon.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import 'package:englishpod_trancy/widgets/sync/pairing_paste_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_qr_render_test.dart' show tokens;

Finder part(String value) => find.byKey(ValueKey(value));
Finder letters(String label) =>
    find.descendant(of: part(label), matching: find.byType(Opacity));

List<double> sample(WidgetTester tester, String key, String label) {
  final icon = part(key);
  final opacity = tester.widget<Opacity>(
      find.ancestor(of: icon, matching: find.byType(Opacity)).first);
  final transform = tester.widget<Transform>(
      find.ancestor(of: icon, matching: find.byType(Transform)).first);
  return [
    opacity.opacity,
    ...transform.transform.storage,
    for (final letter in tester.widgetList<Opacity>(letters(label))) ...[
      letter.opacity,
      ...(letter.child! as Transform).transform.storage,
    ],
  ];
}

void main() {
  for (final native in [false, true]) {
    for (final reduced in [false, true]) {
      testWidgets(
          'Paste reverses its check and every letter, native=$native reduced=$reduced',
          (tester) async {
        final anchor = native ? GlobalKey() : null;
        var taps = 0;
        Widget build(bool confirmed) => MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(
                  disableAnimations: reduced,
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: Center(
                    child: PairingPasteButton(
                  tokens: tokens(!reduced),
                  nativeAnchor: anchor,
                  confirmed: confirmed,
                  onPaste: () => taps++,
                )),
              ),
            );
        final button = find.byType(PairingPasteButton);
        final glyph = find.byType(ClipboardMorphIcon);
        await tester.pumpWidget(build(false));
        final frame = tester.getRect(button);
        expect(frame.size, const Size(108, 36));
        void checkIdle() {
          expect(tester.getRect(button), frame);
          expect(part('Paste'), findsOneWidget);
          expect(part('Pasted'), findsNothing);
          expect(part('paste_check'), findsNothing);
          if (native) {
            expect(glyph, findsNothing);
            expect(tester.getRect(find.byKey(anchor!)), frame);
          } else {
            expect(tester.widget<ClipboardMorphIcon>(glyph).paste, isTrue);
            expect(tester.widget<ClipboardMorphIcon>(glyph).progress, 0);
          }
        }

        checkIdle();
        await tester.tapAt(frame.centerLeft + const Offset(30, 0));
        await tester.pump();
        expect(taps, native ? 0 : 1);
        await tester.pumpWidget(build(true));
        if (native) {
          expect(find.byKey(anchor!), reduced ? findsNothing : findsOneWidget);
          expect(part('paste_check'), reduced ? findsOneWidget : findsNothing);
        }
        List<double>? halfway;
        if (!reduced) {
          await tester.pump(const Duration(milliseconds: 190));
          expect(tester.getRect(button), frame);
          expect(part('Paste'), findsOneWidget);
          expect(part('Pasted'), findsOneWidget);
          expect(letters('Pasted'), findsNWidgets(6));
          halfway = sample(tester, 'paste_check', 'Pasted');
          expect(halfway.first, closeTo(.5, .001));
          expect(halfway[1 + 13], isNot(0));
          expect(halfway[1 + 6], isNot(0));
          expect(halfway[17], lessThan(halfway.first));
          expect(halfway[17], greaterThan(halfway[17 * 6]));
          if (native) {
            expect(find.byKey(anchor!), findsNothing);
            expect(part('paste_icon'), findsNothing);
            expect(glyph, findsOneWidget);
          }
          await tester.pump(const Duration(milliseconds: 190));
        }
        expect(part('Paste'), findsNothing);
        expect(part('Pasted'), findsOneWidget);
        expect(tester.widget<ClipboardMorphIcon>(glyph).progress, 1);
        expect(tester.getSize(glyph), const Size.square(18));
        expect(tester.getCenter(glyph).dx - frame.left, closeTo(30, .1));

        await tester.pumpWidget(build(false));
        if (!reduced) {
          await tester.pump(const Duration(milliseconds: 190));
          expect(sample(tester, 'paste_check', 'Pasted'), halfway);
          if (native) expect(find.byKey(anchor!), findsNothing);
          await tester.pump(const Duration(milliseconds: 190));
        }
        checkIdle();
      });
    }
  }

  for (final scale in [1.0, 1.8]) {
    testWidgets(
        'Copy and Paste keep matching optical slots and motion at scale $scale',
        (tester) async {
      final paste = ValueNotifier(false);
      addTearDown(paste.dispose);
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            InlineCopyFeedback(
                payload: 'local',
                enabled: true,
                tokens: tokens(false),
                onCopy: () async => true),
            ValueListenableBuilder<bool>(
                valueListenable: paste,
                builder: (context, confirmed, _) => PairingPasteButton(
                    tokens: tokens(false),
                    confirmed: confirmed,
                    onPaste: () => paste.value = true)),
          ])),
        ),
      ));
      final copyButton = find.byType(InlineCopyFeedback);
      final pasteButton = find.byType(PairingPasteButton);
      for (final button in [copyButton, pasteButton]) {
        expect(tester.getSize(button), const Size(108, 36));
      }
      double letterScale(String label) {
        final letter =
            find.descendant(of: part(label), matching: find.byType(Text)).first;
        final text = tester.widget<Text>(letter);
        expect(text.style!.fontSize, 13);
        expect(text.style!.fontWeight, FontWeight.w600);
        final fitted =
            find.ancestor(of: letter, matching: find.byType(FittedBox)).first;
        return tester
            .renderObject<RenderBox>(letter)
            .getTransformTo(tester.renderObject(fitted))
            .storage[0];
      }

      final size = letterScale('Copy');
      expect(letterScale('Paste'), closeTo(size, .001));
      await tester.tap(copyButton);
      await tester.tap(pasteButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 95));
      final initial = sample(tester, 'copy_check', 'Copied');
      expect(initial.first, closeTo(.25, .001));
      final sameFrame = orderedEquals(initial.map((v) => closeTo(v, 1e-10)));
      expect(sample(tester, 'paste_check', 'Pasted'), sameFrame);
      await tester.pump(const Duration(milliseconds: 285));
      expect(letterScale('Copied'), closeTo(size, .001));
      expect(letterScale('Pasted'), closeTo(size, .001));
      await tester.pump(const Duration(milliseconds: 1220));
      paste.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 285));
      expect(sample(tester, 'copy_check', 'Copied'), sameFrame);
      expect(sample(tester, 'paste_check', 'Pasted'), sameFrame);

      // A second successful operation resumes from this frame without a snap.
      await tester.tap(copyButton);
      await tester.tap(pasteButton);
      await tester.pump();
      expect(sample(tester, 'copy_check', 'Copied'), sameFrame);
      expect(sample(tester, 'paste_check', 'Pasted'), sameFrame);
      await tester.pump(const Duration(milliseconds: 285));
      expect(part('Copy'), findsNothing);
      expect(part('Paste'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

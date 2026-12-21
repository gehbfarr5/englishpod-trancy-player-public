import 'package:englishpod_trancy/widgets/motion/clipboard_morph_icon.dart';
import 'package:englishpod_trancy/widgets/sync/pairing_paste_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_qr_render_test.dart' show tokens;

void main() {
  for (final native in [false, true]) {
    for (final reduced in [false, true]) {
      testWidgets(
          'Paste keeps one icon and fixed bounds, '
          'native=$native reduced=$reduced', (tester) async {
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
                  ),
                ),
              ),
            );
        final button = find.byType(PairingPasteButton);
        final glyph = find.byType(ClipboardMorphIcon);
        double progress() => tester.widget<ClipboardMorphIcon>(glyph).progress;
        await tester.pumpWidget(build(false));
        final frame = tester.getRect(button);
        final iconBounds = tester.getRect(glyph);
        final icon = tester.element(glyph);
        void checkLayout() {
          expect(tester.getRect(button), frame);
          expect(tester.getRect(glyph), iconBounds);
          expect(tester.element(glyph), same(icon));
          if (anchor != null) {
            expect(tester.getRect(find.byKey(anchor)), frame);
          }
        }

        expect(frame.size, const Size(108, 36));
        expect(iconBounds.size, const Size.square(18));
        expect(iconBounds.right - frame.left, lessThan(44));
        expect(tester.widget<ClipboardMorphIcon>(glyph).paste, isTrue);
        expect(progress(), 0);
        expect(find.text('Paste'), findsOneWidget);
        checkLayout();
        await tester.tapAt(iconBounds.center);
        await tester.pump();
        expect(taps, native ? 0 : 1);

        for (final confirmed in [true, false]) {
          await tester.pumpWidget(build(confirmed));
          final end = confirmed ? 1.0 : 0.0;
          if (reduced) expect(progress(), end);
          await tester.pump(const Duration(milliseconds: 190));
          expect(progress(), reduced ? end : closeTo(.5, .01));
          checkLayout();
          await tester.pump(const Duration(milliseconds: 200));
          expect(progress(), end);
          // AnimatedSwitcher disposes its outgoing text after the final frame.
          await tester.pump(const Duration(milliseconds: 16));
          expect(
              find.text('Pasted'), confirmed ? findsOneWidget : findsNothing);
          checkLayout();
        }
      });
    }
  }
}

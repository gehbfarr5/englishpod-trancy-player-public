import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/widgets/optical_capsule.dart';
import 'package:englishpod_trancy/widgets/player_transport_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show make;

void main() {
  testWidgets(
    'Play and Pause use the iOS text face and center the painted icon only on iOS',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      // Leave room for the mock player's scrubber at Ahem's full-em widths.
      // The shared hero itself has a fixed width of 160 in this harness.
      tester.view.physicalSize = const Size(480, 874);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final player = make();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(
          fontFamily: '.SF Pro Display',
          fontFamilyFallback: const ['EpCjkFallback'],
        ),
        home: ImmersivePlayerScreen(
          webPlayer: player,
          initialPreference: AppThemePreference.dark,
        ),
      ));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.text('START LISTENING').first);
      await tester.pumpAndSettle();

      final ios = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
      final hero = find.byKey(const ValueKey('web_audio_hero'));
      final icon = find.descendant(
        of: hero,
        matching: find.byType(EpMorphingPlayPauseIcon),
      );
      for (final playing in [false, true, false]) {
        await player.setPlaying(playing);
        await tester.pumpAndSettle();
        final label = find.descendant(
          of: hero,
          matching: find.text(playing ? 'Pause' : 'Play'),
        );
        final text = tester.widget<Text>(label);
        expect(text.textHeightBehavior, kOpticalCapsuleTextHeightBehavior);
        final rich = tester.widget<RichText>(
          find.descendant(of: label, matching: find.byType(RichText)),
        );
        final style = rich.text.style!;
        expect(
            style.fontFamily, ios ? 'CupertinoSystemText' : '.SF Pro Display');
        expect(style.fontFamilyFallback, ios ? isEmpty : ['EpCjkFallback']);
        expect(style.fontWeight, FontWeight.w800);

        final glyph = tester.getRect(icon);
        final word = tester.getRect(label);
        final center = tester.getCenter(hero);
        // The icon path spans x=11..26 of a 36-unit viewBox.
        final left = glyph.left + (ios ? glyph.width * 11 / 36 : 0);
        expect((left + word.right) / 2, closeTo(center.dx, 1));
        expect(word.left - glyph.right, closeTo(ios ? 0 : 8, .1));
        expect(word.center.dy, closeTo(center.dy, 1));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );
}

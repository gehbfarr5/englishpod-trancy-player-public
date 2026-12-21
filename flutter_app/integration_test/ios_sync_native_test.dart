import 'package:englishpod_trancy/main.dart' as app;
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_platform.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Run on the QA simulator with a local ep-syncd and
/// --dart-define=EP_SYNC_API_BASE=http://127.0.0.1:18787/api/sync/v1.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const base = String.fromEnvironment('EP_SYNC_API_BASE');
  testWidgets(
      'native app preserves own invitation through Paste and repeated Connect',
      (tester) async {
    expect(resolveDefaultSyncBaseUrl(),
        matches(RegExp(r'^http://127\.0\.0\.1:[0-9]+/api/sync/v1$')));
    // Use real iOS preferences while keeping the normal application keys intact.
    SharedPreferences.setPrefix('ep_pairing_simulator.');
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    addTearDown(() async {
      await prefs.clear();
    });
    await app.main();

    Finder key(String name) => find.byKey(ValueKey(name));
    Future<void> until(String step, bool Function() matches) async {
      for (int i = 0; i < 120; ++i) {
        await tester.pump(const Duration(milliseconds: 100));
        if (matches()) return;
      }
      fail('Timed out waiting for $step');
    }

    Future<void> tap(String name) async {
      final target = key(name).hitTestable();
      await until(name, () => target.evaluate().length == 1);
      await tester.tap(target);
      for (var i = 0; i < 7; ++i) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    final title = find.text('EnglishPod').hitTestable();
    await until(
        'interactive library title', () => title.evaluate().length == 1);
    await tester.longPress(title);
    final version =
        find.textContaining(RegExp(r'^EnglishPod \d+\.\d+\.\d+ \(\d+\)$'));
    await until('iOS bundle version', () => version.evaluate().length == 1);
    debugPrint('Simulator bundle ${tester.widget<Text>(version).data}');
    await until('version notice dismissal', () => version.evaluate().isEmpty);
    await tap('top_right_progress_sync_pill');
    await tap('sync_generate_code_btn');
    final copy = key('sync_copy_code_btn');
    final paste = key('sync_paste_code_btn');
    await until(
        'verified Copy',
        () =>
            copy.evaluate().length == 1 &&
            tester.widget<InlineCopyFeedback>(copy).enabled);
    final capsuleSize = tester.getSize(copy);
    expect(capsuleSize, const Size(108, 36));
    Future<void> cycle(Finder control, String idle, String done) async {
      final action = idle.toLowerCase();
      final icon = key('${action}_icon');
      final check = key('${action}_check');
      final frame = tester.getRect(control);
      expect(frame.size, capsuleSize);
      void verify(Finder glyph, String label) {
        expect(tester.getRect(control), frame);
        expect(tester.getSize(glyph), const Size.square(18));
        expect(tester.getCenter(glyph).dx - frame.left, closeTo(30, .1));
        final text =
            find.descendant(of: key(label), matching: find.byType(Text));
        expect(text, findsNWidgets(label.length));
        final chars = tester.widgetList<Text>(text);
        expect(chars.map((w) => w.data).join(), label);
        for (final ch in chars) {
          expect(ch.style?.fontSize, 13);
          expect(ch.style?.fontWeight, FontWeight.w600);
        }
      }

      // A final check alone misses a frozen glyph. Sample the same 3D
      // transition in both directions, including the label's stagger.
      Future<void> moving(String direction) async {
        for (int i = 0; i < 150; i++) {
          await tester.pump(const Duration(milliseconds: 24));
          if (check.evaluate().isEmpty) continue;
          final fade =
              find.ancestor(of: check, matching: find.byType(Opacity)).first;
          final alpha = tester.widget<Opacity>(fade).opacity;
          if (alpha < .1 || alpha > .9) continue;
          final motion =
              find.ancestor(of: check, matching: find.byType(Transform)).first;
          final matrix = tester.widget<Transform>(motion).transform;
          expect(matrix.storage[6].abs(), greaterThan(0));
          expect(matrix.storage[13].abs(), greaterThan(0));
          final letters =
              find.descendant(of: key(done), matching: find.byType(Opacity));
          expect(tester.widget<Opacity>(letters.first).opacity,
              greaterThan(tester.widget<Opacity>(letters.last).opacity));
          debugPrint('CLIP $idle $direction alpha=${alpha.toStringAsFixed(2)}');
          return;
        }
        fail('$idle missing $direction motion');
      }

      verify(icon, idle);
      debugPrint('CLIP $idle idle');
      await tester.tap(control.hitTestable());
      await moving('in');
      await tester.pump(const Duration(milliseconds: 400));
      verify(check, done);
      expect(icon, findsNothing);
      debugPrint('CLIP $done confirmed');
      await moving('reverse');
      await tester.pump(const Duration(milliseconds: 400));
      verify(icon, idle);
      expect(check, findsNothing);
      debugPrint('CLIP $idle restored');
    }

    await cycle(copy, 'Copy', 'Copied');
    await tap('sync_copy_code_btn');
    expect(key('copy_check'), findsOneWidget);
    final copied = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    final issued = prefs.getString(kLastIssuedPairingCodeKey);
    expect(
        issued != null &&
            normalizePairingCode(copied ?? '') == normalizePairingCode(issued),
        isTrue);
    await tap('sync_modal_back_btn');
    await tap('sync_enter_code_btn');
    await cycle(paste, 'Paste', 'Pasted');
    expect(
        tester
                .widget<TextField>(key('sync_code_text_field'))
                .controller!
                .text ==
            copied,
        isTrue);
    await tap('sync_paste_code_btn');
    final submit = key('sync_submit_claim_btn');
    final button =
        find.descendant(of: submit, matching: find.byType(ElevatedButton));
    Future<void> visible(String label) async {
      final target = find.descendant(
          of: submit,
          matching: find.byWidgetPredicate(
              (w) => w is StaggeredCapsuleLabel && w.label == label));
      await until(
          label,
          () =>
              target.evaluate().length == 1 &&
              tester
                  .widget<StaggeredCapsuleLabel>(target)
                  .visibility!
                  .isCompleted);
      final field = tester.widget<TextField>(key('sync_code_text_field'));
      expect(field.controller!.text == copied, isTrue);
      expect(key('sync_enter_code_btn'), findsNothing);
      expect(key('sync_linked_enter_code_btn'), findsNothing);
    }

    const hint = '✨ You found your own code. Use it on another device.';
    await visible(hint);
    expect(key('paste_check'), findsOneWidget);
    debugPrint('SELF visible, Back now');
    await tester.tap(key('sync_modal_back_btn').hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(key('sync_enter_code_btn').hitTestable(), findsOneWidget);
    expect(key('sync_code_text_field'), findsNothing);
    debugPrint('SELF back home');
    await tap('sync_enter_code_btn');
    expect(
        tester
            .widget<TextField>(key('sync_code_text_field'))
            .controller!
            .text
            .isEmpty,
        isTrue);
    expect(key('paste_check'), findsNothing);
    expect(key('Paste'), findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (w) => w is StaggeredCapsuleLabel && w.label == hint),
        findsNothing);
    debugPrint('SELF reopened clean');
    await tester.tap(paste.hitTestable());
    await tester.pump(const Duration(milliseconds: 160));
    await tester.tap(paste.hitTestable());
    await visible(hint);
    expect(key('paste_check'), findsOneWidget);
    debugPrint('SELF repeated Paste');
    for (var attempt = 0; attempt < 2; attempt++) {
      await visible('Connect');
      expect(tester.widget<ElevatedButton>(button).enabled, isTrue);
      await tester.tap(button.hitTestable());
      await visible(hint);
      debugPrint('SELF Connect ${attempt + 1} stayed on entry');
    }
    await tester.pump(const Duration(seconds: 4));
    await visible('Connect');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: base.isEmpty);
}

import 'package:englishpod_trancy/main.dart' as app;
import 'package:englishpod_trancy/services/sync/sync_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Run on the QA simulator with a local ep-syncd and
/// --dart-define=EP_SYNC_API_BASE=http://127.0.0.1:18787/api/sync/v1.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const base = String.fromEnvironment('EP_SYNC_API_BASE');
  testWidgets(
      'paused player returns via a rightward touch drag and the Library button',
      (tester) async {
    expect(resolveDefaultSyncBaseUrl(),
        matches(RegExp(r'^http://127\.0\.0\.1:[0-9]+/api/sync/v1$')));
    // Use real iOS preferences while keeping the normal application keys intact.
    SharedPreferences.setPrefix('ep_playback_simulator.');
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
    final back = find.text('Library').hitTestable();
    Future<void> enterPlayer() async {
      await tap('top_live_card_0001');
      await until('paused player', () => back.evaluate().length == 1);
      expect(find.text('Play'), findsWidgets);
    }

    Future<void> verifyLibrary() async {
      await until('library',
          () => title.evaluate().length == 1 && back.evaluate().isEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect(key('top_live_card_0001').hitTestable(), findsOneWidget);
    }

    expect(prefs.containsKey('ep_last_lesson_id'), isFalse);
    await enterPlayer();
    // An intentional open counts even at 00:00 on the preloaded lesson.
    await prefs.reload();
    expect(prefs.getString('ep_last_lesson_id'), '0001');
    final player = tester.getRect(key('screen_player'));
    await tester.timedDragFrom(
      player.topLeft + Offset(player.width * 0.15, player.height * 0.4),
      Offset(player.width * 0.65, 0),
      const Duration(milliseconds: 340),
    );
    await verifyLibrary();
    await enterPlayer();
    await tester.tap(back);
    await verifyLibrary();
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: base.isEmpty);
}

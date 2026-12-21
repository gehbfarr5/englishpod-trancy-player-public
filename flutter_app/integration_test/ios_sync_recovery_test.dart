import 'dart:convert';
import 'dart:io';

import 'package:englishpod_trancy/main.dart' as app;
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_platform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Opt in on a clean simulator only. EP_RECOVERY_TICKET_PORT serves a local
/// Harmony fixture (completed 2..15, last 28, Podcast 379s, Dialogue 43s).
/// Run again with EP_RECOVERY_RELAUNCH=true for a separate process restart.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const port = int.fromEnvironment('EP_RECOVERY_TICKET_PORT');
  const relaunch = bool.fromEnvironment('EP_RECOVERY_RELAUNCH');
  const issueFirst = bool.fromEnvironment('EP_RECOVERY_ISSUE_FIRST');
  testWidgets('restore Harmony progress into the native iOS library',
      (tester) async {
    expect(Platform.isIOS, isTrue);
    expect(resolveDefaultSyncBaseUrl(),
        matches(RegExp(r'^http://127\.0\.0\.1:[0-9]+/api/sync/v1$')));
    expect(const String.fromEnvironment('EP_AUDIO_BASE'),
        matches(RegExp(r'^http://127\.0\.0\.1:[0-9]+$')));
    // The create-then-join variant can run on the same simulator as the
    // clean install without disturbing the restored default preferences.
    if (issueFirst) SharedPreferences.setPrefix('ep_recovery_issue_first.');
    final prefs = await SharedPreferences.getInstance();
    const anchor = 'ep_last_lesson_id';
    const history = 'ep_study_progress_v1';
    if (!relaunch) {
      for (final k in [anchor, history, kSyncStorageKey]) {
        expect(prefs.containsKey(k), isFalse,
            reason: 'Use a new simulator for $k');
      }
    } else {
      expect(prefs.getString(anchor), '0028');
    }
    await app.main();

    Finder key(String id) => find.byKey(ValueKey(id));
    Future<void> until(String label, bool Function() ready) async {
      for (var i = 0; i < 160; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (ready()) return;
      }
      fail('Timeout waiting for $label');
    }

    Future<void> tap(String id) async {
      final button = key(id).hitTestable();
      await until(id, () => button.evaluate().length == 1);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 700));
    }

    await until('library',
        () => find.text('EnglishPod').hitTestable().evaluate().isNotEmpty);
    await tester.longPress(find.text('EnglishPod').hitTestable());
    final version =
        find.textContaining(RegExp(r'^EnglishPod \d+\.\d+\.\d+ \(\d+\)$'));
    await until('bundle version', () => version.evaluate().isNotEmpty);
    debugPrint(
        'Bundle ${tester.widget<Text>(version).data}, relaunch=$relaunch, issueFirst=$issueFirst');
    await until('version dismissed', () => version.evaluate().isEmpty);
    if (!relaunch) {
      expect(key('top_live_card_0001'), findsOneWidget);
      expect(prefs.containsKey(anchor), isFalse);
      await tap('top_right_progress_sync_pill');
      if (issueFirst) {
        await tap('sync_generate_code_btn');
        await until(
            'local code generated',
            () =>
                key('sync_copy_code_btn').hitTestable().evaluate().isNotEmpty);
        await tap('sync_modal_back_btn');
      }
      await tap('sync_enter_code_btn');
      final client = HttpClient();
      final request =
          await client.getUrl(Uri.parse('http://127.0.0.1:$port/ticket'));
      final response = await request.close();
      expect(response.statusCode, 200);
      final ticket = (await utf8.decoder.bind(response).join()).trim();
      client.close();
      expect(ticket.length, 8);
      await tester.enterText(key('sync_code_text_field'), ticket);
      await tester.pump(const Duration(milliseconds: 300));
      await tap('sync_submit_claim_btn');
      if (issueFirst) {
        await until(
            'linked or local group confirmation',
            () =>
                key('sync_merge_confirmation').evaluate().isNotEmpty ||
                find.textContaining('Up to date').evaluate().isNotEmpty);
        if (key('sync_merge_confirmation').evaluate().isNotEmpty) {
          await tap('sync_submit_claim_btn');
        }
      }
      await until('paired and synced',
          () => find.textContaining('Up to date').evaluate().isNotEmpty);
    } else {
      await tap('top_right_progress_sync_pill');
      await until('connected after restart',
          () => find.textContaining('Up to date').evaluate().isNotEmpty);
    }
    await prefs.reload();
    final records =
        jsonDecode(prefs.getString(history)!) as Map<String, dynamic>;
    final complete =
        records.keys.where((k) => records[k]['isCompleted'] == true);
    final state = SyncStateSnapshot.fromJson(
        jsonDecode(prefs.getString(kSyncStorageKey)!));
    debugPrint(
        'Restored completed=${complete.length}, last=${prefs.getString(anchor)}, pb=${records['0028']?['pbPosSec']}, dg=${records['0028']?['dgPosSec']}, seq=${state.lastServerSeq}, liveCount=${find.text("14 / 335 Done").evaluate().isNotEmpty}');
    expect(
        complete,
        unorderedEquals(
            [for (var i = 2; i <= 15; i++) i.toString().padLeft(4, '0')]));
    expect(records['0028']['pbPosSec'], 379);
    expect(records['0028']['dgPosSec'], 43);
    expect(records['0028']['pbSegIdx'], 101);
    expect(records['0028']['dgSegIdx'], 4);
    expect(records, hasLength(15));
    expect(prefs.getString(anchor), '0028');
    expect(state.dirtyLessons, isEmpty);
    expect(state.dirtyLastOpened, isNull);
    expect(state.devices.map((d) => d.platform),
        unorderedEquals(['ios', 'harmonyos']));
    expect(find.text('14 / 335 Done'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.tapAt(const Offset(12, 40));
    await until('closed sync sheet',
        () => key('sync_sheet_drag_handle').evaluate().isEmpty);
    await until('restored card',
        () => key('top_live_card_0028').hitTestable().evaluate().isNotEmpty);
    expect(find.textContaining('06:19'), findsWidgets);
    debugPrint('Library: 0028 at 06:19');
    await tester.pump(const Duration(seconds: 2));
    await tap('top_live_card_0028');
    await until('Podcast at checkpoint',
        () => find.text('06:19').hitTestable().evaluate().isNotEmpty);
    expect(find.text('Play'), findsWidgets);
    debugPrint('Podcast: 06:19 paused');
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Dialogue').hitTestable().first);
    await until('Dialogue at checkpoint',
        () => find.text('00:43').hitTestable().evaluate().isNotEmpty);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('00:43').hitTestable(), findsOneWidget);
    debugPrint('Dialogue: 00:43 paused');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: port == 0);
}

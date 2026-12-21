import 'dart:convert';
import 'dart:io';

import 'package:englishpod_trancy/main.dart' as app;
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_platform.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import 'package:englishpod_trancy/widgets/sync/sync_progress_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Run with EP_SYNC_API_BASE=http://127.0.0.1:18790/api/sync/v1 and a local
/// EP_AUDIO_BASE. The simulator owns the temporary HTTP fixture for this test.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const base = 'http://127.0.0.1:18790/api/sync/v1';
  testWidgets('native recovery, expiry, interruptions and progress optics',
      (tester) async {
    expect(Platform.isIOS, isTrue);
    expect(resolveDefaultSyncBaseUrl(), base);
    expect(const String.fromEnvironment('EP_AUDIO_BASE'),
        startsWith('http://127.0.0.1:'));
    SharedPreferences.setPrefix('ui_refresh_44.');
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 18790);
    addTearDown(() async {
      await server.close(force: true);
      await prefs.clear();
    });
    final attempts = <String>[];
    int now() => DateTime.now().millisecondsSinceEpoch;
    var expiry = 0;
    server.listen((r) async {
      final body = await utf8.decoder.bind(r).join();
      final out = r.response;
      final path = r.uri.path;
      final data = <String, dynamic>{'serverTimeMs': now()};
      if (path.endsWith('/pair/create')) {
        attempts.add(jsonDecode(body)['attemptKey'] as String);
        if (attempts.length <= 2) {
          out.statusCode = 503;
          data['error'] = {
            'code': 'UPSTREAM_TIMEOUT',
            'message': 'server details must never appear'
          };
        } else {
          expiry = now() + (attempts.length == 3 ? 4500 : 60000);
          data.addAll({
            'groupId': 'fixture',
            'deviceId': 'phone',
            'deviceToken': 'only-local',
            'code': attempts.length == 3 ? 'K7M9P2XR' : 'A2C3E4G5',
            'expiresAtMs': expiry
          });
        }
      } else if (path.endsWith('/pair/status')) {
        if (r.uri.queryParameters.containsKey('wait')) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        data.addAll({
          'serverTimeMs': now(),
          'expiresAtMs': expiry,
          'code': r.uri.queryParameters['code'],
          'status': now() < expiry ? 'pending' : 'expired'
        });
      } else if (path.endsWith('/devices')) {
        data['devices'] = [];
      } else {
        out.statusCode = 404;
      }
      out.headers.contentType = ContentType.json;
      out.write(jsonEncode(data));
      await out.close();
    });
    await app.main();
    Finder key(String name) => find.byKey(ValueKey(name));
    Finder label(String text) => find.byWidgetPredicate(
        (w) => w is StaggeredCapsuleLabel && w.label == text);
    Future<void> wait(String reason, bool Function() test) async {
      for (int i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (test()) return;
      }
      fail('Timed out waiting for $reason');
    }

    Future<void> tap(String name) async {
      final target = key(name).hitTestable();
      await wait(name, () => target.evaluate().length == 1);
      await tester.tap(target);
      await tester.pump(const Duration(milliseconds: 650));
    }

    await wait('library',
        () => find.text('EnglishPod').hitTestable().evaluate().isNotEmpty);
    final tokens =
        tester.widget<SyncProgressPill>(find.byType(SyncProgressPill)).tokens;
    await tap('top_right_progress_sync_pill');
    final panel = key('sync_modal_surface');
    final frame = tester.getRect(panel);
    await tap('sync_generate_code_btn');
    final retry = key('sync_regenerate_code_btn');
    await wait(
        'timeout inside QR', () => label('Timed out').evaluate().isNotEmpty);
    expect(find.textContaining('Recover the original'), findsNothing);
    expect(find.textContaining('Connection not confirmed'), findsNothing);
    expect(find.textContaining('server details'), findsNothing);
    expect(tester.getRect(panel), frame);
    final retryRect = tester.getRect(retry);
    debugPrint('QR_TIMEOUT_IN_BUTTON');
    await tester.pump(const Duration(milliseconds: 650));
    await tester.tapAt(const Offset(12, 40));
    await tester.pump(const Duration(milliseconds: 700));
    await tap('top_right_progress_sync_pill');
    expect(tester.getRect(retry), retryRect);
    expect(attempts, hasLength(1));
    await tester.tap(retry);
    await tester.tap(retry);
    await wait('single retry', () => label('Timed out').evaluate().isNotEmpty);
    expect(attempts, hasLength(2));
    await wait('button restored', () {
      final button =
          find.descendant(of: retry, matching: find.byType(ElevatedButton));
      return label('Timed out').evaluate().isEmpty &&
          label('Refresh').evaluate().isNotEmpty &&
          tester.widget<ElevatedButton>(button).enabled;
    });
    await tap('sync_regenerate_code_btn');
    await wait(
        'ticket', () => key('sync_pairing_qr_widget').evaluate().isNotEmpty);
    expect(attempts, hasLength(3));
    expect(attempts.toSet(), hasLength(1));
    expect(tester.widget<InlineCopyFeedback>(key('sync_copy_code_btn')).enabled,
        isTrue);
    debugPrint('QR_RECOVERY_OK');
    await wait('expiry', () => retry.evaluate().isNotEmpty);
    expect(tester.getRect(retry), retryRect);
    expect(tester.widget<InlineCopyFeedback>(key('sync_copy_code_btn')).enabled,
        isFalse);
    expect(tester.getRect(panel), frame);
    debugPrint('QR_EXPIRY_IN_PLACE');
    await tester.pump(const Duration(milliseconds: 800));
    await tap('sync_regenerate_code_btn');
    await wait('new code', () => find.text('A2C3-E4G5').evaluate().isNotEmpty);
    expect(attempts.toSet(), hasLength(2));
    expect(tester.getRect(panel), frame);
    await tap('sync_modal_back_btn');
    await tap('sync_enter_code_btn');
    await tap('sync_modal_back_btn');
    expect(key('sync_generate_code_btn'), findsOneWidget);
    debugPrint('QR_REFRESH_OK');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
    for (final width in [320.0, 390.0, 480.0]) {
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: MediaQueryData(size: Size(width, 800)),
              child: Scaffold(
                  backgroundColor: tokens.mobileSheetBg,
                  body: Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final n in [0, 1, 9, 10, 14, 88, 100, 111, 335])
                      Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: SyncProgressPill(
                              completedCount: n,
                              totalCount: 335,
                              syncStatus: SyncStatus.synced,
                              tokens: tokens,
                              onTap: () {}))
                  ]))))));
      await tester.pump(const Duration(milliseconds: 450));
      final states = tester
          .stateList<SyncProgressPillState>(find.byType(SyncProgressPill))
          .toList();
      expect(states, hasLength(9));
      final samples = <double>[];
      for (final s in states) {
        final o = s.captureOrigin()!;
        expect(o.dot!.right, lessThan(o.label.left));
        expect(o.label.right, lessThan(o.surface.right));
        samples.add(o.label.left - o.dot!.right);
      }
      debugPrint(
          'OPTICS_${width.toInt()} ${samples.map((v) => v.toStringAsFixed(1)).join(",")}');
      await tester.pump(const Duration(milliseconds: 950));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: const String.fromEnvironment('EP_SYNC_API_BASE') != base);
}

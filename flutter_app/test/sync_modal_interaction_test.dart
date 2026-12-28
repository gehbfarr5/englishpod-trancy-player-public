import 'dart:async';
import 'dart:ui' as ui;

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/sync/pairing_clipboard.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:englishpod_trancy/widgets/player_transport_icons.dart';
import 'package:englishpod_trancy/widgets/motion/device_row_motion.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import 'package:englishpod_trancy/widgets/sync/sync_modal.dart';
import 'package:englishpod_trancy/widgets/sync/sync_showcase.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'sync_engine_test.dart' show FakeSyncApiClient;
import 'tesla_contract_test.dart' show make;

Finder capsuleLabel(String text) => find.byWidgetPredicate(
    (widget) => widget is StaggeredCapsuleLabel && widget.label == text);

Future<SyncEngine> openSync(
  WidgetTester tester, {
  Size size = const Size(440, 744),
  String platform = 'harmonyos',
  SyncApiClient? api,
  QrScannerCallback? scanner,
  bool useHostScanner = false,
  bool scaleModalOnly = false,
  String baseUrl = 'https://sync.example.test/api/sync/v1',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = make();
  final engine = SyncEngine(
    apiClient: api ?? FakeSyncApiClient(),
    kvStore: InMemorySyncKeyValueStore(),
    bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
    baseUrl: baseUrl,
    platform: platform,
    defaultDeviceName: 'Test device',
    pollInterval: const Duration(days: 1),
    heartbeatInterval: const Duration(days: 1),
  );
  await engine.initialize();
  final home = ImmersivePlayerScreen(
    webPlayer: player,
    initialPreference: AppThemePreference.dark,
    syncEngine: engine,
    qrScanner: useHostScanner ? null : scanner ?? (_) async => null,
  );
  // The modal uses the root Navigator. This lets us exercise its text scale
  // independently of the player and lesson list beneath the barrier.
  await tester.pumpWidget(MaterialApp(
    home: scaleModalOnly ? MediaQuery.withNoTextScaling(child: home) : home,
  ));
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
  await pumpSheet(tester);
  return engine;
}

class _DelayedApi extends FakeSyncApiClient {
  final gate = Completer<void>();
  @override
  Future<SyncClaimResult> claimPairingTicket(
      {String? bearerToken,
      required String code,
      required String deviceName,
      required String platform}) async {
    await gate.future;
    return super.claimPairingTicket(
        bearerToken: bearerToken,
        code: code,
        deviceName: deviceName,
        platform: platform);
  }
}

class _MergeApi extends FakeSyncApiClient implements SyncPairingConsentApi {
  int inspectCalls = 0;
  @override
  Future<SyncPairInspection> inspectPairingCode(
      {String? bearerToken, required String code}) async {
    inspectCalls++;
    return const SyncPairInspection(
        kind: SyncPairKind.mergeRequired,
        expiresAtMs: 1795400300000,
        confirmation: 'consent');
  }

  @override
  Future<SyncPairingTicket> createRecoverablePairingTicket(
          {String? bearerToken,
          required String deviceName,
          required String platform,
          String? attemptKey}) =>
      createPairingTicket(
          bearerToken: bearerToken, deviceName: deviceName, platform: platform);
  @override
  Future<SyncClaimResult> claimInspectedPairingTicket(
      {String? bearerToken,
      required String code,
      required String deviceName,
      required String platform,
      String? confirmation,
      String? attemptKey}) {
    if (confirmation != 'consent' || attemptKey == null) {
      throw StateError('Missing merge consent');
    }
    return claimPairingTicket(
        bearerToken: bearerToken,
        code: code,
        deviceName: deviceName,
        platform: platform);
  }
}

class _SameGroupApi extends _MergeApi {
  @override
  Future<SyncPairInspection> inspectPairingCode(
      {String? bearerToken, required String code}) async {
    inspectCalls++;
    expect(bearerToken, isNotEmpty);
    return SyncPairInspection.fromJson({
      'kind': 'ALREADY_CONNECTED',
      'expiresAtMs': serverTimeMs + 300000,
    });
  }

  @override
  Future<SyncClaimResult> claimInspectedPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
    String? confirmation,
    String? attemptKey,
  }) async {
    claimCalls++;
    throw StateError('Inspection already confirmed membership');
  }
}

Future<void> pumpSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 650));
  await tester.pump();
}

Future<void> systemBack(WidgetTester tester) async {
  final result = tester.binding.handlePopRoute();
  await pumpSheet(tester);
  await result;
}

class _PasteHost implements PairingClipboard {
  Rect? bounds;
  int hides = 0;
  void Function(String, String)? result;

  @override
  Future<void> writeCode(String formattedCode) async => fail('Unexpected copy');

  @override
  void showPaste(
      Rect fraction, bool dark, void Function(String, String)? onResult) {
    result = onResult;
    bounds = fraction;
  }

  @override
  void hidePaste() {
    result = null;
    bounds = null;
    hides++;
  }
}

void main() {
  testWidgets('Harmony Paste keeps one idle icon through entry, scan and merge',
      (tester) async {
    final host = _PasteHost();
    PairingClipboard.debugHost = host;
    addTearDown(() => PairingClipboard.debugHost = null);
    final api = _MergeApi();
    late Completer<String?> scan;
    final engine = await openSync(tester, api: api, scanner: (_) {
      scan = Completer<String?>();
      return scan.future;
    });
    addTearDown(engine.dispose);
    Finder key(String name) => find.byKey(ValueKey(name));
    final paste = key('sync_paste_code_btn');
    final icon = key('paste_icon');
    final input = key('sync_code_text_field');
    String code() => tester.widget<TextField>(input).controller!.text;
    void checkGlyph() {
      expect(icon, findsNothing,
          reason: 'Only ArkUI can supply the idle glyph');
      if (key('paste_check').evaluate().isNotEmpty) {
        expect(host.bounds, isNull, reason: 'No native icon behind the check');
      } else if (paste.evaluate().isNotEmpty) {
        expect(host.bounds, isNotNull, reason: 'Keep the visible native slot');
      }
    }

    Future<void> frames(int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        checkGlyph();
      }
    }

    Future<void> backThroughFrames() async {
      final result = tester.binding.handlePopRoute();
      await tester.pump();
      checkGlyph();
      await frames(24);
      await result;
    }

    Future<void> tap(String name) async {
      await tester.tap(key(name));
      await tester.pump();
      checkGlyph();
      await frames(20);
      await pumpSheet(tester);
    }

    expect(host.bounds, isNull);
    await tap('sync_enter_code_btn');
    final frame = tester.getRect(paste);
    final slot = host.bounds;
    void idle({required bool interactive}) {
      expect(tester.getRect(paste), frame);
      expect(key('Paste'), findsOneWidget);
      expect(key('paste_check'), findsNothing);
      checkGlyph();
      expect(host.bounds, slot);
      expect(host.result != null, interactive);
      final ink = find.descendant(of: paste, matching: find.byType(InkWell));
      expect(tester.widget<InkWell>(ink).onTap, isNull);
      expect(api.claimCalls, 0);
    }

    idle(interactive: true);
    final hides = host.hides;
    final stale = host.result!;
    await tap('sync_scan_qr_btn');
    idle(interactive: false);
    stale('pasted', 'K7M9P2XR');
    await frames(2);
    expect(code(), isEmpty);
    scan.complete(null);
    await frames(20);
    await pumpSheet(tester);
    idle(interactive: true);
    expect(host.hides, hides, reason: 'No teardown on scan and cancel');
    await tap('sync_scan_qr_btn');
    await backThroughFrames();
    expect(host.result, isNull);
    await frames(20);
    expect(paste, findsNothing);
    expect(host.bounds, isNull);
    await tap('sync_enter_code_btn');
    scan.complete('epsync://v1/pair?c=K7M9P2XR');
    await pumpSheet(tester);
    expect(api.inspectCalls, 0, reason: 'expired scan after re-entry');
    expect(code(), isEmpty);
    idle(interactive: true);

    await tap('sync_scan_qr_btn');
    final beforeFill = host.hides;
    scan.complete('epsync://v1/pair?c=K7M9P2XR');
    await frames(20);
    await pumpSheet(tester);
    expect(host.hides, beforeFill);
    expect(code().replaceAll('-', ''), 'K7M9P2XR');
    expect(api.inspectCalls, 1);
    expect(key('sync_merge_confirmation'), findsOneWidget);
    expect(host.result, isNull);
    idle(interactive: false);
    await backThroughFrames();
    await frames(20);
    expect(key('sync_merge_confirmation'), findsNothing);
    idle(interactive: true);

    await tester.enterText(input, 'A2C3E4G5');
    await pumpSheet(tester);
    expect(code(), 'A2C3-E4G5');
    idle(interactive: true);
    await tap('sync_submit_claim_btn');
    expect(api.inspectCalls, 2);
    expect(key('sync_merge_confirmation'), findsOneWidget);
    idle(interactive: false);
    await tap('sync_merge_cancel_btn');
    idle(interactive: true);
    host.result!('invalid', '');
    await pumpSheet(tester);
    expect(capsuleLabel('Invalid pairing code'), findsOneWidget);
    idle(interactive: true);
    await tap('sync_key_delete');
    expect(code(), isEmpty);
    idle(interactive: true);

    host.result!('pasted', 'K7M9P2XR');
    await tester.pump();
    checkGlyph();
    expect(host.result, isNull, reason: 'The first check frame is passive');
    await frames(11);
    await tester.pump(const Duration(milliseconds: 14));
    expect(host.bounds, isNull);
    expect(key('paste_check'), findsOneWidget);
    expect(icon, findsNothing);
    await frames(19);
    expect(code(), 'K7M9-P2XR');
    expect(key('Pasted'), findsOneWidget);
    await frames(100);
    await pumpSheet(tester);
    idle(interactive: true);

    // Editing during a second fill invalidates the delayed characters.
    host.result!('pasted', 'A2C3E4G5');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    await tester.enterText(input, 'K7');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await pumpSheet(tester);
    expect(code(), 'K7');
    idle(interactive: true);
    await tap('sync_key_delete');
    await tap('sync_key_delete');
    expect(code(), isEmpty);
    expect(api.inspectCalls, 2);
    idle(interactive: true);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(host.bounds, isNull);
  });

  testWidgets('a native timeout appears inside Connect and accepts a retry',
      (tester) async {
    const channel = MethodChannel('com.englishpod.trancy/qr_scanner');
    final messenger = tester.binding.defaultBinaryMessenger;
    var attempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'supportsQrScan') return true;
      expect(call.method, 'scanQrCode');
      if (++attempts == 1) throw PlatformException(code: 'SCAN_TIMEOUT');
      return 'epsync://v1/pair?c=K7M9P2XR';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final engine =
        await openSync(tester, platform: 'android', useHostScanner: true);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final scan = find.byKey(const ValueKey('sync_scan_qr_btn'));
    await tester.tap(scan);
    await pumpSheet(tester);
    expect(capsuleLabel('Scan timed out'), findsOneWidget);
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(find.text('Devices (2)'), findsOneWidget);
    expect(attempts, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('camera discovery failure keeps code entry available',
      (tester) async {
    const channel = MethodChannel('com.englishpod.trancy/qr_scanner');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      throw PlatformException(code: 'UNAVAILABLE');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final engine =
        await openSync(tester, platform: 'ios', useHostScanner: true);
    expect(calls, ['supportsQrScan']);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    expect(find.byKey(const ValueKey('sync_scan_qr_btn')), findsNothing);
    expect(find.byKey(const ValueKey('sync_code_text_field')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  group('linked sheet', () {
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final viewport = find.byKey(const ValueKey('sync_device_scroll'));
    final add = find.byKey(const ValueKey('sync_add_device_btn'));
    final enter = find.byKey(const ValueKey('sync_linked_enter_code_btn'));

    Future<SyncEngine> linked(WidgetTester tester, FakeSyncApiClient api,
        {String platform = 'harmonyos', bool scaleModalOnly = false}) async {
      final engine = await openSync(tester,
          api: api, platform: platform, scaleModalOnly: scaleModalOnly);
      await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
      await pumpSheet(tester);
      await tester.enterText(
          find.byKey(const ValueKey('sync_code_text_field')), 'K7M9P2XR');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Devices (2)'), findsOneWidget);
      return engine;
    }

    Future<void> devices(WidgetTester tester, SyncEngine engine,
        FakeSyncApiClient api, int count) async {
      api.serverDevices = [
        ...engine.devices
            .where((d) => d.deviceId == 'dev-a' || d.deviceId == 'dev-b'),
        for (var i = 3; i <= count; i++)
          SyncDeviceSummary(
            deviceId: 'extra-$i',
            deviceName: 'Tablet $i',
            platform: 'android',
            createdAtMs: api.serverTimeMs - i * 1000,
            lastSeenAtMs: api.serverTimeMs - i * 1000,
            isCurrent: false,
          ),
      ];
      await engine.refreshDevices();
      await tester.pumpAndSettle();
      expect(find.text('Devices ($count)'), findsOneWidget);
    }

    testWidgets('fixed platform labels keep removal tied to the selected ID',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, platform: 'ios');
      SyncDeviceSummary peer(String id, String platform, String legacyName) =>
          SyncDeviceSummary(
            deviceId: id,
            deviceName: legacyName,
            platform: platform,
            createdAtMs: api.serverTimeMs,
            lastSeenAtMs: api.serverTimeMs,
            isCurrent: false,
          );
      api.serverDevices = [
        engine.devices.singleWhere((d) => d.isCurrent),
        peer('a', 'web', 'Chrome on Tesla'),
        peer('b', 'web', 'Safari on Mac'),
        peer('c', 'wechat', 'Legacy phone'),
      ];
      await engine.refreshDevices();
      await tester.pumpAndSettle();
      expect(find.text('Web'), findsNWidgets(2));
      expect(find.text('Mini Program'), findsOneWidget);
      expect(find.text('Test device'), findsOneWidget);
      for (final name in ['Chrome on Tesla', 'Safari on Mac', 'Legacy phone']) {
        expect(find.textContaining(name), findsNothing);
      }
      for (final (id, label) in [('c', 'Mini Program'), ('b', 'Web')]) {
        final action = find.byKey(ValueKey('sync_revoke_$id'));
        final icon = tester.widget<DeviceTrashIcon>(find.descendant(
            of: action, matching: find.byType(DeviceTrashIcon)));
        expect(icon.semanticLabel, 'Remove $label');
        await tester.ensureVisible(action);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.text('Remove $label?'), findsOneWidget);
        expect(api.revokeCalls, 0);
        if (id == 'c') {
          await tester.tap(find.byKey(const ValueKey('sync_cancel_revoke_btn')));
          await tester.pumpAndSettle();
        }
      }
      await tester.tap(find.byKey(const ValueKey('sync_confirm_revoke_btn')));
      await tester.pumpAndSettle();
      expect(api.revokeCalls, 1);
      expect(api.serverDevices.map((d) => d.deviceId), ['dev-b', 'a', 'c']);
      expect(find.text('Web'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets(
        'iPhone disconnect returns to pairing inside the original panel',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, platform: 'ios');
      final sheet = tester.element(surface);
      api.serverDevices = engine.devices.where((d) => d.isCurrent).toList();
      await engine.refreshDevices();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.element(surface), same(sheet));
      expect(enter, findsOneWidget);
      final pairing = find.byKey(const ValueKey('sync_enter_code_btn'));
      expect(pairing, findsOneWidget);
      expect(
          tester.getCenter(pairing).dx, lessThan(tester.getCenter(enter).dx));
      await tester.pump(const Duration(milliseconds: 200));
      expect(enter, findsNothing);
      expect(pairing.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets('same group stays in entry even if the initial pull fails',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, platform: 'ios');
      api.nextClaimResult = SyncClaimResult(
        groupId: engine.groupId,
        deviceId: engine.deviceId,
        deviceToken: '',
        serverSeq: api.serverSeq,
        serverTimeMs: api.serverTimeMs,
        devices: engine.devices,
        alreadyInGroup: true,
      );
      api.nextPullResult = SyncPullResponse(
        serverSeq: 0,
        serverTimeMs: api.serverTimeMs,
        hasMore: true,
        lessons: const [],
      );
      await tester.tap(enter);
      await pumpSheet(tester);
      final input = find.byKey(const ValueKey('sync_code_text_field'));
      await tester.enterText(input, 'A2C3-E4G5');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
      await pumpSheet(tester);
      expect(api.claimCalls, 2);
      expect(engine.remoteChecked, isFalse);
      expect(find.text('Enter pairing code'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, 'A2C3-E4G5');
      expect(capsuleLabel('✨ This device is already in your sync group.'),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets('uses real content height and restores the cap for pairing',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api);
      final two = tester.getRect(surface);
      expect(two.height, lessThan(430));
      expect(two.bottom, 744);
      expect(two.bottom - tester.getBottomLeft(enter).dy, closeTo(18, 1));
      await devices(tester, engine, api, 3);
      final three = tester.getRect(surface);
      expect(three.height - two.height, closeTo(57, 1));
      expect(three.bottom, two.bottom);
      await tester.tap(enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(
          tester.getSize(surface).height, inExclusiveRange(three.height, 620));
      await pumpSheet(tester);
      expect(tester.getSize(surface).height, 620);
      await systemBack(tester);
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), three);
      await tester.tap(add);
      await pumpSheet(tester);
      expect(tester.getSize(surface).height, 620);
      await systemBack(tester);
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), three);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets(
        'scrolls only the rows and keeps a scroll-to-top drag in the list',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api);
      await devices(tester, engine, api, 10);
      final bounds = tester.getRect(surface);
      expect(bounds.height, 620);
      expect(tester.getSize(viewport).height, greaterThan(300));
      final header = tester.getRect(find.text('Devices (10)'));
      final footer = tester.getRect(add);
      final last = find.byKey(const ValueKey('sync_revoke_extra-10'));
      expect(last.hitTestable(), findsNothing);
      await tester.drag(viewport, const Offset(0, -430));
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.getRect(find.text('Devices (10)')), header);
      expect(tester.getRect(add), footer);
      await tester.drag(viewport, const Offset(0, 410));
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), bounds);
      expect(find.byKey(const ValueKey('sync_leave_group_btn')).hitTestable(),
          findsOneWidget);
      // At the top, a fresh pull below 29% of the 620px sheet returns.
      await tester.drag(viewport, const Offset(0, 125));
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), bounds);
      await tester.drag(viewport, const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets(
        'failed removal floats above the sheet without resetting a scrolled list',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api);
      await devices(tester, engine, api, 10);
      await tester.drag(viewport, const Offset(0, -430));
      await tester.pumpAndSettle();
      final last = find.byKey(const ValueKey('sync_revoke_extra-10'));
      final rects = [surface, viewport, add, last].map(tester.getRect).toList();
      final scroll = tester.widget<SingleChildScrollView>(viewport).controller!;
      final offset = scroll.offset;
      expect(offset, greaterThan(0));
      await tester.tap(last);
      await tester.pumpAndSettle();
      api.nextError = const SyncApiException(
          statusCode: 503,
          code: 'NETWORK_ERROR',
          message: 'private diagnostics');
      await tester.tap(find.byKey(const ValueKey('sync_confirm_revoke_btn')));
      await pumpSheet(tester);
      final notice = find.text("Couldn't remove device.");
      expect(notice, findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsNothing);
      expect(tester.getBottomLeft(notice).dy, lessThan(rects.first.top));
      expect(scroll.offset, offset);
      expect([surface, viewport, add, last].map(tester.getRect), rects);
      expect(api.revokeCalls, 1);
      expect(last.hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(notice, findsNothing);
      expect([surface, viewport, add, last].map(tester.getRect), rects);
      expect(scroll.offset, offset);
      expect(engine.devices.length, 10);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets('a refresh from ten devices to two clears the scroll offset',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, platform: 'android');
      final compact = tester.getRect(surface);
      await devices(tester, engine, api, 10);
      await tester.drag(viewport, const Offset(0, -420));
      await tester.pumpAndSettle();
      final scroll = tester.widget<SingleChildScrollView>(viewport).controller!;
      expect(scroll.offset, greaterThan(0));
      await devices(tester, engine, api, 2);
      expect(scroll.offset, 0);
      expect(tester.getRect(surface), compact);
      expect(find.byKey(const ValueKey('sync_leave_group_btn')).hitTestable(),
          findsOneWidget);
      expect(enter.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets(
        'short mobile height and safe inset leave both actions reachable',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, platform: 'ios');
      tester.view.physicalSize = const Size(390, 568);
      tester.view.padding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.resetPadding);
      await devices(tester, engine, api, 5);
      expect(tester.getSize(surface).height, 474);
      expect(tester.getBottomLeft(enter).dy, lessThanOrEqualTo(568 - 34));
      expect(add.hitTestable(), findsOneWidget);
      await tester.drag(viewport, const Offset(0, -175));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sync_revoke_extra-5')).hitTestable(),
          findsOneWidget);
      await tester.drag(find.byKey(const ValueKey('sync_sheet_drag_handle')),
          const Offset(0, 140));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets('large text on a short screen keeps the last action accessible',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, scaleModalOnly: true);
      tester.view.physicalSize = const Size(390, 568);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await devices(tester, engine, api, 8);
      final heading = tester.element(find.text('Devices (8)'));
      expect(MediaQuery.textScalerOf(heading).scale(12), closeTo(21.6, .01));
      expect(tester.getSize(surface).height, 474);
      await tester.drag(viewport, const Offset(0, -1100));
      await tester.pumpAndSettle();
      expect(enter.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });

    testWidgets('centered web panel shrinks and supports very short viewports',
        (tester) async {
      final api = FakeSyncApiClient();
      final engine = await linked(tester, api, platform: 'web');
      expect(tester.getCenter(surface), const Offset(220, 372));
      expect(tester.getSize(surface).height, lessThan(430));
      tester.view.physicalSize = const Size(680, 242);
      await devices(tester, engine, api, 8);
      expect(tester.getSize(surface).height, lessThanOrEqualTo(218));
      await tester.drag(viewport, const Offset(0, -760));
      await tester.pumpAndSettle();
      expect(enter.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });
  });

  testWidgets('a revoked device can enter a code and pair again',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, api: api);
    await engine.generatePairingCode();
    api.nextError = const SyncApiException(
        statusCode: 401, code: 'DEVICE_REVOKED', message: 'revoked');
    await engine.syncNow(forcePull: true);
    expect(engine.status, SyncStatus.revoked);
    expect(engine.isLinked, isFalse);
    api.nextError = null;
    await tester.pump();
    await tester
        .ensureVisible(find.byKey(const ValueKey('sync_enter_code_btn')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    expect(engine.status, SyncStatus.unlinked);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    expect(tester.widget<TextField>(field).readOnly, isFalse);
    await tester.enterText(field, 'K7M9P2XR');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Devices (2)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'scanner retry clears the old error, fills the code and opens devices directly',
      (tester) async {
    final api = _DelayedApi();
    var scans = 0;
    final engine = await openSync(tester,
        api: api,
        scanner: (_) async =>
            ++scans == 1 ? 'invalid' : 'epsync://v1/pair?c=K7M9P2XR');
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final scan = find.byKey(const ValueKey('sync_scan_qr_btn'));
    await tester.tap(scan);
    await pumpSheet(tester);
    expect(capsuleLabel('Invalid pairing QR code'), findsOneWidget);
    // Retry before the 2.4s feedback timer can dismiss the previous error.
    await tester.tap(scan);
    await pumpSheet(tester);
    expect(capsuleLabel('Invalid pairing QR code'), findsNothing);
    expect(
        tester
            .widget<TextField>(
                find.byKey(const ValueKey('sync_code_text_field')))
            .controller!
            .text
            .replaceAll('-', ''),
        'K7M9P2XR');
    expect(find.byType(EpHarmonyLoadingIcon), findsOneWidget);
    expect(capsuleLabel('Connecting…'), findsOneWidget);
    api.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(api.claimCalls, 1);
    expect(find.text('Devices (2)'), findsOneWidget);
    expect(find.text('Connected · Done'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  for (final platform in ['android', 'ios']) {
    testWidgets(
        '$platform scanner ignores duplicate taps and restores retry and Paste on cancel',
        (tester) async {
      final api = FakeSyncApiClient();
      final scans = <Completer<String?>>[];
      final engine =
          await openSync(tester, platform: platform, api: api, scanner: (_) {
        final scan = Completer<String?>();
        scans.add(scan);
        return scan.future;
      });
      await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
      await pumpSheet(tester);
      final qrScan = find.byKey(const ValueKey('sync_qr_to_scan_btn'));
      await tester.tap(qrScan);
      await tester.tap(qrScan);
      expect(scans, hasLength(1));
      scans.single.complete(null);
      await pumpSheet(tester);
      expect(find.text('Pairing code'), findsOneWidget);
      await systemBack(tester);
      await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
      await pumpSheet(tester);
      final field = find.byKey(const ValueKey('sync_code_text_field'));
      await tester.enterText(field, 'K7M9');
      await tester.pump();
      for (final count in [2, 3]) {
        await tester.tap(find.byKey(const ValueKey('sync_scan_qr_btn')));
        expect(scans, hasLength(count));
        scans.last.complete(null);
        await pumpSheet(tester);
        expect(tester.widget<TextField>(field).controller!.text, 'K7M9');
        expect(capsuleLabel('Connect'), findsOneWidget);
      }

      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': 'K7M9-P2XR'};
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
      await pumpSheet(tester);
      expect(tester.widget<TextField>(field).controller!.text, 'K7M9-P2XR');
      expect(api.claimCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      engine.dispose();
    });
  }

  testWidgets(
      'scanner callbacks from a previous visit or a closed sheet are ignored',
      (tester) async {
    final api = FakeSyncApiClient();
    final oldScan = Completer<String?>();
    final currentScan = Completer<String?>();
    var calls = 0;
    final engine = await openSync(tester,
        api: api,
        scanner: (_) => ++calls == 1 ? oldScan.future : currentScan.future);
    final enter = find.byKey(const ValueKey('sync_enter_code_btn'));
    final scan = find.byKey(const ValueKey('sync_scan_qr_btn'));
    await tester.tap(enter);
    await pumpSheet(tester);
    await tester.tap(scan);
    await systemBack(tester);
    await tester.tap(enter);
    await pumpSheet(tester);
    await tester.tap(scan);
    oldScan.complete('epsync://v1/pair?c=K7M9P2XR');
    await pumpSheet(tester);
    expect(api.claimCalls, 0);
    await tester.tap(scan);
    expect(calls, 2,
        reason: 'the old result must not unlock the active scanner');
    await tester.tapAt(const Offset(12, 40));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sync_modal_surface')), findsNothing);
    currentScan.complete('epsync://v1/pair?c=K7M9P2XR');
    await tester.pump();
    expect(api.claimCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('current Harmony device keeps its mark with a legacy Web record',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester,
        api: api, scanner: (_) async => 'epsync://v1/pair?c=K7M9P2XR');
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.tap(find.byKey(const ValueKey('sync_scan_qr_btn')));
    await pumpSheet(tester);
    api.serverDevices = [
      for (final device in engine.devices)
        SyncDeviceSummary.fromJson({...device.toJson(), 'platform': 'web'}),
    ];
    await engine.refreshDevices();
    await tester.pumpAndSettle();
    final self = find.byKey(const ValueKey('sync_device_mark_dev-b'));
    final peer = find.byKey(const ValueKey('sync_device_mark_dev-a'));
    expect(tester.widget<SyncPlatformMark>(self).platform, 'harmonyos');
    expect(tester.getSize(self), const Size.square(22));
    expect(tester.widget<SyncPlatformMark>(peer).platform, 'web');
    expect(find.text('Test device'), findsOneWidget);
    expect(find.text('Web'), findsOneWidget);

    // The old 22px mark passed the size check with a dash and a hook in
    // place of OS. Check the painted strokes and the counter of the O.
    final paint = tester.widget<CustomPaint>(
        find.descendant(of: self, matching: find.byType(CustomPaint)));
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(3);
      paint.painter!.paint(canvas, paint.size);
      final picture = recorder.endRecording();
      final image = await picture.toImage(66, 66);
      final pixels = (await image.toByteData())!;
      int alpha(double x, double y) {
        final px = (x * 66 / 24).floor();
        final py = (y * 66 / 24).floor();
        return pixels.getUint8((py * 66 + px) * 4 + 3);
      }

      expect(alpha(5.5, 16), greaterThan(100));
      expect(alpha(7.9, 13.4), greaterThan(100));
      expect(alpha(7.9, 18.8), greaterThan(100));
      expect(alpha(7.9, 16), 0);
      expect(alpha(13.7, 14.7), greaterThan(100));
      expect(alpha(18.5, 17.4), greaterThan(100));
      expect(alpha(16, 18.9), greaterThan(100));
      image.dispose();
      picture.dispose();
    });
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'pasting this device own pairing code shows a playful inline hint and stays open',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': ownCode};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, ownCode);
    await systemBack(tester);
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, ownCode);
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, ownCode);
    expect(api.claimCalls, 0);

    // iOS may emit a transient empty edit while it dismisses the paste UI.
    // The local-code guard must survive that callback until the user enters a
    // different character or uses the explicit keypad controls.
    await tester.enterText(field, '');
    await tester.pump();
    await systemBack(tester);
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'iOS paste and text-input submit of this device code stay in code entry',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': ownCode};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, ownCode);

    // iOS may deliver a text-input action after a paste from the keyboard.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(api.claimCalls, 0);
    await tester.tap(find.byKey(const ValueKey('sync_modal_back_btn')));
    await pumpSheet(tester);
    expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_code_text_field')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'), findsNothing);
    expect(api.claimCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('iOS back during a pending clipboard read stays in code entry',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);

    final clipboard = Completer<Map<String, String>?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return clipboard.future;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump();
    final pop = tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Enter pairing code'), findsOneWidget);

    clipboard.complete({'text': ownCode});
    await tester.pump(const Duration(milliseconds: 350));
    await pop;
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(api.claimCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('iOS partial text paste of this device code stays in code entry',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);

    final field = find.byKey(const ValueKey('sync_code_text_field'));
    // A physical text connection can report the pasted code in multiple
    // editing values. The first value is still a prefix of our own code.
    await tester.enterText(field, ownCode.substring(0, 4));
    await tester.pump();
    await systemBack(tester);
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(api.claimCalls, 0);
    await tester.pump(const Duration(seconds: 3));
    await systemBack(tester);
    expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'iOS empty clipboard result keeps code entry during the dismissal race',
      (tester) async {
    final engine = await openSync(tester, platform: 'ios');
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return null;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump();
    expect(capsuleLabel('Clipboard is empty'), findsOneWidget);
    await systemBack(tester);
    expect(find.text('Enter pairing code'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('own code blocks scrim dismissal of the sync sheet',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.enterText(
        find.byKey(const ValueKey('sync_code_text_field')), ownCode);
    await tester.pump();
    await tester.tapAt(const Offset(12, 40));
    await tester.pump();
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(api.claimCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'system text paste of this device own code shows the hint and stays open',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    await tester.enterText(field, ownCode);
    await tester.pump(const Duration(milliseconds: 350));
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, ownCode);
    expect(api.claimCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('same group inspection keeps the invitation and skips claim',
      (tester) async {
    final api = _SameGroupApi();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final invitation = engine.activeTicket!;
    final status = engine.status;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    await tester.enterText(input, 'A2C3-E4G5');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await pumpSheet(tester);
    expect(api.inspectCalls, 1);
    expect(api.claimCalls, 0);
    expect(await engine.hasPendingPairAttempt(), isFalse);
    expect(engine.activeTicket, same(invitation));
    expect(engine.status, status);
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, 'A2C3-E4G5');
    expect(capsuleLabel('✨ This device is already in your sync group.'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('an iOS edit echo preserves Paste feedback until a failed retry',
      (tester) async {
    final engine = await openSync(tester, platform: 'ios');
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    var clipboard = ownCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    final check = find.byKey(const ValueKey('paste_check'));
    await tester.tap(paste);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.enterText(field, '');
    await tester.enterText(field, ownCode);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(check, findsOneWidget);
    expect(find.byKey(const ValueKey('Pasted')), findsOneWidget);
    clipboard = '';
    await tester.tap(paste);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(check, findsNothing);
    expect(find.byKey(const ValueKey('Paste')), findsOneWidget);
    expect(capsuleLabel('Clipboard is empty'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'a second Paste of a different code can connect after a self paste',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    var clipboard = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
    await tester.tap(paste);
    await pumpSheet(tester);
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('Pasted')), findsOneWidget);
    clipboard = 'A2C3-E4G5';
    await tester.tap(paste);
    await pumpSheet(tester);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    expect(tester.widget<TextField>(field).controller!.text, clipboard);
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await pumpSheet(tester);
    expect(api.claimCalls, 1);
    expect(find.text('Devices (2)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'the last successful Copy stays local when the displayed ticket changes',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      if (call.method == 'Clipboard.getData') return {'text': copied};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await pumpSheet(tester);
    }

    await tap('sync_generate_code_btn');
    await tap('sync_copy_code_btn');
    expect(copied, engine.activeTicket!.displayCode);
    await tap('sync_modal_back_btn');
    api.nextCreateResult = SyncPairingTicket(
        groupId: engine.groupId,
        deviceId: engine.deviceId,
        code: 'A2C3E4G5',
        displayCode: 'A2C3-E4G5',
        qrPayload: 'epsync://v1/pair?c=A2C3E4G5',
        expiresAtMs: api.serverTimeMs + 300000,
        serverTimeMs: api.serverTimeMs);
    await engine.generatePairingCode(regenerate: true);
    await tap('sync_generate_code_btn');
    expect(engine.activeTicket!.displayCode, isNot(copied));
    await tap('sync_modal_back_btn');
    await tap('sync_enter_code_btn');
    await tap('sync_paste_code_btn');
    await tester.pump(const Duration(seconds: 3));
    await tap('sync_submit_claim_btn');
    expect(api.claimCalls, 0);
    expect(capsuleLabel('✨ You found your own code. Use it on another device.'),
        findsOneWidget);
    expect(find.text('Enter pairing code'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('pasting this device code then tapping Connect stays in entry',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, platform: 'ios', api: api);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final ownCode = engine.activeTicket!.displayCode;
    await systemBack(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': ownCode};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(api.claimCalls, 0);
    // Finishing the hint must neither navigate automatically nor trap the
    // user on this screen when they explicitly tap Back later.
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Enter pairing code'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_modal_back_btn')));
    await pumpSheet(tester);
    expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'ordinary iOS paste releases the clipboard read guard before back',
      (tester) async {
    final engine = await openSync(tester, platform: 'ios');
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return {'text': 'K7M9P2XR'};
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.widget<TextField>(input).controller!.text, 'K7M9-P2XR');
    await systemBack(tester);
    expect(find.text('Enter pairing code'), findsNothing);
    expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'invalid code clears all on delete, while HTTP failure deletes one character',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    final firstCell = find.byKey(const ValueKey('sync_code_opacity_0'));
    await tester.enterText(field, 'K7M9P2XR');
    await tester.pump();
    final settledCell = tester.getCenter(firstCell);
    final inputBounds = tester.getRect(field);
    api.nextError = const SyncApiException(
        statusCode: 404, code: 'CODE_NOT_FOUND', message: 'invalid');
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 35));
    expect(tester.getCenter(firstCell).dx, greaterThan(settledCell.dx + 1));
    expect(tester.getRect(field), inputBounds,
        reason: 'shake the boxes without moving the focused input');
    await tester.pump(const Duration(milliseconds: 350));
    expect(capsuleLabel('Invalid pairing code'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_key_delete')));
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.enterText(field, 'K7M9P2XR');
    await tester.pump();
    api.nextError = const SyncApiException(
        statusCode: 404, code: 'HTTP_404', message: 'request failed');
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(capsuleLabel('Sync request failed (404)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_key_delete')));
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text.replaceAll('-', ''),
        'K7M9P2X');
    await tester.enterText(field, 'K7M9P2XR');
    await tester.pump();
    api.nextError = const SyncApiException(
        statusCode: 410, code: 'CODE_USED', message: 'used');
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(capsuleLabel('Code already used'), findsOneWidget);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'Harmony connection animates the entered characters and uses the player loader',
      (tester) async {
    final api = _DelayedApi();
    final engine = await openSync(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.enterText(
        find.byKey(const ValueKey('sync_code_text_field')), 'K7M9P2XR');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(EpHarmonyLoadingIcon), findsOneWidget);
    final first = tester
        .widget<Opacity>(find.byKey(const ValueKey('sync_code_opacity_0')))
        .opacity;
    final later = tester
        .widget<Opacity>(find.byKey(const ValueKey('sync_code_opacity_3')))
        .opacity;
    expect(first, isNot(equals(later)));
    api.gate.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Connected · Done'), findsNothing);
    expect(find.text('Devices (2)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'peer removal confirms in the row before folding and closing the gap',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.enterText(
        find.byKey(const ValueKey('sync_code_text_field')), 'K7M9P2XR');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await pumpSheet(tester);

    api.serverDevices = [
      ...engine.devices,
      SyncDeviceSummary(
        deviceId: 'dev-c',
        deviceName: 'Pixel 9',
        platform: 'android',
        createdAtMs: api.serverTimeMs - 30000,
        lastSeenAtMs: api.serverTimeMs - 20000,
        isCurrent: false,
      ),
    ];
    await engine.refreshDevices();
    await tester.pumpAndSettle();

    final peerAction = find.byKey(const ValueKey('sync_revoke_dev-a'));
    final selfAction = find.byKey(const ValueKey('sync_leave_group_btn'));
    final sibling = find.text('Pixel 9');
    final departing = find.byWidgetPredicate((widget) =>
        widget is DeviceRowMotion &&
        widget.key == const ValueKey('dev-a') &&
        widget.onFolded != null);
    final peerRow = find.byKey(const ValueKey('dev-a'));
    final confirm = find.byKey(const ValueKey('sync_confirm_revoke_btn'));
    final cancel = find.byKey(const ValueKey('sync_cancel_revoke_btn'));
    final card = find.byKey(const ValueKey('sync_device_card'));
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final bounds = tester.getRect(surface);
    double siblingOffset() =>
        tester.getTopLeft(sibling).dy - tester.getTopLeft(card).dy;
    final siblingTop = siblingOffset();
    final rowHeight = tester.getSize(peerRow).height;
    final trashCenter = tester.getCenter(peerAction);
    DeviceTrashIcon trashIn(Finder container) => tester.widget<DeviceTrashIcon>(
        find.descendant(of: container, matching: find.byType(DeviceTrashIcon)));

    expect(trashIn(peerAction).lidProgress, 0);
    expect(trashIn(selfAction).lidProgress, 0);
    expect(find.text('Devices (3)'), findsOneWidget);

    await tester.tap(peerAction);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.revokeCalls, 0);
    expect(trashIn(peerRow).lidProgress, greaterThan(0));
    expect(trashIn(selfAction).lidProgress, 0);
    expect(tester.getSize(peerRow).height, rowHeight);
    expect(siblingOffset(), siblingTop);
    await tester.pumpAndSettle();
    expect(trashIn(confirm).semanticLabel, 'Confirm removal');
    expect(trashIn(confirm).lidProgress, closeTo(1, .01));
    expect(find.byType(AlertDialog), findsNothing);
    final cancelCenter = tester.getCenter(cancel);
    final confirmCenter = tester.getCenter(confirm);
    expect(cancelCenter.dy, closeTo(confirmCenter.dy, 1));
    expect(cancelCenter.dx, lessThan(confirmCenter.dx));
    expect(confirmCenter.dx, closeTo(trashCenter.dx, 1));
    expect(tester.getSize(peerRow).height, rowHeight);
    expect(siblingOffset(), siblingTop);

    await tester.tap(selfAction);
    await tester.pumpAndSettle();
    expect(api.revokeCalls, 0);
    expect(confirm, findsOneWidget);
    expect(trashIn(confirm).semanticLabel, 'Confirm disconnect');
    expect(trashIn(confirm).lidProgress, closeTo(1, .01));
    expect(trashIn(peerAction).lidProgress, 0);
    expect(tester.getSize(peerRow).height, rowHeight);
    expect(siblingOffset(), siblingTop);

    await tester.tap(cancel);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final closingLid = trashIn(find.byKey(const ValueKey('dev-b'))).lidProgress;
    expect(closingLid, allOf(greaterThan(0), lessThan(1)));
    expect(siblingOffset(), siblingTop);
    await tester.pumpAndSettle();
    expect(trashIn(selfAction).lidProgress, 0);
    expect(confirm, findsNothing);
    expect(api.revokeCalls, 0);

    await tester.tap(peerAction);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(trashIn(peerRow).lidProgress, allOf(greaterThan(0), lessThan(1)));
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.revokeCalls, 1);
    expect(departing, findsOneWidget);
    expect(siblingOffset(), lessThan(siblingTop));
    expect(find.text('Devices (3)'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Device removed.'), findsNothing);

    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect(departing, findsNothing);
    expect(find.text('iPhone 17'), findsNothing);
    expect(find.text('Remove iPhone 17?'), findsNothing);
    expect(find.text('Devices (2)'), findsOneWidget);
    expect(siblingOffset(), lessThan(siblingTop));
    expect(find.text('Device removed.'), findsNothing);
    expect(tester.getRect(surface).bottom, bounds.bottom);
    expect(
        bounds.height - tester.getSize(surface).height, closeTo(rowHeight, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'scanner permission failure is shown in Connect without a nested dialog',
      (tester) async {
    final engine = await openSync(tester,
        scanner: (_) async =>
            throw const SyncQrScanException('Camera access denied'));
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.tap(find.byKey(const ValueKey('sync_scan_qr_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('sync_submit_claim_btn')),
            matching: capsuleLabel('Camera access denied')),
        findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'merge confirmation stays in the sheet and cancel preserves the code',
      (tester) async {
    final api = _MergeApi();
    final engine = await openSync(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    await tester.enterText(input, 'K7M9P2XR');
    await tester.pump();
    final bounds = tester.getRect(surface);
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.byKey(const ValueKey('sync_merge_confirmation')), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.getRect(surface), bounds);
    expect(api.claimCalls, 0);
    await systemBack(tester);
    expect(find.byKey(const ValueKey('sync_merge_confirmation')), findsNothing);
    expect(tester.widget<TextField>(input).controller!.text, 'K7M9-P2XR');
    expect(api.claimCalls, 0);
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(api.claimCalls, 1);
    expect(find.text('Connected · Done'), findsNothing);
    expect(find.text('Devices (2)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'a missing inspect route reports service unavailability and retains the pairing code',
      (tester) async {
    final calls = <String>[];
    final api = HttpSyncApiClient(
      baseUrl: 'https://sync.example.test/api/sync/v1',
      client: MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        return http.Response('404 page not found\n', 404);
      }),
    );
    final engine = await openSync(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final button = find.byKey(const ValueKey('sync_submit_claim_btn'));
    await tester.enterText(input, 'K7M9P2XR');
    await tester.pump();
    final bounds = tester.getRect(input);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.descendant(
            of: button,
            matching: capsuleLabel('Pairing temporarily unavailable')),
        findsOneWidget);
    expect(capsuleLabel('Invalid pairing code'), findsNothing);
    expect(calls, ['POST /api/sync/v1/pair/inspect']);
    expect(tester.widget<TextField>(input).controller!.text, 'K7M9-P2XR');
    expect(tester.getRect(input), bounds);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('unconfigured sync explains local storage in the disabled button',
      (tester) async {
    final engine = await openSync(tester, baseUrl: '');
    final button = find.byKey(const ValueKey('sync_generate_code_btn'));
    expect(
        find.descendant(
            of: button,
            matching: capsuleLabel('Sync unavailable · Saved locally')),
        findsOneWidget);
    expect(
        tester
            .widget<ElevatedButton>(find.descendant(
                of: button, matching: find.byType(ElevatedButton)))
            .onPressed,
        isNull);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('scan cannot replace a pending QR request', (tester) async {
    final api = _MergeApi();
    var scans = 0;
    final engine = await openSync(tester, api: api, platform: 'ios',
        scanner: (_) async {
      scans++;
      return 'epsync://v1/pair?c=K7M9P2XR';
    });
    api.nextError = const SyncApiException(
        statusCode: 0, code: 'NETWORK_ERROR', message: 'offline');
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    await tester.tap(find.byKey(const ValueKey('sync_qr_to_scan_btn')));
    await pumpSheet(tester);
    expect(scans, 0);
    expect(capsuleLabel('Refresh first'), findsOneWidget);
    expect(api.inspectCalls, 0);
    expect(await engine.hasPendingPairAttempt(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('web recovery retains only the main dialog close control',
      (tester) async {
    final api = _MergeApi();
    final engine = await openSync(tester, api: api, platform: 'web');
    api.nextError = const SyncApiException(
        statusCode: 0, code: 'NETWORK_ERROR', message: 'offline');
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    expect(find.byKey(const ValueKey('sync_regenerate_code_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_modal_close_btn')), findsOneWidget);
    expect(find.text('Close'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'recovering an uncertain ticket puts errors in retry and reuses the request',
      (tester) async {
    final api = _MergeApi();
    final engine = await openSync(tester, api: api);
    api.nextError = const SyncApiException(
        statusCode: 0, code: 'NETWORK_ERROR', message: 'private diagnostics');
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final retry = find.byKey(const ValueKey('sync_regenerate_code_btn'));
    expect(
        find.descendant(
            of: retry, matching: capsuleLabel('Offline')),
        findsOneWidget);
    expect(find.text('Connection not confirmed.'), findsNothing);
    expect(find.byKey(const ValueKey('sync_qr_expiry_filter')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_display_pairing_code')), findsNothing);
    final frame = tester.getRect(retry);
    await tester.tapAt(const Offset(10, 25));
    await pumpSheet(tester);
    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await pumpSheet(tester);
    expect(find.text('Pairing code'), findsOneWidget);
    expect(capsuleLabel('Refresh'), findsOneWidget);
    expect(api.createCalls, 1);
    expect(tester.getRect(retry), frame);
    await tester.pump(const Duration(seconds: 3));
    await pumpSheet(tester);
    expect(tester.getRect(retry), frame);
    await tester.tap(retry);
    await pumpSheet(tester);
    expect(api.createCalls, 2);
    expect(
        find.descendant(
            of: retry, matching: capsuleLabel('Offline')),
        findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(tester.getRect(retry), frame);
    api.nextError = null;
    await tester.pump(const Duration(seconds: 3));
    await pumpSheet(tester);
    await tester.tap(retry);
    await pumpSheet(tester);
    expect(
        find.byKey(const ValueKey('sync_pairing_qr_widget')), findsOneWidget);
    expect(api.createCalls, 3);
    expect(await engine.hasPendingPairAttempt(), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'unknown connection checks the original attempt without another inspection',
      (tester) async {
    final api = _MergeApi();
    final engine = await openSync(tester, api: api);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.enterText(
        find.byKey(const ValueKey('sync_code_text_field')), 'K7M9P2XR');
    await tester.pump();
    api.nextError = const SyncApiException(
        statusCode: 0, code: 'NETWORK_ERROR', message: 'offline');
    final connect = find.byKey(const ValueKey('sync_submit_claim_btn'));
    await tester.tap(connect);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(connect);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.descendant(
            of: connect, matching: capsuleLabel('Connection unknown · Check')),
        findsOneWidget);
    expect(api.inspectCalls, 1);
    expect(api.claimCalls, 1);
    api.nextError = null;
    await tester.tap(connect);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(api.inspectCalls, 1,
        reason: 'recovery must reuse the existing attempt');
    expect(api.claimCalls, 2);
    expect(find.text('Connected · Done'), findsNothing);
    expect(find.text('Devices (2)'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'system back returns from both pairing pages while the scrim closes the sheet',
      (tester) async {
    final engine = await openSync(tester);
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final home = find.byKey(const ValueKey('sync_generate_code_btn'));
    await tester.tap(home);
    await pumpSheet(tester);
    expect(find.text('Pairing code'), findsOneWidget);
    await systemBack(tester);
    expect(surface, findsOneWidget);
    expect(home, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    expect(find.text('Enter pairing code'), findsOneWidget);
    await systemBack(tester);
    expect(surface, findsOneWidget);
    expect(home, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.tapAt(const Offset(12, 40));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('Connect and clipboard feedback use matching transitions',
      (tester) async {
    final engine = await openSync(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final keys = [
      const ValueKey('sync_modal_surface'),
      const ValueKey('sync_code_text_field'),
      const ValueKey('sync_paste_code_btn'),
      const ValueKey('sync_code_keypad'),
      const ValueKey('sync_submit_claim_btn'),
    ];
    final before = [for (final key in keys) tester.getRect(find.byKey(key))];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': ''};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final connectLabel = capsuleLabel('Connect');
    final errorLabel = capsuleLabel('Clipboard is empty');
    double visibilityOf(Finder label) =>
        tester.widget<StaggeredCapsuleLabel>(label).visibility!.value;

    void expectControlsInPlace() {
      for (var i = 0; i < keys.length; i++) {
        expect(tester.getRect(find.byKey(keys[i])), before[i],
            reason: 'feedback must not move ${keys[i]}');
      }
    }

    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final entering = visibilityOf(errorLabel);
    final exiting = visibilityOf(connectLabel);
    expect(entering, allOf(greaterThan(0), lessThan(1)));
    expect(exiting, allOf(greaterThan(0), lessThan(1)));
    expectControlsInPlace();

    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 120));
    expect(visibilityOf(connectLabel), closeTo(entering, .001));
    expect(visibilityOf(errorLabel), closeTo(exiting, .001));
    expectControlsInPlace();
    await tester.pump(const Duration(milliseconds: 270));
    expect(errorLabel, findsNothing);
    expect(connectLabel, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'invalid clipboard and typed characters use the connect feedback without moving controls',
      (tester) async {
    final engine = await openSync(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
    final connect = find.byKey(const ValueKey('sync_submit_claim_btn'));
    final bounds = [
      tester.getRect(input),
      tester.getRect(paste),
      tester.getRect(connect)
    ];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': 'INVALID-000'};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(paste);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.descendant(
            of: connect, matching: capsuleLabel('Invalid pairing code')),
        findsOneWidget);
    expect(tester.getRect(input), bounds[0]);
    expect(tester.getRect(paste), bounds[1]);
    expect(tester.getRect(connect), bounds[2]);
    await tester.enterText(input, 'K0');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.widget<TextField>(input).controller!.text, 'K');
    expect(
        find.descendant(
            of: connect, matching: capsuleLabel('Invalid pairing code')),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('entry content shares a center and predictable spacing',
      (tester) async {
    final engine = await openSync(tester);
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final title =
        find.descendant(of: surface, matching: find.text('Progress Sync'));
    final summary =
        find.descendant(of: surface, matching: find.textContaining(' Done'));
    expect(
        tester.getTopLeft(title).dx, closeTo(tester.getTopLeft(summary).dx, 1));
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final hint = find.text('Find it on your other device.');
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
    final keypad = find.byKey(const ValueKey('sync_code_keypad'));
    final center = tester.getCenter(input).dx;
    for (final finder in [hint, paste, keypad]) {
      expect(tester.getCenter(finder).dx, closeTo(center, 1));
    }
    expect(tester.getTopLeft(input).dy - tester.getBottomLeft(hint).dy,
        closeTo(10, 1));
    expect(tester.getTopLeft(paste).dy - tester.getBottomLeft(input).dy,
        closeTo(5, 1));
    expect(tester.getTopLeft(keypad).dy - tester.getBottomLeft(paste).dy,
        closeTo(9, 1));
    final scan = tester
        .widget<TextButton>(find.byKey(const ValueKey('sync_scan_qr_btn')));
    expect(scan.style!.overlayColor!.resolve({WidgetState.pressed}),
        Colors.transparent);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('downward drags dismiss from the QR and keypad content areas',
      (tester) async {
    final engine = await openSync(tester);
    final pill = find.byKey(const ValueKey('top_right_progress_sync_pill'));
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final qr = find.byKey(const ValueKey('sync_pairing_qr_widget'));
    expect(qr, findsOneWidget);
    await tester.dragFrom(tester.getCenter(qr), const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.tap(pill);
    await pumpSheet(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.dragFrom(
        tester.getCenter(find.byKey(const ValueKey('sync_key_2'))),
        const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'small sheets still scroll upward and ignore horizontal or short drags',
      (tester) async {
    final engine = await openSync(tester, size: const Size(320, 568));
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final showcase = find.byKey(const ValueKey('sync_showcase'));
    final enter = find.byKey(const ValueKey('sync_enter_code_btn'));
    final beforeY = tester.getTopLeft(enter).dy;
    await tester.dragFrom(tester.getCenter(showcase), const Offset(0, -180));
    await pumpSheet(tester);
    expect(tester.getTopLeft(enter).dy, lessThan(beforeY));
    await tester.dragFrom(tester.getCenter(showcase), const Offset(80, 4));
    await pumpSheet(tester);
    expect(surface, findsOneWidget);
    await tester.dragFrom(
        tester.getTopLeft(surface) + const Offset(50, 20), const Offset(0, 30));
    await pumpSheet(tester);
    expect(surface, findsOneWidget);
    await tester.ensureVisible(enter);
    await tester.tap(enter);
    await pumpSheet(tester);
    await tester.dragFrom(
        tester.getCenter(find.byKey(const ValueKey('sync_key_2'))),
        const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('web dialog preserves subview back and outside dismissal',
      (tester) async {
    final engine =
        await openSync(tester, size: const Size(1180, 800), platform: 'web');
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await systemBack(tester);
    expect(surface, findsOneWidget);
    expect(
        find.byKey(const ValueKey('sync_generate_code_btn')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    await tester.tapAt(const Offset(12, 40));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });
}

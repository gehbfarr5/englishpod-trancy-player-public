import 'dart:async';

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:englishpod_trancy/widgets/player_transport_icons.dart';
import 'package:englishpod_trancy/widgets/motion/device_row_motion.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_engine_test.dart' show FakeSyncApiClient;
import 'tesla_contract_test.dart' show FakeAudio, make;

class _DeferredPairingApi extends FakeSyncApiClient {
  Completer<void>? createGate;
  @override
  Future<SyncPairingTicket> createPairingTicket({String? bearerToken, required String deviceName, required String platform}) async {
    final gate = createGate;
    if (gate != null) await gate.future;
    return super.createPairingTicket(bearerToken: bearerToken, deviceName: deviceName, platform: platform);
  }
}

// The showcase loops indefinitely, so wait for the modal transition rather
// than asking the entire widget tree to settle while it is visible.
Future<void> pumpShowcaseTransition(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

void main() {
  for (final (platform, preference) in [
    ('ios', AppThemePreference.dark), ('ios', AppThemePreference.light),
    ('android', AppThemePreference.dark), ('android', AppThemePreference.light),
    ('harmonyos', AppThemePreference.dark), ('harmonyos', AppThemePreference.light),
  ]) {
    testWidgets('mobile sync sheet keeps its size, keypad and expired QR ($platform, ${preference.name})', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = platform == 'harmonyos' ? const Size(440, 744) : const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final player = make();
      final api = _DeferredPairingApi();
      var now = DateTime.fromMillisecondsSinceEpoch(api.serverTimeMs);
      final engine = SyncEngine(
        apiClient: api, kvStore: InMemorySyncKeyValueStore(),
        bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
        baseUrl: 'https://sync.example.test/api/sync/v1', platform: platform, defaultDeviceName: 'Test device',
        clock: () => now, pollInterval: const Duration(days: 1), heartbeatInterval: const Duration(days: 1),
      );
      await engine.initialize();
      await tester.pumpWidget(MaterialApp(home: ImmersivePlayerScreen(
        webPlayer: player, initialPreference: preference, syncEngine: engine,
        qrScanner: (_) async => null,
      )));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      final pill = find.byKey(const ValueKey('top_right_progress_sync_pill'));
      await tester.tap(pill);
      await pumpShowcaseTransition(tester);
      expect(find.byKey(const ValueKey('sync_sheet_drag_handle')), findsOneWidget);
      expect(tester.widget<Opacity>(find.descendant(of: pill, matching: find.byType(Opacity)).first).opacity, 1);
      final surface = find.byKey(const ValueKey('sync_modal_surface'));
      final originalBounds = tester.getRect(surface);
      expect(originalBounds.width, platform == 'harmonyos' ? 440 : 390);
      expect(originalBounds.height, 620);
      expect(originalBounds.bottom, tester.view.physicalSize.height);
      expect(tester.widget<Container>(find.byKey(const ValueKey('sync_showcase'))).decoration, isNull);

      final palette = preference == AppThemePreference.dark
          ? AppPalette.dark
          : AppPalette.paper;
      void expectPrimaryAccent(String key) {
        final button = tester.widget<ElevatedButton>(find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.bySubtype<ElevatedButton>(),
        ));
        expect(button.enabled, isTrue);
        expect(button.style!.backgroundColor!.resolve({}), palette.accent);
        expect(button.style!.foregroundColor!.resolve({}), palette.accentFg);
      }

      expectPrimaryAccent('sync_generate_code_btn');
      api.createGate = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('sync_qr_skeleton')), findsOneWidget);
      final loadingLabel = find.text('Generating code…');
      final labelCenter = tester.getCenter(loadingLabel);
      final labelStyle = tester.widget<Text>(loadingLabel).style;
      expect(tester.getRect(surface), originalBounds);
      api.createGate!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      final qr = find.byKey(const ValueKey('sync_pairing_qr_widget'));
      expect(qr, findsOneWidget);
      expect(tester.widget<Container>(find.byKey(const ValueKey('sync_qr_outer'))).decoration, isNull);
      expect(tester.getRect(surface), originalBounds);
      expect(find.textContaining('On your other device'), findsNothing);
      expect(find.text('Waiting for a device…'), findsOneWidget);
      final code = find.byKey(const ValueKey('sync_display_pairing_code'));
      final copy = find.byKey(const ValueKey('sync_copy_code_btn'));
      expect(tester.getTopLeft(copy).dy, greaterThan(tester.getBottomLeft(code).dy));
      final countdown = find.textContaining('Expires in');
      expect(tester.getCenter(countdown).dx, labelCenter.dx);
      expect(tester.widget<Text>(countdown).style, labelStyle);
      final initialCountdown = tester.widget<Text>(countdown).data;
      final arrival = tester.state(qr) as dynamic;
      expect(arrival.debugActiveWaveCount, 1);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.widget<Text>(countdown).data, isNot(initialCountdown));
      expect(tester.state(qr), same(arrival));
      expect(arrival.debugActiveWaveCount, 0,
          reason: 'A countdown tick must not restart the arrival');

      now = now.add(const Duration(minutes: 6));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      final refresh = find.byKey(const ValueKey('sync_regenerate_code_btn'));
      expect(qr, findsOneWidget);
      expect(refresh, findsOneWidget);
      expect(tester.getRect(qr).overlaps(tester.getRect(refresh)), isTrue);
      expect(tester.widget<InlineCopyFeedback>(copy).enabled, isFalse);
      expect(tester.getRect(surface), originalBounds);

      api.serverTimeMs += 360000;
      api.createGate = Completer<void>();
      await tester.tap(refresh);
      await tester.pump();
      expect(qr, findsNothing);
      expect(code, findsNothing);
      expect(tester.widget<InlineCopyFeedback>(copy).enabled, isFalse);
      expect(find.byKey(const ValueKey('sync_qr_skeleton')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.getRect(surface), originalBounds);
      api.createGate!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(tester.widget<InlineCopyFeedback>(copy).enabled, isTrue);
      final refreshed = tester.state(qr) as dynamic;
      expect(refreshed.debugActiveWaveCount, 1);

      await tester.tap(find.byKey(const ValueKey('sync_modal_back_btn')));
      await pumpShowcaseTransition(tester);
      await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(tester.getRect(surface), originalBounds);
      final input = find.byKey(const ValueKey('sync_code_text_field'));
      expect(tester.widget<TextField>(input).keyboardType, TextInputType.none);
      expect(find.bySemanticsLabel('2'), findsOneWidget);
      expect(find.bySemanticsLabel('2 2'), findsNothing);
      for (final character in 'K7M9P2XR'.split('')) {
        final key = find.byKey(ValueKey('sync_key_$character'));
        await tester.ensureVisible(key);
        await tester.tap(key);
        await tester.pump();
      }
      expect(tester.widget<TextField>(input).controller!.text, 'K7M9-P2XR');
      await tester.tap(find.byKey(const ValueKey('sync_key_delete')));
      await tester.pump();
      expect(tester.widget<TextField>(input).controller!.text, 'K7M9-P2X');
      final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
      expect(paste, findsOneWidget);
      expect(tester.getRect(paste).overlaps(tester.getRect(input)), isFalse);
      expect(tester.getCenter(paste).dx, closeTo(tester.getCenter(input).dx, 1));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': '2345-6789'};
        return null;
      });
      await tester.tap(paste);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('Pasted')), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, '2345-6789');
      // Let the disabled-to-active fill transition finish before sampling.
      await tester.pump(const Duration(milliseconds: 400));
      expectPrimaryAccent('sync_submit_claim_btn');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(20, 100));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sync_modal_surface')), findsNothing);

      await tester.tap(pill);
      await pumpShowcaseTransition(tester);
      await tester.drag(find.byKey(const ValueKey('sync_sheet_drag_handle')), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sync_modal_surface')), findsNothing);
      await tester.tap(pill);
      await pumpShowcaseTransition(tester);
      final pop = tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await pop;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sync_modal_surface')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
      engine.dispose();
    });
  }
  testWidgets('small mobile sheet remains usable with reduced motion', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = make();
    final engine = SyncEngine(
      apiClient: FakeSyncApiClient(), kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1', platform: 'ios',
      defaultDeviceName: 'iPhone',
    );
    await engine.initialize();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
      home: ImmersivePlayerScreen(webPlayer: player,
        initialPreference: AppThemePreference.dark, syncEngine: engine,
        qrScanner: (_) async => null),
    ));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final bounds = tester.getRect(surface);
    final enter = find.byKey(const ValueKey('sync_enter_code_btn'));
    await tester.ensureVisible(enter);
    await tester.tap(enter);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface), bounds);
    final key = find.byKey(const ValueKey('sync_key_2'));
    await tester.ensureVisible(key);
    await tester.tap(key);
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('sync_code_text_field')))
        .controller!.text, '2');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });
  testWidgets('pairing code field receives focus after the animated transition', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1180, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = make();
    final engine = SyncEngine(
      apiClient: FakeSyncApiClient(), kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1', platform: 'web',
      defaultDeviceName: 'Test Browser',
    );
    await engine.initialize();
    await tester.pumpWidget(MaterialApp(home: ImmersivePlayerScreen(
      webPlayer: player, initialPreference: AppThemePreference.dark, syncEngine: engine,
    )));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await pumpShowcaseTransition(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    final field = tester.widget<TextField>(find.byKey(const ValueKey('sync_code_text_field')));
    expect(field.focusNode?.hasFocus, isTrue);
    expect(tester.getSemantics(find.descendant(
        of: find.byKey(const ValueKey('sync_code_text_field')),
        matching: find.byType(EditableText)))
        .flagsCollection.isTextField, isTrue);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('initial sync pending enters devices and a later sync never claims again', (tester) async {
    tester.view.devicePixelRatio=1;tester.view.physicalSize=const Size(430,880);
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final player=make(),api=FakeSyncApiClient();
    final engine=SyncEngine(apiClient:api,kvStore:InMemorySyncKeyValueStore(),
      bridge:WebContractSyncBridge(player,preloadRemoteLastOpened:false),
      baseUrl:'https://sync.example.test/api/sync/v1',platform:'web',defaultDeviceName:'Browser');
    await engine.initialize();
    await tester.pumpWidget(MaterialApp(builder:(ctx,child)=>MediaQuery(
      data:MediaQuery.of(ctx).copyWith(disableAnimations:true),child:child!),
      home:ImmersivePlayerScreen(webPlayer:player,initialPreference:AppThemePreference.light,syncEngine:engine)));
    await tester.pump(const Duration(seconds:3));await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sync_code_text_field')),'K7M9P2XR');
    await tester.pump();
    api.nextPullResult=SyncPullResponse(serverTimeMs:api.serverTimeMs,serverSeq:api.serverSeq,hasMore:true,lessons:const []);
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));await tester.pumpAndSettle();
    expect(api.claimCalls,1);
    expect(find.text('Devices (2)'),findsOneWidget);
    expect(find.text('Up to date · Just now'),findsNothing);
    expect(find.text("You're all set."),findsNothing);
    api.nextPullResult=null;
    await engine.syncNow(forcePull:true);await tester.pumpAndSettle();
    expect(api.claimCalls,1);
    expect(find.text('Devices (2)'),findsOneWidget);
    expect(tester.widget<TextButton>(find.byKey(const ValueKey('sync_linked_enter_code_btn'))).focusNode?.hasFocus,isTrue);
    await tester.pumpWidget(const SizedBox.shrink());engine.dispose();
  });

  for (final pref in [AppThemePreference.dark, AppThemePreference.light]) {
    testWidgets('top-right Done pill opens compact sync modal & solo QR does not lock out pairing (${pref.name})', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(430, 880);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final player = make();
      final api = FakeSyncApiClient();
      final engine = SyncEngine(
        apiClient: api,
        kvStore: InMemorySyncKeyValueStore(),
        bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
        baseUrl: 'https://sync.example.test/api/sync/v1',
        platform: 'web',
        defaultDeviceName: 'Test Browser',
      );
      await engine.initialize();

      await tester.pumpWidget(
        MaterialApp(
          home: ImmersivePlayerScreen(
            webPlayer: player,
            initialPreference: pref,
            syncEngine: engine,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      final pill = find.byKey(const ValueKey('top_right_progress_sync_pill'));
      expect(pill, findsOneWidget);
      await tester.tap(pill);
      await pumpShowcaseTransition(tester);

      expect(find.text('Progress Sync'), findsOneWidget);
      expect(find.text('Show pairing code'), findsOneWidget);
      expect(find.byKey(const ValueKey('sync_showcase')),findsOneWidget);
      for(final platform in ['iPhone','Android','Web']){expect(find.descendant(of:find.byKey(const ValueKey('sync_showcase')),matching:find.text(platform)),findsOneWidget);}
      expect(find.descendant(of:find.byKey(const ValueKey('showcase-platform-2')),matching:find.text('Web')),findsOneWidget);
      expect(find.descendant(of:find.byKey(const ValueKey('sync_showcase')),matching:find.text('008 · A New Job')),findsNWidgets(3));
      expect(find.descendant(of:find.byKey(const ValueKey('sync_showcase')),matching:find.text('HarmonyOS')),findsNothing);
      expect(find.descendant(of:find.byKey(const ValueKey('sync_showcase')),matching:find.text('Mini Program')),findsNothing);
      expect(find.textContaining(' / '), findsWidgets);
      expect(find.text('Enter pairing code'), findsOneWidget);

      // Generate pairing code -> verifies QR widget has light quiet zone (#FAF8F5) and XXXX-XXXX code.
      await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('sync_pairing_qr_widget')), findsOneWidget);
      expect(find.byKey(const ValueKey('sync_display_pairing_code')), findsOneWidget);

      final qrContainer = tester.widget<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('sync_pairing_qr_widget')),
          matching: find.byType(Container),
        ).first,
      );
      final deco = qrContainer.decoration as BoxDecoration;
      expect(deco.color, const Color(0xFFFAF8F5));

      // Returning from solo QR (1 device, no peer scanned) must STILL show the 2-direction unlinked view.
      await tester.tap(find.byKey(const ValueKey('sync_modal_back_btn')));
      await pumpShowcaseTransition(tester);
      expect(engine.hasLinkedPeers, isFalse);
      expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('sync_generate_code_btn')), findsOneWidget);

      // M05: returning to a valid invitation reuses the original ticket.
      final createCalls=api.createCalls;
      await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
      await tester.pumpAndSettle();
      expect(api.createCalls,createCalls);
      expect(find.byKey(const ValueKey('sync_pairing_qr_widget')),findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('sync_modal_back_btn')));
      await pumpShowcaseTransition(tester);
      // Web modal keeps top-right close button.
      await tester.tap(find.byKey(const ValueKey('sync_modal_close_btn')));
      await tester.pumpAndSettle();
      expect(find.text('Progress Sync'), findsNothing);

      engine.dispose();
    });
  }

  testWidgets('8-char claim flow, Plan A linked merge entry, device revoke, leave group, and reduced motion', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(430, 880);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'web',
      defaultDeviceName: 'Tesla Web',
    );
    await engine.initialize();

    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: ImmersivePlayerScreen(
          webPlayer: player,
          initialPreference: AppThemePreference.dark,
          syncEngine: engine,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sync_paste_code_btn')),findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('sync_code_text_field')))
          .focusNode?.hasFocus,
      isTrue,
      reason: 'The pairing field must receive keyboard focus when it opens.',
    );
    await tester.enterText(
      find.byKey(const ValueKey('sync_code_text_field')),
      'k7m9p2xr',
    );
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('sync_code_text_field')))
          .controller
          ?.text,
      'K7M9-P2XR',
    );

    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pumpAndSettle();

    expect(engine.hasLinkedPeers, isTrue);
    expect(find.byKey(const ValueKey('sync_code_text_field')),findsNothing);
    expect(find.text('Connected · Done'),findsNothing);
    expect(find.byKey(const ValueKey('sync_pair_done_btn')),findsNothing);
    expect(find.text('Devices (2)'), findsOneWidget);
    expect(find.text('iPhone 17'), findsOneWidget);
    expect(find.text('Show pairing code'), findsOneWidget);
    // Already-linked Web view STILL provides manual code association CTA.
    expect(find.byKey(const ValueKey('sync_linked_enter_code_btn')), findsOneWidget);

    // Automatic sync does not expose a manual refresh control.
    api.serverDevices = engine.devices.toList();
    expect(find.byKey(const ValueKey('sync_now_btn')), findsNothing);

    final removePeer = find.byKey(const ValueKey('sync_revoke_dev-a'));
    final confirmRemove =
        find.byKey(const ValueKey('sync_confirm_revoke_btn'));
    api.nextError = const SyncApiException(
        statusCode: 503, code: 'NETWORK_ERROR', message: 'offline');
    await tester.tap(removePeer);
    await tester.pumpAndSettle();
    expect(api.revokeCalls, 0);
    await tester.tap(confirmRemove);
    await tester.pumpAndSettle();
    expect(api.revokeCalls, 1);
    expect(removePeer, findsOneWidget);
    expect(find.text('Devices (2)'), findsOneWidget);

    // With reduced motion the successful removal does not leave a folding row.
    api.nextError = null;
    await tester.tap(removePeer);
    await tester.pumpAndSettle();
    await tester.tap(confirmRemove);
    await tester.pumpAndSettle();
    expect(api.revokeCalls, 2);
    expect(removePeer, findsNothing);
    expect(find.byWidgetPredicate((widget) =>
        widget is DeviceRowMotion && widget.onFolded != null), findsNothing);
    expect(find.text('Device removed.'), findsNothing);

    // Re-add a peer to exercise disconnecting this device.
    api.serverDevices = [
      SyncDeviceSummary(
        deviceId: 'dev-a',
        deviceName: 'iPhone 17',
        platform: 'ios',
        createdAtMs: api.serverTimeMs - 5000,
        lastSeenAtMs: api.serverTimeMs - 1000,
        isCurrent: false,
      ),
      SyncDeviceSummary(
        deviceId: 'dev-b',
        deviceName: 'Tesla Web',
        platform: 'web',
        createdAtMs: api.serverTimeMs,
        lastSeenAtMs: api.serverTimeMs,
        isCurrent: true,
      ),
    ];
    await engine.refreshDevices();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('sync_leave_group_btn')));
    await tester.pumpAndSettle();
    expect(api.revokeCalls, 2);
    expect(engine.isLinked, isTrue);
    final disconnectIcon = tester.widget<DeviceTrashIcon>(
      find.descendant(of: confirmRemove, matching: find.byType(DeviceTrashIcon)),
    );
    expect(disconnectIcon.semanticLabel, 'Confirm disconnect');
    expect(disconnectIcon.lidProgress, closeTo(1, .01));
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(confirmRemove);
    await tester.pumpAndSettle();
    expect(api.revokeCalls, 3);
    expect(engine.isLinked, isFalse);
    expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_leave_group_btn')), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Device disconnected. Local progress is preserved.'),
        findsNothing);

    engine.dispose();
  });

  testWidgets('SYNC-18: Tesla dual-viewport modal open & resize never interrupts active playback', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1256, 706);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var loads = 0;
    final player = make(factory: () {
      loads++;
      return FakeAudio();
    });
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'web',
      defaultDeviceName: 'Tesla Web',
    );
    await engine.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: ImmersivePlayerScreen(
          webPlayer: player,
          initialPreference: AppThemePreference.dark,
          syncEngine: engine,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await player.open('0002', EntryIntent.library, requestPlay: true);
    await tester.pump();
    expect(player.playing, isTrue);
    final loadsBeforeModal = loads;

    // Open sync modal from top-right pill at 1256x706, resize to 773x601, then close.
    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await pumpShowcaseTransition(tester);

    tester.view.physicalSize = const Size(773, 601);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(),isNull);

    // A short viewport must still expose the pairing action without overflow.
    tester.view.physicalSize = const Size(773, 380);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(),isNull);
    expect(tester.getSize(find.byKey(const ValueKey('showcase-c2-stage'))).height,greaterThanOrEqualTo(199));
    await tester.ensureVisible(find.byKey(const ValueKey('sync_generate_code_btn')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(),isNull);

    expect(player.playing, isTrue);
    expect(loads, loadsBeforeModal);

    await tester.ensureVisible(find.byKey(const ValueKey('sync_modal_close_btn')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sync_modal_close_btn')));
    await tester.pumpAndSettle();
    expect(find.text('Progress Sync'),findsNothing);
    expect(player.playing, isTrue);
    expect(loads, loadsBeforeModal);

    engine.dispose();
  });

  testWidgets('mobile bottom sheet omits close button, supports direct scan & Plan A linked scan merge', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(430, 880);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone',
    );
    await engine.initialize();

    await tester.pumpWidget(
      MaterialApp(
        home: ImmersivePlayerScreen(
          webPlayer: player,
          initialPreference: AppThemePreference.light,
          syncEngine: engine,
          qrScanner: (_) async => 'epsync://v1/pair?c=K7M9P2XR',
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await pumpShowcaseTransition(tester);

    // Mobile sheet has NO top-right close button (dismiss via backdrop tap or drag-down).
    expect(find.byKey(const ValueKey('sync_modal_close_btn')), findsNothing);
    expect(find.text('Enter code or scan'), findsOneWidget);
    expect(find.text('Show pairing code'), findsOneWidget);
    expect(find.descendant(of:find.byKey(const ValueKey('showcase-platform-2')),matching:find.text('iPhone')),findsOneWidget);

    // B2: the scanner is available inside the code-entry view.
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sync_scan_qr_btn')));
    await tester.pumpAndSettle();

    expect(engine.hasLinkedPeers, isTrue);
    expect(api.claimCalls, 1);
    expect(find.text('Connected · Done'),findsNothing);
    expect(find.byKey(const ValueKey('sync_linked_enter_code_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_add_device_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_modal_close_btn')), findsNothing);

    // Already-linked mobile device can still tap bottom CTA to scan & smart-merge (Plan A).
    api.serverDevices = [
      SyncDeviceSummary(
        deviceId: 'dev-a',
        deviceName: 'iPhone 17',
        platform: 'ios',
        createdAtMs: api.serverTimeMs - 10000,
        lastSeenAtMs: api.serverTimeMs - 5000,
        isCurrent: false,
      ),
      SyncDeviceSummary(
        deviceId: 'dev-b',
        deviceName: 'iPhone',
        platform: 'ios',
        createdAtMs: api.serverTimeMs,
        lastSeenAtMs: api.serverTimeMs,
        isCurrent: true,
      ),
      SyncDeviceSummary(
        deviceId: 'dev-c',
        deviceName: 'iPad 10',
        platform: 'ipad',
        createdAtMs: api.serverTimeMs + 1000,
        lastSeenAtMs: api.serverTimeMs + 1000,
        isCurrent: false,
      ),
    ];
    await tester.tap(find.byKey(const ValueKey('sync_linked_enter_code_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sync_scan_qr_btn')));
    await tester.pumpAndSettle();
    expect(api.claimCalls, 2);
    expect(api.lastClaimBearerToken, 'tok-b');
    expect(find.text('Devices (3)'), findsOneWidget);

    // Dismiss mobile sheet by tapping blank backdrop above it.
    await tester.tapAt(const Offset(200, 120));
    await tester.pumpAndSettle();
    expect(find.text('Progress Sync'), findsNothing);

    engine.dispose();
  });

  testWidgets('harmonized player transport icons (Replay / General & Harmony Loading) render cleanly', (tester) async {
    for (final disableAnim in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(disableAnimations: disableAnim),
            child: child!,
          ),
          home: const Scaffold(
            body: Row(
              children: [
                EpReplayIcon(color: Colors.white),
                EpGeneralLoadingIcon(color: Colors.white),
                EpHarmonyLoadingIcon(color: Colors.white),
                EpHeroLoadingIcon(color: Colors.white, useHarmonyOverride: true),
                EpHeroLoadingIcon(color: Colors.white, useHarmonyOverride: false),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('mobile safe-area top & bottom insets clear header and WebPlayer bars cleanly', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(430, 880);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = make();
    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(
            padding: const EdgeInsets.only(top: 44, bottom: 24),
            viewPadding: const EdgeInsets.only(top: 44, bottom: 24),
          ),
          child: child!,
        ),
        home: ImmersivePlayerScreen(
          webPlayer: player,
          initialPreference: AppThemePreference.dark,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // Library title must sit strictly below top status bar inset (y >= 44).
    final titleRect = tester.getRect(find.text('EnglishPod').first);
    expect(titleRect.top, greaterThanOrEqualTo(44.0));
    expect(tester.takeException(), isNull);

    // Enter player -> _buildWebPlayer top bar & reading area must respect top & bottom insets without overflow.
    await tester.tap(find.text('START LISTENING').first);
    await tester.pumpAndSettle();

    final readRect = tester.getRect(find.byKey(const ValueKey('web_reading_area')));
    expect(readRect.top, greaterThanOrEqualTo(104.0)); // 60 + 44
    expect(readRect.bottom, lessThanOrEqualTo(880.0 - 90.0)); // 66 + 24
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

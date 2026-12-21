import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import '../test/sync_engine_test.dart' show FakeSyncApiClient;
import '../test/tesla_contract_test.dart' show make;

class _LinkedApi extends FakeSyncApiClient implements SyncPairingConsentApi {
  int inspectCalls = 0;

  @override
  Future<SyncPairingTicket> createRecoverablePairingTicket({
    String? bearerToken,
    required String deviceName,
    required String platform,
    String? attemptKey,
  }) =>
      createPairingTicket(
        bearerToken: bearerToken,
        deviceName: deviceName,
        platform: platform,
      );

  @override
  Future<SyncPairInspection> inspectPairingCode({
    String? bearerToken,
    required String code,
  }) async {
    inspectCalls++;
    return SyncPairInspection(
      kind: SyncPairKind.alreadyConnected,
      expiresAtMs: serverTimeMs + 300000,
    );
  }

  @override
  Future<SyncClaimResult> claimInspectedPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
    String? confirmation,
    String? attemptKey,
  }) =>
      claimPairingTicket(
        bearerToken: bearerToken,
        code: code,
        deviceName: deviceName,
        platform: platform,
      );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'linked iPhone Copy → Back → Paste → Connect keeps the code and shows the hint again',
      (tester) async {
    final player = make();
    final api = _LinkedApi();
    api.serverDevices = [
      for (final local in [true, false])
        SyncDeviceSummary(
          deviceId: local ? 'dev-a' : 'dev-b',
          deviceName: local ? 'iPhone 17' : 'Pura X View',
          platform: local ? 'ios' : 'harmonyos',
          createdAtMs: api.serverTimeMs - 10000,
          lastSeenAtMs: api.serverTimeMs,
          isCurrent: local,
        ),
    ];
    final store = InMemorySyncKeyValueStore();
    final group = SyncStateSnapshot(
      groupId: 'grp-1',
      deviceId: 'dev-a',
      deviceToken: 'tok-a',
      deviceName: 'iPhone 17',
      platform: 'ios',
      devices: api.serverDevices,
    );
    await store.write(kSyncStorageKey, jsonEncode(group.toJson()));
    final engine = SyncEngine(
      apiClient: api,
      kvStore: store,
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone 17',
      pollInterval: const Duration(days: 1),
      heartbeatInterval: const Duration(days: 1),
    );
    addTearDown(engine.dispose);
    await engine.initialize();
    await tester.pumpWidget(MaterialApp(
      home: ImmersivePlayerScreen(
        webPlayer: player,
        initialPreference: AppThemePreference.dark,
        syncEngine: engine,
      ),
    ));
    await tester.pump(const Duration(seconds: 3));

    Finder byKey(String key) => find.byKey(ValueKey(key));
    Future<void> tapAndWait(String key) async {
      final target = byKey(key).hitTestable();
      for (var i = 0; i < 15 && target.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(target);
      for (var i = 0; i < 7; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tapAndWait('top_right_progress_sync_pill');
    expect(find.text('Devices (2)'), findsOneWidget);
    await tapAndWait('sync_add_device_btn');
    expect(api.createCalls, 1);
    final ticket = engine.activeTicket!;
    await tapAndWait('sync_copy_code_btn');
    expect(byKey('copy_check'), findsOneWidget);
    expect((await Clipboard.getData(Clipboard.kTextPlain))?.text,
        ticket.displayCode);
    await tapAndWait('sync_modal_back_btn');
    await tapAndWait('sync_linked_enter_code_btn');

    final submit = byKey('sync_submit_claim_btn');
    final button =
        find.descendant(of: submit, matching: find.byType(ElevatedButton));
    Finder label(String text) => find.descendant(
          of: submit,
          matching: find.byWidgetPredicate(
              (w) => w is StaggeredCapsuleLabel && w.label == text),
        );
    final hint = label('✨ You found your own code. Use it on another device.');
    void expectUnchangedEntry() {
      expect(find.text('Enter pairing code'), findsOneWidget);
      expect(byKey('sync_linked_enter_code_btn'), findsNothing);
      expect(
          tester
              .widget<TextField>(byKey('sync_code_text_field'))
              .controller!
              .text,
          ticket.displayCode);
      expect(engine.groupId, group.groupId);
      expect(engine.deviceId, group.deviceId);
      expect(engine.devices.map((d) => d.deviceId),
          unorderedEquals(['dev-a', 'dev-b']));
      expect(api.inspectCalls, 0);
      expect(api.claimCalls, 0);
    }

    // Pump across native clipboard callbacks and the button's transition.
    // Finding an outgoing AnimatedSwitcher child would be a false positive.
    Future<void> waitForLabel(Finder target) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (target.evaluate().length == 1 &&
            tester
                .widget<StaggeredCapsuleLabel>(target)
                .visibility!
                .isCompleted) {
          return;
        }
      }
      fail('Timed out waiting for a fully visible button label: $target');
    }

    await tester.tap(byKey('sync_paste_code_btn').hitTestable());
    await waitForLabel(hint);
    expectUnchangedEntry();
    await waitForLabel(label('Connect'));
    expect(hint, findsNothing);
    expect(tester.widget<ElevatedButton>(button).enabled, isTrue);
    await tester.tap(button.hitTestable());
    await waitForLabel(hint);
    expectUnchangedEntry();
    await tester.pump(const Duration(seconds: 3));
    await waitForLabel(label('Connect'));
    expectUnchangedEntry();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('iOS simulator keeps pairing entry during a paste back race',
      (tester) async {
    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone simulator',
      pollInterval: const Duration(days: 1),
      heartbeatInterval: const Duration(days: 1),
    );
    await engine.initialize();

    await tester.pumpWidget(MaterialApp(
      home: ImmersivePlayerScreen(
        webPlayer: player,
        initialPreference: AppThemePreference.dark,
        syncEngine: engine,
      ),
    ));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester
        .tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await tester.pump(const Duration(milliseconds: 700));
    final ownCode = engine.activeTicket!.displayCode;

    final firstBack = tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 700));
    await firstBack;
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await tester.pump(const Duration(milliseconds: 700));

    await Clipboard.setData(ClipboardData(text: ownCode));
    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    final secondBack = tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Enter pairing code'), findsOneWidget);
    await secondBack;
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_submit_claim_btn')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_modal_back_btn')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.byKey(const ValueKey('sync_enter_code_btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_code_text_field')), findsNothing);
    expect(api.claimCalls, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('iOS simulator keeps pairing entry during native text paste',
      (tester) async {
    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone simulator',
      pollInterval: const Duration(days: 1),
      heartbeatInterval: const Duration(days: 1),
    );
    await engine.initialize();

    await tester.pumpWidget(MaterialApp(
      home: ImmersivePlayerScreen(
        webPlayer: player,
        initialPreference: AppThemePreference.dark,
        syncEngine: engine,
      ),
    ));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    await tester
        .tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await tester.pump(const Duration(milliseconds: 700));
    final ownCode = engine.activeTicket!.displayCode;
    final firstBack = tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 700));
    await firstBack;
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await tester.pump(const Duration(milliseconds: 700));

    final field = find.byKey(const ValueKey('sync_code_text_field'));
    await tester.tap(field);
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: ownCode,
        selection: TextSelection.collapsed(offset: ownCode.length),
      ),
    );
    await tester.pump();
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, ownCode);

    final back = tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 700));
    await back;
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_submit_claim_btn')), findsOneWidget);
    expect(api.claimCalls, 0);

    // Exercise the reported real-device path. Once the paste notice fades,
    // Connect must still keep a self-code local and avoid the claim API.
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.byKey(const ValueKey('sync_submit_claim_btn')));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(api.claimCalls, 0);

    await tester.enterText(field, ownCode.substring(0, 4));
    await tester.pump();
    final partialBack = tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 700));
    await partialBack;
    expect(find.text('Enter pairing code'), findsOneWidget);

    await tester.enterText(field, '');
    await Clipboard.setData(const ClipboardData(text: ''));
    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    final emptyBack = tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 700));
    await emptyBack;
    expect(find.text('Enter pairing code'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });
}

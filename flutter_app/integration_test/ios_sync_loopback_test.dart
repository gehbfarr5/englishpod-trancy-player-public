// Run ep-syncd with SYNC_DB_PATH=:memory: SYNC_LISTEN_ADDR=127.0.0.1:18787.
// Opt in on the iOS simulator with --dart-define=EP_SYNC_LOOPBACK_PORT=18787.
import 'dart:convert';
import 'dart:io';

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:englishpod_trancy/widgets/motion/inline_copy_feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/io_client.dart';
import 'package:integration_test/integration_test.dart';

import '../test/tesla_contract_test.dart' show make;

// Keep the native SSE stream, HTTP API and redirects on the test server.
// Count only the paths relevant to the assertion, never record credentials.
class _Loopback extends HttpOverrides {
  _Loopback(this.port);
  final int port;
  int inspections = 0;
  int claims = 0;
  String get baseUrl => 'http://127.0.0.1:$port/api/sync/v1';

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..findProxy = (uri) {
        if (uri.scheme != 'http' ||
            uri.host != '127.0.0.1' ||
            uri.port != port) {
          throw StateError('Only the local test server is allowed');
        }
        if (uri.path.endsWith('/pair/inspect')) inspections++;
        if (uri.path.endsWith('/pair/claim')) claims++;
        return 'DIRECT';
      };
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.hasEnvironment('EP_SYNC_LOOPBACK_PORT');
  const port = int.fromEnvironment('EP_SYNC_LOOPBACK_PORT');
  testWidgets('iOS keeps own and same-group invitations pending on ep-syncd',
      (tester) async {
    expect(port, inInclusiveRange(1, 65535));
    final local = _Loopback(port);
    await HttpOverrides.runWithHttpOverrides(
        () => _exercise(tester, local), local);
  }, skip: !enabled);
}

Future<void> _exercise(WidgetTester tester, _Loopback local) async {
  final client = IOClient();
  addTearDown(client.close);
  final api = HttpSyncApiClient(
      baseUrl: local.baseUrl,
      client: client,
      timeout: const Duration(seconds: 5));

  // Bootstrap two fresh devices through the real server, then reopen the
  // iPhone's existing membership from an isolated in-memory store.
  final peer = await api.createPairingTicket(
      deviceName: 'Test peer', platform: 'harmonyos');
  final phone = await api.claimPairingTicket(
      code: peer.code, deviceName: 'Test iPhone', platform: 'ios');
  expect(phone.groupId, peer.groupId);
  expect(phone.devices, hasLength(2));
  expect(local.claims, 1);
  final store = InMemorySyncKeyValueStore();
  final state = SyncStateSnapshot(
    groupId: phone.groupId,
    deviceId: phone.deviceId,
    deviceToken: phone.deviceToken,
    deviceName: 'Test iPhone',
    platform: 'ios',
    devices: phone.devices,
  );
  await store.write(kSyncStorageKey, jsonEncode(state.toJson()));
  final player = make();
  final engine = SyncEngine(
    apiClient: api,
    kvStore: store,
    bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
    baseUrl: local.baseUrl,
    platform: 'ios',
    defaultDeviceName: 'Test iPhone',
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

  Finder key(String id) => find.byKey(ValueKey(id));
  final field = key('sync_code_text_field');
  final submit = key('sync_submit_claim_btn');
  final button =
      find.descendant(of: submit, matching: find.byType(ElevatedButton));
  Future<void> until(String description, bool Function() ready) async {
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (ready()) return;
    }
    fail('Timed out waiting for $description');
  }

  Future<void> tap(String id) async {
    final target = key(id).hitTestable();
    await until(id, () => target.evaluate().length == 1);
    await tester.tap(target);
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> visibleLabel(String label) async {
    final target = find.descendant(
        of: submit,
        matching: find.byWidgetPredicate(
          (w) => w is StaggeredCapsuleLabel && w.label == label,
        ));
    await until(
        label,
        () =>
            target.evaluate().length == 1 &&
            tester
                .widget<StaggeredCapsuleLabel>(target)
                .visibility!
                .isCompleted);
  }

  void checkEntry(SyncPairingTicket ticket) {
    expect(find.text('Enter pairing code'), findsOneWidget);
    expect(key('sync_linked_enter_code_btn'), findsNothing);
    expect(
        tester.widget<TextField>(field).controller!.text == ticket.displayCode,
        isTrue);
    expect(engine.groupId, phone.groupId);
    expect(engine.deviceId, phone.deviceId);
    expect(engine.devices.map((d) => d.deviceId),
        unorderedEquals([phone.deviceId, peer.deviceId]));
    expect(local.claims, 1,
        reason: 'Only the initial setup should consume a ticket');
  }

  Future<void> connect(SyncPairingTicket ticket, String hint) async {
    await visibleLabel('Connect');
    checkEntry(ticket);
    expect(tester.widget<ElevatedButton>(button).enabled, isTrue);
    await tester.tap(button.hitTestable());
    await visibleLabel(hint);
    checkEntry(ticket);
    await tester.pump(const Duration(seconds: 3));
    await visibleLabel('Connect');
    checkEntry(ticket);
  }

  await tester.pump(const Duration(seconds: 3));
  await tap('top_right_progress_sync_pill');
  await tap('sync_add_device_btn');
  await until(
      'verified invitation',
      () =>
          engine.ticketVerified &&
          key('sync_copy_code_btn').hitTestable().evaluate().length == 1);
  final own = engine.activeTicket!;
  await tap('sync_copy_code_btn');
  await until(
      'Copy acknowledgement', () => key('copy_check').evaluate().isNotEmpty);
  expect(
      (await Clipboard.getData(Clipboard.kTextPlain))?.text == own.displayCode,
      isTrue);
  await tap('sync_modal_back_btn');
  await tap('sync_linked_enter_code_btn');
  await tap('sync_paste_code_btn');
  const ownHint = '✨ You found your own code. Use it on another device.';
  await visibleLabel(ownHint);
  await connect(own, ownHint);
  expect(local.inspections, 0);

  // Replace the local code without leaving or clearing the input. This must
  // clear the local-only classification and reach the non-mutating inspect API.
  final invitation = await api.createPairingTicket(
      bearerToken: peer.deviceToken!,
      deviceName: 'Test peer',
      platform: 'harmonyos');
  expect(invitation.deviceId, peer.deviceId);
  await Clipboard.setData(ClipboardData(text: invitation.displayCode));
  await tap('sync_paste_code_btn');
  await until(
      'peer code filled',
      () =>
          tester.widget<TextField>(field).controller!.text ==
          invitation.displayCode);
  await connect(invitation, '✨ This device is already in your sync group.');
  expect(local.inspections, 1);
  final ownStatus = await api.getPairingStatus(
      bearerToken: phone.deviceToken, code: own.code);
  final peerStatus = await api.getPairingStatus(
      bearerToken: peer.deviceToken!, code: invitation.code);
  expect(ownStatus.code == own.code, isTrue);
  expect(peerStatus.code == invitation.code, isTrue);
  expect(ownStatus.status, 'pending');
  expect(peerStatus.status, 'pending');
  final (_, devices) = await api.listDevices(bearerToken: phone.deviceToken);
  expect(devices.map((d) => d.deviceId),
      unorderedEquals([phone.deviceId, peer.deviceId]));
  await tester.pumpWidget(const SizedBox.shrink());
}

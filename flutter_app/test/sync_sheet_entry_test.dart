import 'dart:convert';

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:englishpod_trancy/widgets/sync/sync_progress_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_engine_test.dart' show FakeSyncApiClient;
import 'tesla_contract_test.dart' show make;

class _Devices extends FakeSyncApiClient {
  int requests = 0;

  @override
  Future<(int, List<SyncDeviceSummary>)> listDevices({
    required String bearerToken,
  }) {
    requests++;
    return super.listDevices(bearerToken: bearerToken);
  }
}

Future<SyncEngine> _launch(
  WidgetTester tester,
  _Devices api, {
  String platform = 'harmonyos',
  bool reducedMotion = false,
  bool inspectLayout = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(440, 744);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = make();
  final kv = InMemorySyncKeyValueStore();
  SyncDeviceSummary device(String id, String name) => SyncDeviceSummary(
        deviceId: id,
        deviceName: name,
        platform: id == 'here' ? platform : 'ios',
        isCurrent: id == 'here',
        createdAtMs: api.serverTimeMs,
        lastSeenAtMs: api.serverTimeMs,
      );
  final local = device('here', 'Local phone');
  final snapshot = SyncStateSnapshot(
    groupId: 'group',
    deviceId: local.deviceId,
    deviceName: local.deviceName,
    platform: platform,
    deviceToken: 'fixture',
    devices: [local, device('peer', 'Cached phone')],
  );
  api.serverDevices = [local, device('peer', 'Updated phone')];
  await kv.write(kSyncStorageKey, jsonEncode(snapshot.toJson()));
  final engine = SyncEngine(
    apiClient: api,
    kvStore: kv,
    bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
    baseUrl: 'https://sync.example.test/api/sync/v1',
    platform: platform,
    defaultDeviceName: local.deviceName,
    pollInterval: const Duration(days: 1),
    heartbeatInterval: const Duration(days: 1),
  );
  await engine.initialize();
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reducedMotion),
      child: child!,
    ),
    home: ImmersivePlayerScreen(
      webPlayer: player,
      initialPreference: AppThemePreference.dark,
      syncEngine: engine,
      qrScanner: (_) async => null,
    ),
  ));
  if (inspectLayout) {
    final cached = find.text('Cached phone', skipOffstage: false);
    for (var i = 0; i < 5 && cached.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(cached, findsOneWidget);
    expect(find.text('Cached phone'), findsNothing);
    expect(find.byKey(const ValueKey('sync_modal_surface')), findsNothing);
    expect(api.requests, 0);
    await tester.pump();
    expect(cached, findsNothing);
  }
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
  expect(engine.hasLinkedPeers, isTrue);
  expect(api.requests, 0);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });
  return engine;
}

final _pill = find.byKey(const ValueKey('top_right_progress_sync_pill'));
final _sheet = find.byKey(const ValueKey('sync_modal_surface'));

void main() {
  testWidgets('Harmony prepares cached rows once offstage without syncing',
      (tester) async {
    final api = _Devices();
    await _launch(tester, api, inspectLayout: true);
    await tester.tap(_pill);
    await tester.pump();
    expect(_sheet, findsOneWidget);
    expect(find.text('Cached phone'), findsOneWidget);
    expect(api.requests, 0);
    await tester.pumpAndSettle();
    expect(api.requests, 1);
    expect(find.text('Updated phone'), findsOneWidget);
  });

  testWidgets(
      'Harmony presents cached rows for the entire slide and refreshes once on arrival',
      (tester) async {
    final api = _Devices();
    await _launch(tester, api);
    await tester.tap(_pill);
    await tester.pump();
    final height = tester.getSize(_sheet).height;
    var y = tester.getTopLeft(_sheet).dy;
    for (var frame = 1; frame <= 16; frame++) {
      await tester.pump(const Duration(milliseconds: 20));
      expect(api.requests, 0);
      expect(find.text('Cached phone'), findsOneWidget);
      expect(tester.getSize(_sheet).height, height);
      final next = tester.getTopLeft(_sheet).dy;
      expect(next, lessThanOrEqualTo(y));
      y = next;
    }
    // First frame after the 340 ms route duration.
    await tester.pump(const Duration(milliseconds: 21));
    await tester.pump();
    expect(tester.getBottomLeft(_sheet).dy, 744);
    expect(api.requests, 1);
    expect(find.text('Updated phone'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(api.requests, 1);
  });

  testWidgets(
      'Closing a Harmony panel during entrance cancels only that refresh',
      (tester) async {
    final api = _Devices();
    await _launch(tester, api);
    await tester.tap(_pill);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(35, 65));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(api.requests, 0);
    await tester.tap(_pill);
    await tester.pumpAndSettle();
    expect(api.requests, 1);
    expect(find.text('Updated phone'), findsOneWidget);
  });

  testWidgets('Device refresh updates the pill without rebuilding the library',
      (tester) async {
    final api = _Devices();
    final engine = await _launch(tester, api);
    final library = find.byKey(const ValueKey('screen_library'));
    final surface = tester.widget(library);
    SyncStatus status() => tester
        .widget<SyncProgressPill>(find.byType(SyncProgressPill))
        .syncStatus;
    expect(status(), SyncStatus.synced);
    final linked = api.serverDevices;
    api.serverDevices = [linked.first];
    await engine.refreshDevices();
    await tester.pump();
    expect(status(), SyncStatus.unlinked);
    expect(tester.widget(library), same(surface));
    api.serverDevices = linked;
    await engine.refreshDevices();
    await tester.pump();
    expect(status(), SyncStatus.synced);
    expect(tester.widget(library), same(surface));
  });

  for (final platform in ['ios', 'android', 'harmonyos']) {
    testWidgets(
        'Immediate device refresh on $platform in the first frame (reduced motion on Harmony)',
        (tester) async {
      final api = _Devices();
      await _launch(tester, api,
          platform: platform, reducedMotion: platform == 'harmonyos');
      await tester.tap(_pill);
      await tester.pump();
      await tester.pump();
      expect(api.requests, 1);
      expect(find.text('Updated phone'), findsOneWidget);
    });
  }
}

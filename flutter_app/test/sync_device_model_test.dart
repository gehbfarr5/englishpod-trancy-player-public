import 'dart:async';
import 'dart:convert';

import 'package:englishpod_trancy/services/sync/pair_attempt_journal.dart';
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_platform_native.dart'
    as native;
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_engine_test.dart' show FakeSyncApiClient;
import 'tesla_contract_test.dart' show make;

const _model = 'HUAWEI Pura X View';
const _other = SyncDeviceSummary(
  deviceId: 'other',
  deviceName: 'HarmonyOS',
  platform: 'harmonyos',
  createdAtMs: 1,
  lastSeenAtMs: 2,
  isCurrent: false,
);

SyncDeviceSummary _self(String name,
        {String platform = 'harmonyos', String id = 'me'}) =>
    SyncDeviceSummary(
      deviceId: id,
      deviceName: name,
      platform: platform,
      createdAtMs: 1,
      lastSeenAtMs: 2,
      isCurrent: true,
    );

class _Devices extends FakeSyncApiClient implements SyncPairingConsentApi {
  final updates = <String>[];
  final requests = <(String, String, String, String?)>[];
  final entered = Completer<void>();
  Completer<void>? pending;
  bool offline = false;
  int reads = 0;
  @override
  Future<SyncPairingTicket> createRecoverablePairingTicket({
    String? bearerToken,
    required String deviceName,
    required String platform,
    String? attemptKey,
  }) {
    requests.add(('create', platform, deviceName, attemptKey));
    return createPairingTicket(
        bearerToken: bearerToken, deviceName: deviceName, platform: platform);
  }

  @override
  Future<SyncPairInspection> inspectPairingCode(
          {String? bearerToken, required String code}) async =>
      SyncPairInspection(
          kind: SyncPairKind.newConnection, expiresAtMs: serverTimeMs + 300000);

  @override
  Future<SyncClaimResult> claimInspectedPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
    String? confirmation,
    String? attemptKey,
  }) {
    requests.add(('claim', platform, deviceName, attemptKey));
    return claimPairingTicket(
        bearerToken: bearerToken,
        code: code,
        deviceName: deviceName,
        platform: platform);
  }

  @override
  Future<(int, List<SyncDeviceSummary>)> listDevices(
      {required String bearerToken}) async {
    reads++;
    return super.listDevices(bearerToken: bearerToken);
  }

  @override
  Future<(int, SyncDeviceSummary)> renameDevice(
      {required String bearerToken, required String deviceName}) async {
    updates.add(deviceName);
    if (!entered.isCompleted) entered.complete();
    await pending?.future;
    if (offline) {
      throw const SyncApiException(
          statusCode: 503, code: 'NETWORK_ERROR', message: 'offline');
    }
    final updated = _self(deviceName, platform: serverDevices.last.platform);
    serverDevices = [_other, updated];
    return (serverTimeMs, updated);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Devices api;
  late InMemorySyncKeyValueStore cache;
  setUp(() {
    api = _Devices();
    cache = InMemorySyncKeyValueStore();
  });
  Future<SyncEngine> load(
      {String model = _model, String platform = 'harmonyos'}) async {
    final player = make();
    addTearDown(player.dispose);
    final e = SyncEngine(
        apiClient: api,
        kvStore: cache,
        bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
        baseUrl: 'https://sync.example.test/api/sync/v1',
        platform: platform,
        defaultDeviceName: model);
    addTearDown(e.dispose);
    await e.initialize();
    return e;
  }

  Future<void> seed(String local,
      {String? server,
      String platform = 'harmonyos',
      bool linked = true}) async {
    api.serverDevices = [_other, _self(server ?? local, platform: platform)];
    final state = SyncStateSnapshot(
        groupId: linked ? 'group' : '',
        deviceId: linked ? 'me' : '',
        deviceToken: linked ? 'fixture' : '',
        deviceName: local,
        platform: platform,
        devices: linked ? [_other, _self(local, platform: platform)] : [],
        lastServerSeq: 14);
    await cache.write(kSyncStorageKey, jsonEncode(state.toJson()));
  }

  for (final (platform, label, model) in [
    ('harmonyos', 'HarmonyOS', _model),
    ('harmonyos', 'HarmonyOS device', _model),
    ('ios', 'iPhone', 'iPhone 16 Pro'),
    ('ipad', 'iPad', 'iPad mini (A17 Pro)'),
    ('android', 'Android', 'Google Pixel 9'),
    ('android', 'Android device', 'Samsung SM-S938B'),
  ]) {
    test('migrate only current $label once, even after reload', () async {
      await seed(label, platform: platform);
      final e = await load(platform: platform, model: model);
      await e.refreshModelIfNeeded();
      expect(e.deviceName, model);
      expect(e.devices.last.deviceName, model);
      expect(e.devices.first.deviceName, 'HarmonyOS');
      final reopened = await load(platform: platform, model: model);
      await reopened.refreshModelIfNeeded();
      expect(api.reads, 1);
      await reopened.refreshDevices();
      expect(reopened.deviceName, model);
      expect(api.updates, [model]);
      expect([
        reopened.lastServerSeq,
        api.createCalls,
        api.claimCalls,
        api.revokeCalls
      ], [
        14,
        0,
        0,
        0
      ]);
    });
  }

  test('the current server label wins over an old default, without a write',
      () async {
    await seed('HarmonyOS', server: 'HarmonyOS for work');
    final e = await load();
    await e.refreshModelIfNeeded();
    expect(e.deviceName, 'HarmonyOS for work');
    expect((await load()).deviceName, 'HarmonyOS for work');
    expect(api.updates, isEmpty);
  });

  test('model already cached on the phone fixes a stale server row', () async {
    await seed(_model, server: 'HarmonyOS');
    final e = await load();
    await e.refreshDevices();
    expect(api.updates, [_model]);
  });

  test('existing custom names and missing models never trigger an automatic rename',
      () async {
    for (final (platform, old, model) in [
      ('harmonyos', '书房的 HarmonyOS', _model),
      ('ios', 'My iPhone', 'iPhone 16'),
      ('android', 'Android', 'Android device'),
      ('ios', 'iPhone', 'iPhone'),
      ('harmonyos', 'HarmonyOS', 'unknown'),
      ('ios', 'iPhone SE', 'iPhone 16'),
      ('harmonyos', 'Android', _model),
    ]) {
      await seed(old, platform: platform);
      final e = await load(platform: platform, model: model);
      await e.refreshDevices();
      expect(e.deviceName, old);
      expect(api.updates, isEmpty);
    }
  });

  test('legacy Web names stay stored without a remote rename', () async {
    await seed('Chrome on Tesla', platform: 'web');
    final e = await load(platform: 'web');
    expect(e.deviceName, 'Web');
    await e.refreshModelIfNeeded();
    expect(api.reads, 0);
    await e.refreshDevices();
    expect(e.deviceName, 'Web');
    expect(e.deviceId, 'me');
    expect(e.lastServerSeq, 14);
    expect(api.updates, isEmpty);
    final stored = jsonDecode((await cache.read(kSyncStorageKey))!);
    expect(stored['deviceName'], 'Chrome on Tesla');
    expect(stored['deviceToken'], 'fixture');
  });

  for (final action in ['create', 'claim']) {
    test('new Web $action ignores a cached browser label', () async {
      await seed('Safari on Mac', platform: 'web', linked: false);
      final e = await load(platform: 'web');
      if (action == 'create') {
        await e.generatePairingCode();
      } else {
        await e.claimPairingCode('K7M9P2XR');
      }
      final (kind, platform, name, key) = api.requests.single;
      expect((kind, platform, name), (action, 'web', 'Web'));
      expect(key, isNotEmpty);
      expect(e.isLinked, isTrue);
    });

    test('pending Web $action replays its original name and key once', () async {
      final journal = PairAttemptJournal(cache);
      final pending = await journal.begin(
          action: action,
          callerId: '',
          deviceName: 'Chrome on Tesla',
          platform: 'web',
          code: action == 'claim' ? 'K7M9P2XR' : '');
      final e = await load(platform: 'web');
      await e.recoverPendingPairing();
      expect(api.requests.single,
          (action, 'web', 'Chrome on Tesla', pending['attemptKey']));
      expect(await journal.read(), isNull);
      expect(e.deviceName, 'Web');
      expect(e.isLinked, isTrue);
      await e.generatePairingCode(regenerate: true);
      expect(api.requests.last.$3, 'Web');
      expect(api.requests.last.$4, isNot(pending['attemptKey']));
    });
  }

  test('an explicit default-looking name stays custom across reload', () async {
    await seed('My phone');
    final e = await load();
    await e.renameCurrentDevice('HarmonyOS');
    final next = await load();
    await next.refreshModelIfNeeded();
    await next.refreshDevices();
    expect(api.updates, ['HarmonyOS']);
    expect(next.deviceName, 'HarmonyOS');
  });

  test('an old unlinked label is upgraded locally before pairing', () async {
    await seed('HarmonyOS', linked: false);
    final e = await load();
    expect(e.deviceName, _model);
    await e.refreshModelIfNeeded();
    expect(api.reads, 0);
    expect(api.updates, isEmpty);
    await seed('Travel phone', linked: false);
    expect((await load()).deviceName, 'Travel phone');
  });

  test('no rename for a mismatched or missing current row', () async {
    await seed('HarmonyOS');
    final e = await load();
    api.serverDevices = [_other, _self('HarmonyOS', id: 'wrong')];
    await e.refreshDevices();
    api.serverDevices = [_other];
    await e.refreshDevices();
    expect(api.updates, isEmpty);
  });

  test('failed automatic rename keeps the list and retries on next refresh',
      () async {
    await seed('HarmonyOS');
    final e = await load();
    api.offline = true;
    await e.refreshDevices();
    expect(e.deviceName, 'HarmonyOS');
    expect(e.devices.length, 2);
    expect(e.isLinked, isTrue);
    api.offline = false;
    await e.refreshDevices();
    expect(api.updates, [_model, _model]);
    expect(e.deviceName, _model);
  });

  test('concurrent refreshes send only one update and manual rename wins',
      () async {
    await seed('HarmonyOS');
    final e = await load();
    api.pending = Completer<void>();
    final first = e.refreshModelIfNeeded();
    await api.entered.future;
    await e.refreshDevices();
    final custom = e.renameCurrentDevice('Desk phone');
    api.pending!.complete();
    await Future.wait([first, custom]);
    expect(api.updates, [_model, 'Desk phone']);
    expect(e.deviceName, 'Desk phone');
  });

  test('late rename cannot resurrect a disconnected member', () async {
    await seed('HarmonyOS');
    final e = await load();
    api.pending = Completer<void>();
    final first = e.refreshDevices();
    await api.entered.future;
    await e.revokeDevice('me');
    api.pending!.complete();
    await first;
    expect(e.isLinked, isFalse);
    expect(e.devices, isEmpty);
    expect((await load()).isLinked, isFalse);
  });

  test(
      'native channel accepts concrete product names and falls back for unavailable hosts',
      () async {
    const channel = MethodChannel('com.englishpod.trancy/qr_scanner');
    final mock =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => mock.setMockMethodCallHandler(channel, null));
    var calls = 0;
    mock.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'deviceDisplayName');
      return '  iPhone  16 Pro ';
    });
    expect(await native.resolveSyncDeviceName('web'), 'Web');
    expect(calls, 0);
    expect(await native.resolveSyncDeviceName('ios'), 'iPhone 16 Pro');
    expect(calls, 1);
    mock.setMockMethodCallHandler(channel, (call) async => null);
    expect(await native.resolveSyncDeviceName('android'), 'Android device');
  });
}

import 'dart:convert';

import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'tesla_contract_test.dart' show make;

class FakeSyncApiClient implements SyncApiClient {
  int serverTimeMs = 1795400000000;
  int serverSeq = 0;

  SyncPairingTicket? nextCreateResult;
  SyncPairingStatus? nextStatusResult;
  SyncClaimResult? nextClaimResult;
  SyncPullResponse? nextPullResult;
  List<SyncDeviceSummary> serverDevices = [];
  List<SyncRejectedConflict> nextPushConflicts = [];
  SyncApiException? nextError;

  int createCalls = 0;
  int claimCalls = 0;
  String? lastClaimBearerToken;
  int pushCalls = 0;
  int pullCalls = 0;
  int revokeCalls = 0;
  final List<int> pushBatchSizes = [];
  final List<List<SyncLessonDelta>> pushedPayloads = [];

  @override
  Future<SyncPairingTicket> createPairingTicket({
    String? bearerToken,
    required String deviceName,
    required String platform,
  }) async {
    createCalls++;
    if (nextError != null) throw nextError!;
    return nextCreateResult ??
        SyncPairingTicket(
          groupId: 'grp-1',
          deviceId: 'dev-a',
          deviceToken: bearerToken == null ? 'tok-a' : null,
          code: 'K7M9P2XR',
          displayCode: 'K7M9-P2XR',
          qrPayload: 'epsync://v1/pair?c=K7M9P2XR',
          expiresAtMs: serverTimeMs + 300000,
          serverTimeMs: serverTimeMs,
        );
  }

  @override
  Future<SyncPairingStatus> getPairingStatus({
    required String bearerToken,
    required String code,
  }) async {
    if (nextError != null) throw nextError!;
    return nextStatusResult ??
        SyncPairingStatus(
          code: code,
          displayCode: formatDisplayPairingCode(code),
          status: 'pending',
          expiresAtMs: serverTimeMs + 300000,
          serverTimeMs: serverTimeMs,
        );
  }

  @override
  Future<SyncClaimResult> claimPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
  }) async {
    claimCalls++;
    lastClaimBearerToken = bearerToken;
    if (nextError != null) throw nextError!;
    return nextClaimResult ??
        SyncClaimResult(
          groupId: 'grp-1',
          deviceId: 'dev-b',
          deviceToken: bearerToken == null ? 'tok-b' : '',
          serverSeq: serverSeq,
          serverTimeMs: serverTimeMs,
          merged: bearerToken != null,
          devices: serverDevices.isNotEmpty
              ? serverDevices
              : [
                  SyncDeviceSummary(
                    deviceId: 'dev-a',
                    deviceName: 'iPhone 17',
                    platform: 'ios',
                    createdAtMs: serverTimeMs - 10000,
                    lastSeenAtMs: serverTimeMs - 5000,
                    isCurrent: false,
                  ),
                  SyncDeviceSummary(
                    deviceId: 'dev-b',
                    deviceName: deviceName,
                    platform: platform,
                    createdAtMs: serverTimeMs,
                    lastSeenAtMs: serverTimeMs,
                    isCurrent: true,
                  ),
                ],
        );
  }

  @override
  Future<SyncPushResponse> push({
    required String bearerToken,
    required List<SyncLessonDelta> lessons,
    SyncLastOpened? lastOpened,
  }) async {
    pushCalls++;
    if (nextError != null) throw nextError!;
    pushBatchSizes.add(lessons.length);
    pushedPayloads.add(lessons);
    serverSeq++;
    final conflicts = List<SyncRejectedConflict>.from(nextPushConflicts);
    nextPushConflicts.clear();
    final conflictIds = conflicts.map((c) => c.lessonId).toSet();
    return SyncPushResponse(
      serverTimeMs: serverTimeMs,
      serverSeq: serverSeq,
      acceptedLessons: [
        for (final l in lessons)
          if (!conflictIds.contains(l.lessonId)) l.lessonId,
      ],
      rejectedConflicts: conflicts,
      lastOpened: lastOpened != null
          ? SyncLastOpened(
              lessonId: lastOpened.lessonId,
              updatedAtMs: lastOpened.updatedAtMs,
              seq: serverSeq,
            )
          : null,
    );
  }

  @override
  Future<SyncPullResponse> pull({
    required String bearerToken,
    required int sinceSeq,
  }) async {
    pullCalls++;
    if (nextError != null) throw nextError!;
    return nextPullResult ??
        SyncPullResponse(
          serverTimeMs: serverTimeMs,
          serverSeq: serverSeq,
          hasMore: false,
          lessons: const [],
        );
  }

  @override
  Future<(int, List<SyncDeviceSummary>)> listDevices({
    required String bearerToken,
  }) async {
    if (nextError != null) throw nextError!;
    return (serverTimeMs, serverDevices);
  }

  @override
  Future<(int, SyncDeviceSummary)> renameDevice({
    required String bearerToken,
    required String deviceName,
  }) async {
    if (nextError != null) throw nextError!;
    final updated = SyncDeviceSummary(
      deviceId: 'dev-b',
      deviceName: deviceName,
      platform: 'web',
      createdAtMs: serverTimeMs - 1000,
      lastSeenAtMs: serverTimeMs,
      isCurrent: true,
    );
    serverDevices = [
      for (final d in serverDevices) d.isCurrent ? updated : d,
    ];
    return (serverTimeMs, updated);
  }

  @override
  Future<int> revokeDevice({
    required String bearerToken,
    required String deviceId,
  }) async {
    revokeCalls++;
    if (nextError != null) throw nextError!;
    serverDevices = serverDevices.where((d) => d.deviceId != deviceId).toList();
    return serverTimeMs;
  }
}

Future<InMemorySyncKeyValueStore> _linkedStore() async {
  final kv = InMemorySyncKeyValueStore();
  final state = SyncStateSnapshot(
    groupId: 'group',
    deviceId: 'phone',
    deviceToken: 'test',
    lastServerSeq: 5,
    lastEtag: '"5"',
    trackBaseSeq: {'0014:pb': 5},
  );
  await kv.write(kSyncStorageKey, jsonEncode(state.toJson()));
  return kv;
}

Future<SyncEngine> _linkedMobile(
  Future<http.Response> Function(http.Request) respond, {
  required Future<void> Function(List<SyncLessonDelta>, SyncLastOpened?) apply,
}) async {
  const base = 'https://sync.example.test/api/sync/v1';
  final kv = await _linkedStore();
  final engine = SyncEngine(
    apiClient: HttpSyncApiClient(baseUrl: base, client: MockClient(respond)),
    kvStore: kv,
    bridge: NativeProgressSyncBridge(
      onExportSnapshot: (_) => {},
      onExportLastOpened: () => null,
      onCurrentActivePlayback: () => null,
      onApplyRemote: apply,
    ),
    baseUrl: base,
    platform: 'ios',
    defaultDeviceName: 'iPhone',
    // Distinct input events can share the same millisecond.
    clock: () => DateTime.fromMillisecondsSinceEpoch(1795400000000),
    seekDebounce: const Duration(hours: 1),
  );
  addTearDown(engine.dispose);
  await engine.initialize();
  return engine;
}

void _seek(SyncEngine engine, int ms, {String track = 'pb'}) {
  engine.recordLocalCommit(
    lessonId: '0014',
    track: track,
    positionMs: ms,
    trigger: SyncCommitTrigger.userSeek,
  );
}

void main() {
  testWidgets('paused seeks upload only the last position after two seconds',
      (tester) async {
    final api = FakeSyncApiClient()..serverSeq = 5;
    final engine = SyncEngine(
      apiClient: api,
      kvStore: await _linkedStore(),
      bridge: NativeProgressSyncBridge(
        onExportSnapshot: (_) => {},
        onExportLastOpened: () => null,
        onCurrentActivePlayback: () => null,
        onApplyRemote: (_, __) async {},
      ),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone',
      clock: tester.binding.clock.now,
    );
    addTearDown(engine.dispose);
    await engine.initialize();

    _seek(engine, 114000);
    await tester.pump(const Duration(seconds: 1));
    _seek(engine, 32000);
    await tester.pump(const Duration(milliseconds: 1999));
    expect(api.pushCalls, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.pushedPayloads.single.single.pb?.positionMs, 32000);
    expect(engine.pendingCount, 0);

    _seek(engine, 67000);
    await tester.pump(const Duration(seconds: 2));
    expect(api.pushCalls, 2);
    expect(api.pushedPayloads.last.single.pb?.positionMs, 67000);
    expect(engine.pendingCount, 0);

    engine.recordLocalCommit(
      lessonId: '0014',
      track: 'pb',
      positionMs: 38000,
      trigger: SyncCommitTrigger.pause,
    );
    await tester.pump();
    expect(api.pushCalls, 3);
    expect(api.pushedPayloads.last.single.pb?.positionMs, 38000);
    expect(engine.pendingCount, 0);
  });

  test(
      'sync acknowledgement preserves a newer rewind and anchor in the same millisecond',
      () async {
    late final SyncEngine engine;
    final writes = <Map<String, dynamic>>[];
    final applied = <SyncLessonDelta>[];
    final anchors = <String>[];
    engine = await _linkedMobile((request) async {
      writes.add(jsonDecode(request.body) as Map<String, dynamic>);
      if (writes.length == 1) {
        _seek(engine, 0);
        engine.recordLocalLastOpened('0015');
        return http.Response(
            jsonEncode({
              'serverSeq': 6,
              'acceptedLessons': ['0014'],
              'lastOpened': {'lessonId': '0014', 'seq': 6},
              'lessons': [
                {
                  'lessonId': '0014',
                  'pb': {'positionMs': 113000, 'seq': 6},
                  'dg': {'positionMs': 20000, 'seq': 6},
                },
              ],
            }),
            200);
      }
      return http.Response('{"serverSeq":7,"acceptedLessons":["0014"]}', 200);
    }, apply: (lessons, anchor) async {
      applied.addAll(lessons);
      if (anchor != null) anchors.add(anchor.lessonId);
    });
    _seek(engine, 113000);
    _seek(engine, 20000, track: 'dg');
    engine.recordLocalLastOpened('0014');

    await engine.syncNow();
    expect(engine.pendingCount, 2);
    expect(applied.where((item) => item.pb != null), isEmpty);
    expect(anchors, isEmpty);
    await engine.flushPending();
    final sent = writes.last['lessons'].single;
    expect(sent['pb']['positionMs'], 0);
    expect(sent['pb']['baseSeq'], 6);
    expect(sent.containsKey('dg'), isFalse);
    expect(writes.last['lastOpened']['lessonId'], '0015');
    expect(writes.last['lastOpened']['baseSeq'], 6);
    expect(engine.pendingCount, 0);
  });

  test('a conflict for a previous PB push cannot erase a subsequent local seek',
      () async {
    late final SyncEngine engine;
    final writes = <Map<String, dynamic>>[];
    final applied = <SyncLessonDelta>[];
    engine = await _linkedMobile((request) async {
      writes.add(jsonDecode(request.body) as Map<String, dynamic>);
      if (writes.length == 1) {
        _seek(engine, 450);
        // The server can accept DG while rejecting PB in the same lesson.
        return http.Response(
            jsonEncode({
              'serverSeq': 7,
              'acceptedLessons': ['0014'],
              'rejectedConflicts': [
                {
                  'lessonId': '0014',
                  'track': 'pb',
                  'serverTrack': {'positionMs': 38000, 'seq': 6},
                },
              ],
            }),
            200);
      }
      return http.Response('{"serverSeq":8,"acceptedLessons":["0014"]}', 200);
    }, apply: (lessons, _) async => applied.addAll(lessons));
    _seek(engine, 113000);
    _seek(engine, 20000, track: 'dg');

    await engine.flushPending();
    expect(engine.pendingCount, 1);
    expect(applied, isEmpty);
    await engine.flushPending();
    final sent = writes.last['lessons'].single;
    expect(sent['pb']['positionMs'], 450);
    // The later edit had not observed the competing remote position.
    expect(sent['pb']['baseSeq'], 5);
    expect(sent.containsKey('dg'), isFalse);
    expect(engine.pendingCount, 0);
  });

  test('an unchanged PB and our own DG ack do not move the playhead', () async {
    final applied = <SyncLessonDelta>[];
    var requests = 0;
    final engine = await _linkedMobile((request) async {
      requests++;
      return http.Response(
          jsonEncode({
            'serverSeq': 6,
            'acceptedLessons': ['0014'],
            'lessons': [
              {
                'lessonId': '0014',
                'pb': {'positionMs': 113000, 'seq': 5},
                'dg': {'positionMs': 22000, 'seq': 6},
              },
            ],
          }),
          200);
    }, apply: (lessons, _) async => applied.addAll(lessons));
    _seek(engine, 22000, track: 'dg');
    final pending = engine.syncNow();
    expect(identical(pending, engine.pendingSync), isTrue);
    await engine.pendingSync;
    expect(engine.pendingSync, isNull);
    expect(requests, 1);
    expect(applied, isEmpty);
    expect(engine.lastServerSeq, 6);
    expect(engine.pendingCount, 0);
  });

  for (final pull in [false, true]) {
    test('a rejected rewind yields to the server once (combined pull: $pull)',
        () async {
      final applied = <SyncLessonDelta>[];
      final engine = await _linkedMobile((request) async {
        const winner = {'positionMs': 38000, 'seq': 6};
        return http.Response(
            jsonEncode({
              'serverSeq': 6,
              'rejectedConflicts': [
                {'lessonId': '0014', 'track': 'pb', 'serverTrack': winner},
              ],
              if (pull)
                'lessons': [
                  {'lessonId': '0014', 'pb': winner},
                ],
            }),
            200);
      }, apply: (lessons, _) async => applied.addAll(lessons));
      _seek(engine, 30000);
      await engine.syncNow(forcePull: pull);
      expect(applied.single.pb?.positionMs, 38000);
      expect(engine.pendingCount, 0);
    });
  }

  test('automatic pause uploads retain offline edits until retry', () async {
    final requests = <Map<String, dynamic>>[];
    final engine = await _linkedMobile((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      if (requests.length == 1) {
        return http.Response('{"error":{"code":"NETWORK_ERROR"}}', 503);
      }
      return http.Response('{"serverSeq":6,"acceptedLessons":["0014"]}', 200);
    }, apply: (_, __) async {});
    engine.recordLocalCommit(
      lessonId: '0014',
      track: 'pb',
      positionMs: 38000,
      trigger: SyncCommitTrigger.pause,
    );
    // Automatic uploads have no awaiting UI. Let any uncaught error surface.
    await Future<void>.delayed(Duration.zero);
    expect(engine.pendingSync, isNull);
    expect(engine.status, SyncStatus.pendingOffline);
    expect(engine.errorCode, 'NETWORK_ERROR');
    expect(engine.pendingCount, 1);
    await engine.flushPending();
    expect(requests.last, requests.first);
    expect(engine.pendingCount, 0);
  });

  test('a failed bridge write must not acknowledge the ETag before retry',
      () async {
    var attempts = 0;
    final tags = <String?>[];
    final engine = await _linkedMobile((request) async {
      final tag = request.headers['if-none-match'];
      tags.add(tag);
      if (tag == '"6"') return http.Response('', 304);
      return http.Response(
        '{"serverSeq":6,"lessons":[{"lessonId":"0014","pb":{"positionMs":38000,"seq":6}}]}',
        200,
        headers: {'etag': '"6"'},
      );
    }, apply: (lessons, _) async {
      if (++attempts == 1) throw StateError('progress storage failed');
      expect(lessons.single.pb?.positionMs, 38000);
    });
    await expectLater(engine.syncNow(), throwsStateError);
    expect(engine.lastServerSeq, 5);
    await engine.syncNow();
    expect(tags, ['"5"', '"5"']);
    expect(attempts, 2);
    expect(engine.lastServerSeq, 6);
  });

  test('pull overlaps a PB edit without suppressing DG or completion',
      () async {
    late final SyncEngine engine;
    final applied = <SyncLessonDelta>[];
    engine = await _linkedMobile((request) async {
      _seek(engine, 35000);
      return http.Response(
          jsonEncode({
            'serverSeq': 6,
            'lessons': [
              {
                'lessonId': '0014',
                'lessonCompleted': true,
                'pb': {'positionMs': 113000, 'seq': 6},
                'dg': {'positionMs': 22000, 'seq': 6},
              },
            ],
          }),
          200);
    }, apply: (lessons, _) async => applied.addAll(lessons));

    await engine.syncNow();
    expect(applied.single.pb, isNull);
    expect(applied.single.dg?.positionMs, 22000);
    expect(applied.single.lessonCompleted, isTrue);
    expect(engine.pendingCount, 1);
  });

  test(
      'M01 manual sync coalesces, verifies a new remote pass, and never succeeds on failure or revocation',
      () async {
    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
        apiClient: api,
        kvStore: InMemorySyncKeyValueStore(),
        bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
        baseUrl: 'https://sync.example.test/api/sync/v1',
        platform: 'web',
        defaultDeviceName: 'Browser');
    await engine.initialize();
    expect(await engine.manualSyncNow(), ManualSyncResult.disconnected);
    await engine.claimPairingCode('K7M9P2XR');
    final before = api.pullCalls;
    final first = engine.manualSyncNow();
    final duplicate = engine.manualSyncNow();
    expect(identical(first, duplicate), isTrue);
    expect(await first, ManualSyncResult.success);
    expect(api.pullCalls, before + 1);
    api.nextPullResult = SyncPullResponse(
        serverTimeMs: api.serverTimeMs,
        serverSeq: api.serverSeq,
        hasMore: true,
        lessons: const []);
    expect(await engine.manualSyncNow(), ManualSyncResult.error);
    expect(engine.remoteChecked, isFalse);
    api.nextPullResult = null;
    api.nextError = const SyncApiException(
        statusCode: 503, code: 'NETWORK_ERROR', message: 'offline');
    expect(await engine.manualSyncNow(), ManualSyncResult.offline);
    api.nextError = const SyncApiException(
        statusCode: 401, code: 'DEVICE_REVOKED', message: 'revoked');
    expect(await engine.manualSyncNow(), ManualSyncResult.disconnected);
    engine.dispose();
    player.dispose();
  });
  test('own live pairing code stays local and never claims itself', () async {
    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'harmonyos',
      defaultDeviceName: 'Pura X View',
    );
    await engine.initialize();
    final ticket = await engine.generatePairingCode();
    expect(engine.isCurrentDevicePairingCode(ticket.displayCode), isTrue);
    expect(
        engine.isCurrentDevicePairingCode(ticket.code.toLowerCase()), isTrue);
    expect(engine.isCurrentDevicePairingCode('A2C3-E4G5'), isFalse);
    await expectLater(
      engine.claimPairingCode(ticket.displayCode),
      throwsA(isA<SyncApiException>()
          .having((e) => e.code, 'code', 'OWN_PAIRING_CODE')),
    );
    expect(api.claimCalls, 0);
    expect(engine.activeTicket?.code, ticket.code);
    expect(engine.isLinked, isTrue);
    engine.dispose();
    player.dispose();
  });

  test('own pairing code survives a sync engine recreation', () async {
    final store = InMemorySyncKeyValueStore();
    final api = FakeSyncApiClient();
    final firstPlayer = make();
    final first = SyncEngine(
      apiClient: api,
      kvStore: store,
      bridge:
          WebContractSyncBridge(firstPlayer, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone',
    );
    await first.initialize();
    final ticket = await first.generatePairingCode();
    first.dispose();
    firstPlayer.dispose();

    final secondPlayer = make();
    final second = SyncEngine(
      apiClient: api,
      kvStore: store,
      bridge:
          WebContractSyncBridge(secondPlayer, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone',
    );
    await second.initialize();
    expect(second.isCurrentDevicePairingCode(ticket.displayCode), isTrue);
    await expectLater(
      second.claimPairingCode(ticket.displayCode),
      throwsA(isA<SyncApiException>()
          .having((e) => e.code, 'code', 'OWN_PAIRING_CODE')),
    );
    expect(api.claimCalls, 0);
    second.dispose();
    secondPlayer.dispose();
  });

  test('own pairing code remains local when the ticket omits device id',
      () async {
    final player = make();
    final api = FakeSyncApiClient()
      ..nextCreateResult = const SyncPairingTicket(
        groupId: 'grp-1',
        deviceId: '',
        deviceToken: 'tok-a',
        code: 'K7M9P2XR',
        displayCode: 'K7M9-P2XR',
        qrPayload: 'epsync://v1/pair?c=K7M9P2XR',
        expiresAtMs: 1795400300000,
        serverTimeMs: 1795400000000,
      );
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone',
    );
    await engine.initialize();
    final ticket = await engine.generatePairingCode();
    expect(engine.isCurrentDevicePairingCode(ticket.displayCode), isTrue);
    await expectLater(
      engine.claimPairingCode(ticket.displayCode),
      throwsA(isA<SyncApiException>()
          .having((e) => e.code, 'code', 'OWN_PAIRING_CODE')),
    );
    expect(api.claimCalls, 0);
    engine.dispose();
    player.dispose();
  });

  test('pairing code normalization, formatting, and 335-lesson whitelist', () {
    var validCount = 0;
    for (var i = 1; i <= 365; i++) {
      final id = i.toString().padLeft(4, '0');
      if (isValidCanonicalLessonId(id)) validCount++;
    }
    expect(validCount, 335);
    expect(isValidCanonicalLessonId('0001'), isTrue);
    expect(isValidCanonicalLessonId('0120'), isTrue);
    expect(isValidCanonicalLessonId('0121'), isFalse);
    expect(isValidCanonicalLessonId('0150'), isFalse);
    expect(isValidCanonicalLessonId('0151'), isTrue);
    expect(isValidCanonicalLessonId('0365'), isTrue);
    expect(isValidCanonicalLessonId('0366'), isFalse);

    expect(normalizePairingCode('k7m9-p2xr'), 'K7M9P2XR');
    expect(
      normalizePairingCode('epsync://v1/pair?c=K7M9P2XR'),
      'K7M9P2XR',
    );
    expect(normalizePairingCode('K7M0P2XR'), isNull); // forbidden '0'
    expect(normalizePairingCode('K7MOP2XR'), isNull); // forbidden 'O'
    expect(normalizePairingCode('K7M1P2XR'), isNull); // forbidden '1'
    expect(normalizePairingCode('K7MIP2XR'), isNull); // forbidden 'I'
    expect(normalizePairingCode('K7MLP2XR'), isNull); // forbidden 'L'
    expect(formatDisplayPairingCode('K7M9P2XR'), 'K7M9-P2XR');
  });

  test(
      'claimPairingCode batches >80 lessons, merges pull, and supports Plan A smart merge',
      () async {
    final player = make();
    player.lessons = [
      for (var i = 1; i <= 120; i++)
        LessonSummary.fromJson({'lesson_id': i.toString().padLeft(4, '0')}),
    ];
    for (var i = 1; i <= 95; i++) {
      final id = i.toString().padLeft(4, '0');
      player.record(id).tracks['pb']!.position = 42.0;
      player.record(id).tracks['pb']!.duration = 100.0;
    }
    player.record('0001').completed = true;
    player.lastOpened = '0050';

    final api = FakeSyncApiClient();
    api.nextPullResult = SyncPullResponse(
      serverTimeMs: api.serverTimeMs,
      serverSeq: 5,
      hasMore: false,
      lastOpened: const SyncLastOpened(
        lessonId: '0110',
        updatedAtMs: 1795400001000,
        seq: 5,
      ),
      lessons: [
        const SyncLessonDelta(
          lessonId: '0110',
          lessonCompleted: true,
          pb: SyncTrackPoint(
            positionMs: 88000,
            durationMs: 100000,
            updatedAtMs: 1795400001000,
            seq: 5,
          ),
          seq: 5,
        ),
        // Remote says lessonCompleted=false for 0001; local monotonic true must survive!
        const SyncLessonDelta(
          lessonId: '0001',
          lessonCompleted: false,
          pb: SyncTrackPoint(
            positionMs: 15000,
            durationMs: 100000,
            updatedAtMs: 1795400002000,
            seq: 5,
          ),
          seq: 5,
        ),
      ],
    );

    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'web',
      defaultDeviceName: 'Tesla Web',
    );
    await engine.initialize();
    expect(engine.isLinked, isFalse);

    await engine.claimPairingCode('K7M9-P2XR');
    expect(engine.isLinked, isTrue);
    expect(engine.status, SyncStatus.synced);
    // v2.0 raises single-batch cap to 335 lessons (eliminates 5-RTT chunking).
    expect(api.pushBatchSizes, [95]);
    expect(api.pullCalls, 1);

    // Monotonic completion preserved & remote 0110 merged.
    expect(player.record('0001').completed, isTrue);
    expect(player.record('0001').tracks['pb']!.position, 15.0);
    expect(player.record('0110').completed, isTrue);
    expect(player.record('0110').tracks['pb']!.position, 88.0);
    expect(player.lastOpened, '0110');

    // Plan A smart merge: already-linked device sends its existing bearer token and merges into 3-device group.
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
        deviceName: 'Tesla Web',
        platform: 'web',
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
    final mergeRes = await engine.claimPairingCode('A2C3-E4G5');
    expect(mergeRes.merged, isTrue);
    expect(api.lastClaimBearerToken, 'tok-b');
    expect(engine.devices.length, 3);
    expect(engine.hasLinkedPeers, isTrue);

    engine.dispose();
    player.dispose();
  });

  test(
      'active playback guard, uncommitted 00:00 protection, 45s heartbeat, and revocation preserve local data',
      () async {
    var clockNow = DateTime.fromMillisecondsSinceEpoch(1795400000000);
    final player = make();
    player.record('0001').tracks['pb']!.position = 30.0;
    player.record('0001').tracks['pb']!.duration = 100.0;

    final api = FakeSyncApiClient();
    final kv = InMemorySyncKeyValueStore();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: kv,
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'web',
      defaultDeviceName: 'Web',
      clock: () => clockNow,
    );
    player.onSyncCommit =
        (lessonId, track, posSec, durSec, completed, trigger) {
      engine.recordLocalCommit(
        lessonId: lessonId,
        track: track,
        positionMs: (posSec * 1000).round(),
        durationMs: durSec > 0 ? (durSec * 1000).round() : null,
        lessonCompleted: completed,
        trigger: switch (trigger) {
          'pause' => SyncCommitTrigger.pause,
          'seek' => SyncCommitTrigger.userSeek,
          'complete' => SyncCommitTrigger.completion,
          'switch' => SyncCommitTrigger.lessonSwitch,
          'background' => SyncCommitTrigger.appBackground,
          _ => SyncCommitTrigger.periodic,
        },
      );
    };

    await engine.initialize();
    await engine.generatePairingCode();
    engine.stopPairingPoll();

    final baselinePushes = api.pushCalls;

    // Open 0001 & play; periodic tick throttled for 45s.
    await player.open('0001', EntryIntent.library, requestPlay: true);
    player.tick(34.0); // clears pendingZero
    expect(api.pushCalls, baselinePushes); // <45s, not pushed yet

    // While actively playing (0001, pb), remote pull tries to jump 0001 pb to 90s and 0002 pb to 55s.
    api.nextPullResult = SyncPullResponse(
      serverTimeMs: clockNow.millisecondsSinceEpoch,
      serverSeq: 9,
      hasMore: false,
      lessons: const [
        SyncLessonDelta(
          lessonId: '0001',
          lessonCompleted: false,
          pb: SyncTrackPoint(
            positionMs: 90000,
            durationMs: 100000,
            updatedAtMs: 1795400005000,
            seq: 9,
          ),
          seq: 9,
        ),
        SyncLessonDelta(
          lessonId: '0002',
          lessonCompleted: false,
          pb: SyncTrackPoint(
            positionMs: 55000,
            durationMs: 100000,
            updatedAtMs: 1795400005000,
            seq: 9,
          ),
          seq: 9,
        ),
      ],
    );
    await engine.syncNow(forcePull: true);
    // 0001 pb live position must NOT be disrupted, while 0002 pb updates silently.
    expect(player.position, 34.0);
    expect(player.record('0002').tracks['pb']!.position, 55.0);

    // Manual nav to 0002 sets pendingZero=true; exiting without playing must NOT push 00:00!
    final pushesBeforeManualNav = api.pushCalls;
    await player.navigate(1); // 0002 at 00:00 (uncommitted)
    await player.navigate(-1); // switch away without playing 0002
    await Future<void>.delayed(Duration.zero);
    // Any push from switch only contains 0001, never 0002=0.
    for (final batch in api.pushedPayloads.skip(pushesBeforeManualNav)) {
      for (final item in batch) {
        if (item.lessonId == '0002') {
          expect(item.pb?.positionMs ?? 55000, isNot(0));
        }
      }
    }

    // Advance clock past 45s -> periodic tick triggers heartbeat push.
    clockNow = clockNow.add(const Duration(seconds: 50));
    player.tick(38.0);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(api.pushCalls, greaterThan(pushesBeforeManualNav));

    // Server returns 401 DEVICE_REVOKED -> credentials cleared, local progress kept intact!
    api.nextError = const SyncApiException(
      statusCode: 401,
      code: 'DEVICE_REVOKED',
      message: 'revoked',
    );
    await engine.syncNow(forcePull: true);
    expect(engine.isLinked, isFalse);
    expect(engine.status, SyncStatus.revoked);
    expect(player.record('0002').tracks['pb']!.position, 55.0);

    engine.dispose();
    player.dispose();
  });

  test('pairing poll transitions to consumed and pulls remote data', () async {
    final player = make();
    final api = FakeSyncApiClient();
    final engine = SyncEngine(
      apiClient: api,
      kvStore: InMemorySyncKeyValueStore(),
      bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
      baseUrl: 'https://sync.example.test/api/sync/v1',
      platform: 'ios',
      defaultDeviceName: 'iPhone',
      pollInterval: const Duration(milliseconds: 20),
    );
    await engine.initialize();

    api.nextStatusResult = SyncPairingStatus(
      code: 'K7M9P2XR',
      displayCode: 'K7M9-P2XR',
      status: 'consumed',
      expiresAtMs: api.serverTimeMs + 300000,
      serverTimeMs: api.serverTimeMs,
      claimedDeviceId: 'dev-b',
      claimedDeviceName: 'Tesla Web',
      claimedPlatform: 'web',
    );
    await engine.generatePairingCode();
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(engine.lastPairingStatus?.status, 'consumed');
    expect(engine.statusMessage, 'Device connected: Web');
    expect(api.pullCalls, greaterThanOrEqualTo(1));

    engine.dispose();
    player.dispose();
  });
}

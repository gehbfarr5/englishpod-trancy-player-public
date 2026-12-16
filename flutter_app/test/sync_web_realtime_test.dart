import 'dart:async';
import 'dart:convert';

import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_sse_client_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('long poll notices membership changes without a progress update',
      () async {
    final requests = <Uri>[];
    final events = <SyncRealtimeEvent>[];
    final changed = Completer<void>();
    final pending = Completer<http.Response>();
    final mock = MockClient((request) async {
      requests.add(request.url);
      if (requests.length > 2) return pending.future;
      return http.Response(
          jsonEncode({
            'serverSeq': 4,
            'devicesRev': requests.length,
            'groupId': 'group-a'
          }),
          200);
    });
    final client = SyncSseClient(
        baseUrl: 'https://sync.example.test/api/sync/v1',
        bearerToken: 'example',
        currentServerSeq: () => 4,
        currentDevicesRev: () => 1,
        currentGroupId: () => 'group-a',
        clientFactory: () => mock,
        onEvent: (event) {
          events.add(event);
          if (event.type == 'devices_changed' && !changed.isCompleted) {
            changed.complete();
          }
        });
    client.start();
    await changed.future.timeout(const Duration(seconds: 2));
    expect(events.map((event) => event.type),
        containsAllInOrder(['connected', 'devices_changed']));
    expect(events.last.devicesRev, 2);
    expect(requests.first.queryParameters['since_devices_rev'], '1');
    expect(requests.first.queryParameters['since_group_id'], 'group-a');
    client.close();
    pending.complete(http.Response('', 304));
  });

  testWidgets('each applied revision restores normal long-poll cadence',
      (tester) async {
    var seq = 41;
    var rev = 1;
    final observed = <String>[];
    final started = tester.binding.clock.now();
    final requested = <int>[];
    final client = SyncSseClient(
      baseUrl: 'https://sync.example.test/api/sync/v1',
      bearerToken: 'example',
      currentServerSeq: () => seq,
      currentDevicesRev: () => rev,
      currentGroupId: () => 'group-a',
      clientFactory: () => MockClient((request) async {
        requested.add(tester.binding.clock.now().difference(started).inSeconds);
        final membershipOnly = requested.length == 3 || requested.length == 4;
        return _reply(
            membershipOnly ? seq : seq + 1, membershipOnly ? rev + 1 : rev);
      }),
      onEvent: (event) {
        if (event.type == 'connected') return;
        // Reconciliation finishes after the notification, never inline.
        Timer(const Duration(milliseconds: 200), () {
          if (event.type == 'progress_updated') seq = event.serverSeq;
          rev = event.devicesRev;
          observed.add('$seq/$rev');
        });
      },
    );
    client.start();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 6500));
    client.close();
    await tester.pump(const Duration(seconds: 35));
    expect(requested, [0, 1, 2, 3, 4, 5, 6]);
    expect(observed, ['42/1', '43/1', '43/2', '43/3', '44/3', '45/3', '46/3']);
  });

  testWidgets('a stalled cursor backs off and a late merge wakes the next poll',
      (tester) async {
    var seq = 41;
    final requested = <int>[];
    final started = tester.binding.clock.now();
    final client = SyncSseClient(
      baseUrl: 'https://sync.example.test/api/sync/v1',
      bearerToken: 'example',
      currentServerSeq: () => seq,
      currentDevicesRev: () => 1,
      currentGroupId: () => 'group-a',
      clientFactory: () => MockClient((request) async {
        requested.add(tester.binding.clock.now().difference(started).inSeconds);
        return _reply(seq + 1);
      }),
      onEvent: (_) {}, // Local storage is initially busy.
    );
    client.start();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 9250));
    seq = 42; // Async apply completes in the middle of an 8-second backoff.
    await tester.pump(const Duration(seconds: 2));
    client.close();
    await tester.pump(const Duration(seconds: 35));
    expect(requested, [0, 1, 3, 7, 10, 11]);
  });

  testWidgets('long polls wait when idle, retry errors and stop on revocation',
      (tester) async {
    final started = tester.binding.clock.now();
    final requested = <int>[];
    final queries = <String?>[];
    final events = <String>[];
    final client = SyncSseClient(
      baseUrl: 'https://sync.example.test/api/sync/v1',
      bearerToken: 'example',
      currentServerSeq: () => 41,
      currentDevicesRev: () => 1,
      currentGroupId: () => 'group-a',
      clientFactory: () => MockClient((request) async {
        requested.add(tester.binding.clock.now().difference(started).inSeconds);
        queries.add(request.url.queryParameters['wait']);
        switch (requested.length) {
          case 1:
          case 5:
            return http.Response('', 503);
          case 2:
            return http.Response('invalid', 200);
          case 3:
            await Future<void>.delayed(const Duration(seconds: 25));
            return _reply(41);
          case 4:
            await Future<void>.delayed(const Duration(seconds: 25));
            return http.Response('', 304);
          default:
            return http.Response('', 401);
        }
      }),
      onEvent: (event) => events.add(event.type),
      onRevoked: () => events.add('revoked'),
    );
    client.start();
    await tester.pump();
    await tester.pump(const Duration(seconds: 100));
    client.close();
    expect(requested, [0, 2, 6, 31, 56, 58]);
    expect(queries, everyElement('25'));
    expect(events, ['connected', 'revoked']);
  });
}

http.Response _reply(int seq, [int rev = 1]) => http.Response(
      jsonEncode({'serverSeq': seq, 'devicesRev': rev, 'groupId': 'group-a'}),
      200,
    );

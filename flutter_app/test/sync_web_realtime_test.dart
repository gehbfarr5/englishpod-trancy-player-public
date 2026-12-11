import 'dart:async';
import 'dart:convert';

import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_sse_client_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('long poll notices membership changes without a progress update', () async {
    final requests=<Uri>[];
    final events=<SyncRealtimeEvent>[];
    final changed=Completer<void>();
    final pending=Completer<http.Response>();
    final mock=MockClient((request) async {
      requests.add(request.url);
      if(requests.length>2)return pending.future;
      return http.Response(jsonEncode({'serverSeq':4,'devicesRev':requests.length,'groupId':'group-a'}),200);
    });
    final client=SyncSseClient(baseUrl:'https://sync.example.test/api/sync/v1',bearerToken:'example',
      currentServerSeq:()=>4,currentDevicesRev:()=>1,currentGroupId:()=>'group-a',
      clientFactory:()=>mock,onEvent:(event){
        events.add(event);
        if(event.type=='devices_changed'&&!changed.isCompleted)changed.complete();
      });
    client.start();
    await changed.future.timeout(const Duration(seconds:2));
    expect(events.map((event)=>event.type),containsAllInOrder(['connected','devices_changed']));
    expect(events.last.devicesRev,2);
    expect(requests.first.queryParameters['since_devices_rev'],'1');
    expect(requests.first.queryParameters['since_group_id'],'group-a');
    client.close();
    pending.complete(http.Response('',304));
  });
}

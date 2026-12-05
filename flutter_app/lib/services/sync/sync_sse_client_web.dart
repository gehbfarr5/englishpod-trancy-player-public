import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'sync_models.dart';

/// Web / HarmonyOS WebView realtime client backed by `GET /api/sync/v1/sync/pull?wait=25`
/// long-polling (works cleanly with Bearer Authorization headers and CORS in all browsers).
class SyncSseClient {
  final String baseUrl;
  final String bearerToken;
  final void Function(SyncRealtimeEvent event) onEvent;
  final void Function()? onRevoked;
  final int Function()? currentServerSeq;

  http.Client? _client;
  bool _closed = false;
  int _retryAttempt = 0;

  SyncSseClient({
    required this.baseUrl,
    required this.bearerToken,
    required this.onEvent,
    this.onRevoked,
    this.currentServerSeq,
  });

  void start() {
    if (_closed || baseUrl.isEmpty || bearerToken.isEmpty) return;
    unawaited(_loop());
  }

  Future<void> _loop() async {
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    _client = http.Client();

    while (!_closed) {
      try {
        final sinceSeq = currentServerSeq?.call() ?? 0;
        final uri = Uri.parse('$cleanBase/sync/pull').replace(
          queryParameters: {
            'since_seq': '$sinceSeq',
            'wait': '25',
          },
        );
        final resp = await _client!.get(
          uri,
          headers: {
            'Authorization': 'Bearer $bearerToken',
            'Accept': 'application/json',
          },
        ).timeout(const Duration(seconds: 35));

        if (_closed) return;
        if (resp.statusCode == 401) {
          close();
          onRevoked?.call();
          return;
        }
        if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
          _retryAttempt = 0;
          final raw = jsonDecode(utf8.decode(resp.bodyBytes));
          if (raw is Map<String, dynamic>) {
            final serverSeq = (raw['serverSeq'] as num?)?.toInt() ?? 0;
            final devicesRev = (raw['devicesRev'] as num?)?.toInt() ?? 0;
            final groupId = (raw['groupId'] as String?) ?? '';
            if (serverSeq > sinceSeq) {
              onEvent(SyncRealtimeEvent(
                type: 'progress_updated',
                groupId: groupId,
                serverSeq: serverSeq,
                devicesRev: devicesRev,
              ));
            }
          }
          continue;
        }
        if (resp.statusCode == 304) {
          _retryAttempt = 0;
          continue;
        }
      } catch (_) {
        if (_closed) return;
      }

      final delaySec = (_retryAttempt < 5) ? (1 << _retryAttempt) * 2 : 30;
      _retryAttempt++;
      await Future<void>.delayed(Duration(seconds: delaySec));
    }
  }

  void close() {
    _closed = true;
    _client?.close();
    _client = null;
  }
}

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
  final int Function()? currentDevicesRev;
  final String Function()? currentGroupId;
  final http.Client Function()? clientFactory;

  http.Client? _client;
  bool _closed = false;
  int _retryAttempt = 0;
  int _catchUpAttempt = 0;
  bool _needsCatchUp = true;

  SyncSseClient({
    required this.baseUrl,
    required this.bearerToken,
    required this.onEvent,
    this.onRevoked,
    this.currentServerSeq,
    this.currentDevicesRev,
    this.currentGroupId,
    this.clientFactory,
  });

  void start() {
    if (_closed || baseUrl.isEmpty || bearerToken.isEmpty) return;
    unawaited(_loop());
  }

  Future<void> _loop() async {
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    _client = clientFactory?.call() ?? http.Client();

    while (!_closed) {
      try {
        final sinceSeq = currentServerSeq?.call() ?? 0;
        final sinceDevicesRev = currentDevicesRev?.call() ?? 0;
        final groupBeforeRequest = currentGroupId?.call() ?? '';
        final uri = Uri.parse('$cleanBase/sync/pull').replace(
          queryParameters: {
            'since_seq': '$sinceSeq',
            'since_devices_rev': '$sinceDevicesRev',
            if (groupBeforeRequest.isNotEmpty) 'since_group_id': groupBeforeRequest,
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
            final membershipChanged = (devicesRev > 0 && devicesRev != sinceDevicesRev) ||
                (groupId.isNotEmpty && groupBeforeRequest.isNotEmpty && groupId != groupBeforeRequest);
            if (_needsCatchUp) {
              _needsCatchUp = false;
              onEvent(SyncRealtimeEvent(type: 'connected', groupId: groupId));
            } else if (membershipChanged) {
              onEvent(SyncRealtimeEvent(type: 'devices_changed', groupId: groupId, devicesRev: devicesRev));
            }
            if (serverSeq > sinceSeq) {
              onEvent(SyncRealtimeEvent(
                type: 'progress_updated',
                groupId: groupId,
                serverSeq: serverSeq,
                devicesRev: devicesRev,
              ));
            }
            // Reconciliation is asynchronous. Avoid hammering a server that
            // immediately returns a revision until that work has caught up.
            if (membershipChanged || serverSeq > sinceSeq) {
              final seconds = _catchUpAttempt < 5 ? 1 << _catchUpAttempt : 30;
              _catchUpAttempt++;
              await Future<void>.delayed(Duration(seconds: seconds));
            } else {
              _catchUpAttempt = 0;
            }
          }
          continue;
        }
        if (resp.statusCode == 304) {
          _retryAttempt = 0;
          if (_needsCatchUp) {
            _needsCatchUp = false;
            onEvent(const SyncRealtimeEvent(type: 'connected'));
          }
          continue;
        }
      } catch (_) {
        if (_closed) return;
      }

      _needsCatchUp = true;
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

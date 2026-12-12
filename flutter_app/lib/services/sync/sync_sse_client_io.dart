import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sync_models.dart';

/// Native (iOS / Android / macOS) SSE client streaming `GET /api/sync/v1/events`
/// over dart:io HttpClient with exponential backoff reconnect.
class SyncSseClient {
  final String baseUrl;
  final String bearerToken;
  final void Function(SyncRealtimeEvent event) onEvent;
  final void Function()? onRevoked;
  final int Function()? currentServerSeq;
  final int Function()? currentDevicesRev;
  final String Function()? currentGroupId;

  HttpClient? _client;
  StreamSubscription<String>? _sub;
  Timer? _reconnectTimer;
  bool _closed = false;
  int _retryAttempt = 0;

  SyncSseClient({
    required this.baseUrl,
    required this.bearerToken,
    required this.onEvent,
    this.onRevoked,
    this.currentServerSeq,
    this.currentDevicesRev,
    this.currentGroupId,
  });

  void start() {
    if (_closed || baseUrl.isEmpty || bearerToken.isEmpty) return;
    unawaited(_connect());
  }

  Future<void> _connect() async {
    if (_closed) return;
    final cleanBase = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final uri = Uri.parse('$cleanBase/events');

    try {
      _client?.close(force: true);
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 10);
      _client = client;

      final req = await client.getUrl(uri);
      req.headers.set('Authorization', 'Bearer $bearerToken');
      req.headers.set('Accept', 'text/event-stream');
      req.headers.set('Cache-Control', 'no-cache');

      final resp = await req.close();
      if (_closed) {
        client.close(force: true);
        return;
      }
      if (resp.statusCode == 401) {
        close();
        onRevoked?.call();
        return;
      }
      if (resp.statusCode != 200) {
        _scheduleReconnect();
        return;
      }

      _retryAttempt = 0;
      String currentEvent = 'message';
      final dataBuf = StringBuffer();

      _sub = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (_closed) return;
          if (line.isEmpty) {
            if (dataBuf.isNotEmpty) {
              final raw = dataBuf.toString().trim();
              dataBuf.clear();
              try {
                final decoded = jsonDecode(raw);
                if (decoded is Map<String, dynamic>) {
                  onEvent(SyncRealtimeEvent.fromJson(currentEvent, decoded));
                }
              } catch (_) {}
            }
            currentEvent = 'message';
            return;
          }
          if (line.startsWith(':')) return;
          if (line.startsWith('event:')) {
            currentEvent = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            if (dataBuf.isNotEmpty) dataBuf.writeln();
            dataBuf.write(line.substring(5).trim());
          }
        },
        onError: (_) => _scheduleReconnect(),
        onDone: () => _scheduleReconnect(),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_closed) return;
    _sub?.cancel();
    _sub = null;
    _reconnectTimer?.cancel();
    final delaySec = (_retryAttempt < 5) ? (1 << _retryAttempt) * 2 : 30;
    _retryAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      unawaited(_connect());
    });
  }

  void close() {
    _closed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _sub?.cancel();
    _sub = null;
    _client?.close(force: true);
    _client = null;
  }
}

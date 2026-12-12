import 'dart:convert';

import 'package:http/http.dart' as http;

import 'sync_models.dart';

class SyncApiException implements Exception {
  final int statusCode;
  final String code;
  final String message;
  final int retryAfterSec;
  final int serverTimeMs;

  const SyncApiException({
    required this.statusCode,
    required this.code,
    required this.message,
    this.retryAfterSec = 0,
    this.serverTimeMs = 0,
  });

  @override
  String toString() =>
      'SyncApiException($statusCode, $code: $message)';
}

abstract class SyncApiClient {
  Future<SyncPairingTicket> createPairingTicket({
    String? bearerToken,
    required String deviceName,
    required String platform,
  });

  Future<SyncPairingStatus> getPairingStatus({
    required String bearerToken,
    required String code,
  });

  Future<SyncClaimResult> claimPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
  });

  Future<SyncPushResponse> push({
    required String bearerToken,
    required List<SyncLessonDelta> lessons,
    SyncLastOpened? lastOpened,
  });

  Future<SyncPullResponse> pull({
    required String bearerToken,
    required int sinceSeq,
  });

  Future<(int serverTimeMs, List<SyncDeviceSummary> devices)> listDevices({
    required String bearerToken,
  });

  Future<(int serverTimeMs, SyncDeviceSummary device)> renameDevice({
    required String bearerToken,
    required String deviceName,
  });

  Future<int> revokeDevice({
    required String bearerToken,
    required String deviceId,
  });
}

/// Optional v2.0 protocol extensions supported by [HttpSyncApiClient]:
/// single-RTT bidirectional sync, ETag/304 conditional pull, long-polling, and handoff.
abstract class SyncApiClientV2 implements SyncApiClient {
  Future<SyncBidirectionalResponse> sync({
    required String bearerToken,
    required int sinceSeq,
    required List<SyncLessonDelta> lessons,
    SyncLastOpened? lastOpened,
    int? limit,
  });

  Future<SyncPullResponse> pullConditional({
    required String bearerToken,
    required int sinceSeq,
    String? ifNoneMatch,
    int? limit,
    int? waitSeconds,
  });

  Future<SyncPairingStatus> getPairingStatusLongPoll({
    required String bearerToken,
    required String code,
    int waitSeconds = 20,
  });

  Future<SyncHandoffState?> setHandoff({
    required String bearerToken,
    required String lessonId,
    required String track,
    required int positionMs,
    required bool isPlaying,
  });

  Future<SyncHandoffState?> getHandoff({
    required String bearerToken,
  });
}

class _HttpJsonResult {
  final int statusCode;
  final Map<String, dynamic> body;
  final String etag;

  const _HttpJsonResult({
    required this.statusCode,
    required this.body,
    required this.etag,
  });
}

/// Pairing consent extension, independent of realtime transport capability.
abstract class SyncPairingConsentApi {
  Future<SyncPairingTicket> createRecoverablePairingTicket({String? bearerToken, required String deviceName, required String platform, String? attemptKey});
  Future<SyncPairInspection> inspectPairingCode({
    String? bearerToken,
    required String code,
  });
  Future<SyncClaimResult> claimInspectedPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
    String? confirmation,
    String? attemptKey,
  });
}

class HttpSyncApiClient implements SyncApiClientV2, SyncPairingConsentApi {
  final String baseUrl;
  http.Client? _client;
  final Duration timeout;

  HttpSyncApiClient({
    required String baseUrl,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  })  : baseUrl = baseUrl.endsWith('/')
            ? baseUrl.substring(0, baseUrl.length - 1)
            : baseUrl,
        _client = client;

  http.Client get _httpClient => _client ??= http.Client();

  Uri _endpoint(String path, [Map<String, String>? query]) {
    if (baseUrl.isEmpty) {
      throw const SyncApiException(
        statusCode: 0,
        code: 'SYNC_NOT_CONFIGURED',
        message: 'Sync server endpoint is not configured in this build.',
      );
    }
    final uri = Uri.parse('$baseUrl$path');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: query);
  }

  Map<String, String> _headers({
    String? bearerToken,
    bool hasBody = false,
    String? ifNoneMatch,
  }) =>
      {
        'Accept': 'application/json',
        if (hasBody) 'Content-Type': 'application/json',
        if (bearerToken != null && bearerToken.isNotEmpty)
          'Authorization': 'Bearer $bearerToken',
        if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
          'If-None-Match': ifNoneMatch,
      };

  Future<_HttpJsonResult> _requestRaw(
    String method,
    Uri uri, {
    String? bearerToken,
    Object? body,
    String? ifNoneMatch,
    Duration? overrideTimeout,
    bool allow304 = false,
  }) async {
    final encodedBody = body != null ? jsonEncode(body) : null;
    final headers = _headers(
      bearerToken: bearerToken,
      hasBody: encodedBody != null,
      ifNoneMatch: ifNoneMatch,
    );
    final effectiveTimeout = overrideTimeout ?? timeout;

    late http.Response resp;
    try {
      final client = _httpClient;
      switch (method) {
        case 'GET':
          resp = await client
              .get(uri, headers: headers)
              .timeout(effectiveTimeout);
        case 'POST':
          resp = await client
              .post(uri, headers: headers, body: encodedBody)
              .timeout(effectiveTimeout);
        case 'PATCH':
          resp = await client
              .patch(uri, headers: headers, body: encodedBody)
              .timeout(effectiveTimeout);
        case 'DELETE':
          resp = await client
              .delete(uri, headers: headers)
              .timeout(effectiveTimeout);
        default:
          throw UnsupportedError('Unsupported HTTP method $method');
      }
    } catch (e) {
      throw SyncApiException(
        statusCode: 0,
        code: 'NETWORK_ERROR',
        message: e.toString(),
      );
    }

    final etag = resp.headers['etag'] ?? '';
    if (allow304 && resp.statusCode == 304) {
      return _HttpJsonResult(
        statusCode: 304,
        body: const {},
        etag: etag,
      );
    }

    Map<String, dynamic> decoded = const {};
    if (resp.bodyBytes.isNotEmpty) {
      try {
        final raw = jsonDecode(utf8.decode(resp.bodyBytes));
        if (raw is Map<String, dynamic>) {
          decoded = raw;
        }
      } catch (_) {}
    }

    final serverTimeMs = (decoded['serverTimeMs'] as num?)?.toInt() ?? 0;

    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return _HttpJsonResult(
        statusCode: resp.statusCode,
        body: decoded,
        etag: etag,
      );
    }

    final errMap = decoded['error'] is Map<String, dynamic>
        ? decoded['error'] as Map<String, dynamic>
        : const <String, dynamic>{};
    throw SyncApiException(
      statusCode: resp.statusCode,
      code: (errMap['code'] as String?) ?? 'HTTP_${resp.statusCode}',
      message: (errMap['message'] as String?) ??
          'Sync request failed (${resp.statusCode})',
      retryAfterSec: (errMap['retryAfterSec'] as num?)?.toInt() ?? 0,
      serverTimeMs: serverTimeMs,
    );
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Uri uri, {
    String? bearerToken,
    Object? body,
    Duration? overrideTimeout,
  }) async {
    final res = await _requestRaw(
      method,
      uri,
      bearerToken: bearerToken,
      body: body,
      overrideTimeout: overrideTimeout,
    );
    return res.body;
  }

  @override
  Future<SyncPairingTicket> createPairingTicket({
    String? bearerToken,
    required String deviceName,
    required String platform,
  }) => createRecoverablePairingTicket(bearerToken: bearerToken, deviceName: deviceName, platform: platform);

  @override
  Future<SyncPairingTicket> createRecoverablePairingTicket({
    String? bearerToken,
    required String deviceName,
    required String platform,
    String? attemptKey,
  }) async {
    final data = await _request('POST', _endpoint('/pair/create'), bearerToken: bearerToken,
      body: {'deviceName': deviceName, 'platform': platform, if (attemptKey != null) 'attemptKey': attemptKey});
    return SyncPairingTicket.fromJson(data);
  }

  @override
  Future<SyncPairingStatus> getPairingStatus({
    required String bearerToken,
    required String code,
  }) async {
    final data = await _request(
      'GET',
      _endpoint('/pair/status', {'code': code}),
      bearerToken: bearerToken,
    );
    return SyncPairingStatus.fromJson(data);
  }

  @override
  Future<SyncPairingStatus> getPairingStatusLongPoll({
    required String bearerToken,
    required String code,
    int waitSeconds = 20,
  }) async {
    final clamped = waitSeconds.clamp(0, 25);
    final query = <String, String>{
      'code': code,
      if (clamped > 0) 'wait': '$clamped',
    };
    final data = await _request(
      'GET',
      _endpoint('/pair/status', query),
      bearerToken: bearerToken,
      overrideTimeout: Duration(seconds: clamped + 15),
    );
    return SyncPairingStatus.fromJson(data);
  }

  @override
  Future<SyncPairInspection> inspectPairingCode({
    String? bearerToken,
    required String code,
  }) async {
    try {
      final data = await _request(
        'POST',
        _endpoint('/pair/inspect'),
        bearerToken: bearerToken,
        body: {'code': code},
      );
      return SyncPairInspection.fromJson(data);
    } on SyncApiException catch (error) {
      // An older server may not expose this consent route. A genuine invalid
      // code has a structured CODE_NOT_FOUND response, also with status 404.
      if (error.code == 'HTTP_404' || error.code == 'HTTP_405') {
        throw SyncApiException(
          statusCode: error.statusCode,
          code: 'PAIRING_UNAVAILABLE',
          message: 'Pairing temporarily unavailable',
        );
      }
      rethrow;
    }
  }

  @override
  Future<SyncClaimResult> claimPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
  }) => claimInspectedPairingTicket(
      bearerToken: bearerToken, code: code, deviceName: deviceName, platform: platform);

  @override
  Future<SyncClaimResult> claimInspectedPairingTicket({
    String? bearerToken,
    required String code,
    required String deviceName,
    required String platform,
    String? confirmation,
    String? attemptKey,
  }) async {
    final data = await _request(
      'POST',
      _endpoint('/pair/claim'),
      bearerToken: bearerToken,
      body: {
        'code': code,
        'deviceName': deviceName,
        'platform': platform,
        if (confirmation != null) 'confirmation': confirmation,
        if (attemptKey != null) 'attemptKey': attemptKey,
      },
    );
    return SyncClaimResult.fromJson(data);
  }

  @override
  Future<SyncBidirectionalResponse> sync({
    required String bearerToken,
    required int sinceSeq,
    required List<SyncLessonDelta> lessons,
    SyncLastOpened? lastOpened,
    int? limit,
  }) async {
    final res = await _requestRaw(
      'POST',
      _endpoint('/sync'),
      bearerToken: bearerToken,
      body: {
        'sinceSeq': sinceSeq,
        if (limit != null && limit > 0) 'limit': limit,
        'lessons': lessons.map((l) => l.toPushJson()).toList(),
        if (lastOpened != null) 'lastOpened': lastOpened.toPushJson(),
      },
    );
    return SyncBidirectionalResponse.fromJson(res.body, etag: res.etag);
  }

  @override
  Future<SyncPushResponse> push({
    required String bearerToken,
    required List<SyncLessonDelta> lessons,
    SyncLastOpened? lastOpened,
  }) async {
    final data = await _request(
      'POST',
      _endpoint('/sync/push'),
      bearerToken: bearerToken,
      body: {
        'lessons': lessons.map((l) => l.toPushJson()).toList(),
        if (lastOpened != null) 'lastOpened': lastOpened.toPushJson(),
      },
    );
    return SyncPushResponse.fromJson(data);
  }

  @override
  Future<SyncPullResponse> pull({
    required String bearerToken,
    required int sinceSeq,
  }) =>
      pullConditional(bearerToken: bearerToken, sinceSeq: sinceSeq);

  @override
  Future<SyncPullResponse> pullConditional({
    required String bearerToken,
    required int sinceSeq,
    String? ifNoneMatch,
    int? limit,
    int? waitSeconds,
  }) async {
    final query = <String, String>{'since_seq': '$sinceSeq'};
    if (limit != null && limit > 0) {
      query['limit'] = '$limit';
    }
    Duration? reqTimeout;
    if (waitSeconds != null && waitSeconds > 0) {
      final clamped = waitSeconds.clamp(1, 25);
      query['wait'] = '$clamped';
      reqTimeout = Duration(seconds: clamped + 15);
    }

    final res = await _requestRaw(
      'GET',
      _endpoint('/sync/pull', query),
      bearerToken: bearerToken,
      ifNoneMatch: ifNoneMatch,
      overrideTimeout: reqTimeout,
      allow304: true,
    );
    if (res.statusCode == 304) {
      return SyncPullResponse(
        serverTimeMs: 0,
        serverSeq: sinceSeq,
        hasMore: false,
        notModified: true,
        etag: res.etag.isNotEmpty ? res.etag : (ifNoneMatch ?? ''),
        lessons: const [],
      );
    }
    return SyncPullResponse.fromJson(res.body, etag: res.etag);
  }

  @override
  Future<SyncHandoffState?> setHandoff({
    required String bearerToken,
    required String lessonId,
    required String track,
    required int positionMs,
    required bool isPlaying,
  }) async {
    final data = await _request(
      'POST',
      _endpoint('/handoff'),
      bearerToken: bearerToken,
      body: {
        'lessonId': lessonId,
        'track': track,
        'positionMs': positionMs,
        'isPlaying': isPlaying,
      },
    );
    return data['handoff'] is Map<String, dynamic>
        ? SyncHandoffState.fromJson(data['handoff'] as Map<String, dynamic>)
        : null;
  }

  @override
  Future<SyncHandoffState?> getHandoff({
    required String bearerToken,
  }) async {
    final data = await _request(
      'GET',
      _endpoint('/handoff'),
      bearerToken: bearerToken,
    );
    return data['handoff'] is Map<String, dynamic>
        ? SyncHandoffState.fromJson(data['handoff'] as Map<String, dynamic>)
        : null;
  }

  @override
  Future<(int, List<SyncDeviceSummary>)> listDevices({
    required String bearerToken,
  }) async {
    final data = await _request(
      'GET',
      _endpoint('/devices'),
      bearerToken: bearerToken,
    );
    final serverTimeMs = (data['serverTimeMs'] as num?)?.toInt() ?? 0;
    final rawDevices = (data['devices'] as List<dynamic>?) ?? const [];
    final list = rawDevices
        .whereType<Map<String, dynamic>>()
        .map(SyncDeviceSummary.fromJson)
        .toList();
    return (serverTimeMs, list);
  }

  @override
  Future<(int, SyncDeviceSummary)> renameDevice({
    required String bearerToken,
    required String deviceName,
  }) async {
    final data = await _request(
      'PATCH',
      _endpoint('/devices/me'),
      bearerToken: bearerToken,
      body: {'deviceName': deviceName},
    );
    final serverTimeMs = (data['serverTimeMs'] as num?)?.toInt() ?? 0;
    final devJson = data['device'] is Map<String, dynamic>
        ? data['device'] as Map<String, dynamic>
        : const <String, dynamic>{};
    return (serverTimeMs, SyncDeviceSummary.fromJson(devJson));
  }

  @override
  Future<int> revokeDevice({
    required String bearerToken,
    required String deviceId,
  }) async {
    final data = await _request(
      'DELETE',
      _endpoint('/devices/$deviceId'),
      bearerToken: bearerToken,
    );
    return (data['serverTimeMs'] as num?)?.toInt() ?? 0;
  }
}

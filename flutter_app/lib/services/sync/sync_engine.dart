import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'sync_api_client.dart';
import 'pair_attempt_journal.dart';
import 'sync_models.dart';
import 'sync_platform_types.dart';
import 'sync_sse_client.dart';
import 'sync_storage_bridge.dart';

enum ManualSyncResult {
  success,
  pending,
  offline,
  error,
  disconnected,
  unavailable
}

class SyncEngine extends ChangeNotifier {
  final SyncApiClient apiClient;
  final SyncKeyValueStore kvStore;
  final SecureTokenStore? _secureTokenStore;
  final SyncProgressBridge bridge;
  final String baseUrl;
  final String platform;
  final String defaultDeviceName;
  final DateTime Function() _clock;
  final Duration seekDebounce;
  final Duration heartbeatInterval;
  final Duration pollInterval;
  bool _tokenStoredInKeychain = false;

  SyncStateSnapshot _state = SyncStateSnapshot();
  SyncStatus _status = SyncStatus.unlinked;
  SyncPairingTicket? _activeTicket;
  String? _lastIssuedPairingCode;
  SyncPairingStatus? _lastPairingStatus;
  String? _statusMessage;
  String? _errorMessage;
  String? _errorCode;

  Timer? _seekDebounceTimer;
  Timer? _pairingPollTimer;
  bool _pairingLongPollActive = false;
  int _pairPollGeneration = 0;
  bool _pairStatusInFlight = false;
  bool _pairCommandActive = false;
  bool _pairMutationInProgress = false;
  bool _ticketVerified = false;
  // A lost create response belongs on the QR panel. A lost claim response
  // belongs on Connect. Both must reuse the journaled request.
  bool _pendingCreation = false;
  bool get needsCodeRefresh =>
      _pairOutcome == SyncPairOutcome.unknownOutcome && _pendingCreation;
  int _membershipGeneration = 0;
  int _devicesRequest = 0;
  Future<void>? _nameWrite;
  SyncPairOutcome _pairOutcome = SyncPairOutcome.none;
  bool _remoteChecked = false;
  SyncSseClient? _realtimeClient;
  SyncHandoffState? _activeHandoff;
  Future<void>? _inFlightSync;
  Future<ManualSyncResult>? _manualSyncInFlight;
  int _completedRemotePasses = 0;
  bool _resyncRequested = false;
  bool _pendingForcePull = false;
  int _lastPeriodicPushAttemptMs = 0;
  int _lastPullAttemptMs = 0;
  bool _disposed = false;
  bool _initialized = false;

  SyncEngine({
    required this.apiClient,
    required this.kvStore,
    SecureTokenStore? secureTokenStore,
    required this.bridge,
    required this.baseUrl,
    required this.platform,
    required this.defaultDeviceName,
    DateTime Function()? clock,
    this.seekDebounce = const Duration(seconds: 2),
    this.heartbeatInterval = const Duration(seconds: 45),
    this.pollInterval = const Duration(seconds: 2),
  })  : _secureTokenStore = secureTokenStore ?? defaultSecureTokenStore(),
        _clock = clock ?? DateTime.now;

  bool get isInitialized => _initialized;
  bool get isConfigured => baseUrl.isNotEmpty;
  bool get isLinked => _state.isLinked;

  /// Match the current or most recently issued invitation before any request.
  bool isCurrentDevicePairingCode(String rawInput) {
    final code = normalizePairingCode(rawInput);
    final ticket = _activeTicket;
    // The active ticket is created by this engine and is never populated from
    // a peer. Match it directly, even after expiry, so a delayed iOS paste
    // cannot fall through into the claim flow while its own code is stale.
    final activeCode =
        ticket == null ? null : normalizePairingCode(ticket.code);
    return code != null &&
        ((activeCode != null && activeCode == code) ||
            _lastIssuedPairingCode == code);
  }

  bool get hasLinkedPeers => _state.isLinked && _state.devices.length >= 2;
  SyncStatus get status => _status;
  SyncPairingTicket? get activeTicket => _activeTicket;
  String? get lastIssuedPairingCode => _lastIssuedPairingCode;
  SyncPairOutcome get pairOutcome => _pairOutcome;
  bool get remoteChecked => _remoteChecked;
  bool get manualSyncActive => _manualSyncInFlight != null;

  /// Join an existing sync when resolving a resume request, without polling.
  Future<void>? get pendingSync => _inFlightSync;
  PairAttemptJournal get _attempts => PairAttemptJournal(kvStore);
  Future<bool> hasPendingPairAttempt() async => await _attempts.read() != null;
  Future<void> recoverPendingPairing() async {
    final attempt = await _attempts.read();
    if (attempt == null) return;
    if (attempt['action'] == 'create') {
      await generatePairingCode();
    } else {
      await claimPairingCode(attempt['code'] as String);
    }
  }

  int get pendingCount =>
      _state.dirtyLessons.length + (_state.dirtyLastOpened != null ? 1 : 0);
  String? get errorCode => _errorCode;
  bool get pairCommandActive => _pairCommandActive;
  bool get ticketVerified => _ticketVerified;
  void acknowledgePairOutcome() {
    if (_pairOutcome != SyncPairOutcome.unknownOutcome) {
      _pairOutcome = SyncPairOutcome.none;
      _safeNotify();
    }
  }

  /// Starting a fresh pairing acknowledges a prior revocation without changing
  /// local progress or discarding an unresolved pairing attempt.
  void prepareForNewPairing() {
    if (_status != SyncStatus.revoked || _state.isLinked) return;
    _status = SyncStatus.unlinked;
    _statusMessage = null;
    _safeNotify();
  }

  int get pairingRemainingMs =>
      (_activeTicket?.expiresAtMs ?? 0) > _calibratedNowMs
          ? _activeTicket!.expiresAtMs - _calibratedNowMs
          : 0;
  SyncPairingStatus? get lastPairingStatus => _lastPairingStatus;
  String? get statusMessage => _statusMessage;
  String? get errorMessage => _errorMessage;
  String get groupId => _state.groupId;
  String get deviceId => _state.deviceId;
  String get deviceName =>
      fixedSyncDeviceName(platform) ??
      (_state.deviceName.isNotEmpty ? _state.deviceName : defaultDeviceName);
  int get lastServerSeq => _state.lastServerSeq;
  int get lastSyncedAtMs => _state.lastSyncedAtMs;
  SyncHandoffState? get activeHandoff => _activeHandoff;
  List<SyncDeviceSummary> get devices => List.unmodifiable(_state.devices);

  int get _calibratedNowMs =>
      _clock().millisecondsSinceEpoch + _state.clockOffsetMs;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> initialize() async {
    _lastIssuedPairingCode = normalizePairingCode(
        await kvStore.read(kLastIssuedPairingCodeKey) ?? '');
    final raw = await kvStore.read(kSyncStorageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _state = SyncStateSnapshot.fromJson(decoded);
        }
      } catch (_) {
        _state = SyncStateSnapshot();
      }
    }
    if (_state.deviceName.isEmpty) {
      _state.deviceName = deviceName;
    } else if (!isLinked) {
      _state.deviceName = _modelUpgrade ?? _state.deviceName;
    }
    final store = _secureTokenStore;
    if (store != null) {
      final keychainToken = await store.read(kSyncDeviceTokenKeychainKey);
      if (keychainToken != null && keychainToken.isNotEmpty) {
        _state.deviceToken = keychainToken;
        _tokenStoredInKeychain = true;
      } else if (_state.deviceToken.isNotEmpty) {
        final migrated = await store.write(
          kSyncDeviceTokenKeychainKey,
          _state.deviceToken,
        );
        if (migrated) {
          _tokenStoredInKeychain = true;
          await _persistState();
        }
      }
    }
    if (_state.platform.isEmpty) {
      _state.platform = platform;
    }
    _status = _state.isLinked
        ? ((_state.dirtyLessons.isNotEmpty || _state.dirtyLastOpened != null)
            ? SyncStatus.pendingOffline
            : SyncStatus.synced)
        : SyncStatus.unlinked;
    try {
      final attempt = await _attempts.read();
      if (attempt != null) {
        _pendingCreation = attempt['action'] == 'create';
        _pairOutcome = SyncPairOutcome.unknownOutcome;
      }
    } catch (error) {
      debugPrint('Pairing recovery unavailable (${error.runtimeType})');
      _pairOutcome = SyncPairOutcome.unknownOutcome;
    }
    _initialized = true;
    _safeNotify();
  }

  Map<String, dynamic> _serializedStateForPrefs() {
    final json = _state.toJson();
    if (_tokenStoredInKeychain) {
      json['deviceToken'] = '';
    }
    return json;
  }

  Future<void> _persistState() async {
    final store = _secureTokenStore;
    if (store != null) {
      if (_state.deviceToken.isNotEmpty) {
        _tokenStoredInKeychain = await store.write(
          kSyncDeviceTokenKeychainKey,
          _state.deviceToken,
        );
      } else {
        await store.delete(kSyncDeviceTokenKeychainKey);
        _tokenStoredInKeychain = false;
      }
    } else {
      _tokenStoredInKeychain = false;
    }
    await kvStore.write(kSyncStorageKey, jsonEncode(_serializedStateForPrefs()));
  }

  bool _isPersistedCredentialsMatch(String? raw) {
    if (raw == null) return false;
    final map = jsonDecode(raw) as Map;
    if (map['deviceId'] != _state.deviceId) return false;
    if (_tokenStoredInKeychain) return true;
    return map['deviceToken'] == _state.deviceToken;
  }

  void _updateClockOffset(int serverTimeMs) {
    if (serverTimeMs <= 0) return;
    _state.clockOffsetMs = serverTimeMs - _clock().millisecondsSinceEpoch;
  }

  /// Creates a 5-minute pairing ticket; creates a new sync group if unlinked.
  Future<SyncPairingTicket> generatePairingCode(
      {bool regenerate = false}) async {
    if (_pairCommandActive) {
      throw const SyncApiException(
          statusCode: 409,
          code: 'PAIR_BUSY',
          message: 'Pairing is already in progress.');
    }
    _pairCommandActive = true;
    try {
      final existing = _activeTicket;
      final recovering = await _attempts.read() != null;
      if (!recovering &&
          !regenerate &&
          existing != null &&
          _state.isLinked &&
          existing.expiresAtMs > _calibratedNowMs) {
        final status = await apiClient.getPairingStatus(
            bearerToken: _state.deviceToken, code: existing.code);
        _updateClockOffset(status.serverTimeMs);
        if (_activeTicket?.code == existing.code &&
            status.status == 'pending' &&
            existing.expiresAtMs > _calibratedNowMs) {
          _ticketVerified = true;
          startPairingPoll();
          return existing;
        }
        if (_activeTicket?.code == existing.code &&
            status.status == 'consumed') {
          await _applyPairingStatus(status);
        }
      }
      stopPairingPoll();
      return await _createPairingCode();
    } catch (e) {
      final pending = await _attempts.read();
      if (pending != null) {
        _pendingCreation = pending['action'] == 'create';
        if (PairAttemptJournal.definitive(e)) {
          await _attempts.clear();
        } else {
          _pairOutcome = SyncPairOutcome.unknownOutcome;
        }
      }
      rethrow;
    } finally {
      _pairCommandActive = false;
      _safeNotify();
    }
  }

  Future<SyncPairingTicket> _createPairingCode() async {
    _errorMessage = null;
    _errorCode = null;
    _pairOutcome = SyncPairOutcome.none;
    _lastPairingStatus = null;
    String devName = deviceName;
    final api = apiClient;
    final SyncPairingTicket ticket;
    if (api is SyncPairingConsentApi) {
      final attempt = await _attempts.begin(
          action: 'create',
          callerId: _state.isLinked ? deviceId : '',
          deviceName: devName,
          platform: platform);
      _attempts.validate(attempt, deviceId);
      devName = attempt['deviceName'] as String;
      ticket = await (api as SyncPairingConsentApi)
          .createRecoverablePairingTicket(
              bearerToken: (attempt['callerId'] as String).isEmpty
                  ? null
                  : _state.deviceToken,
              deviceName: devName,
              platform: attempt['platform'] as String,
              attemptKey: attempt['attemptKey'] as String);
    } else {
      ticket = await api.createPairingTicket(
          bearerToken: _state.isLinked ? _state.deviceToken : null,
          deviceName: devName,
          platform: platform);
    }
    _updateClockOffset(ticket.serverTimeMs);

    final isNewGroup = !_state.isLinked &&
        ticket.deviceToken != null &&
        ticket.deviceToken!.isNotEmpty;

    if (isNewGroup) {
      _state = SyncStateSnapshot(
        groupId: ticket.groupId,
        deviceId: ticket.deviceId,
        deviceToken: ticket.deviceToken!,
        deviceName: devName,
        deviceNameIsCustom: _state.deviceNameIsCustom,
        platform: platform,
        clockOffsetMs: _state.clockOffsetMs,
        devices: [
          SyncDeviceSummary(
            deviceId: ticket.deviceId,
            deviceName: devName,
            platform: platform,
            createdAtMs: _calibratedNowMs,
            lastSeenAtMs: _calibratedNowMs,
            isCurrent: true,
          ),
        ],
      );
      _enqueueLocalBaseline();
      _status = SyncStatus.pendingOffline;
      await _persistState();
    }

    if (api is SyncPairingConsentApi) {
      final raw = await kvStore.read(kSyncStorageKey);
      if (_state.isLinked && !_isPersistedCredentialsMatch(raw)) {
        throw StateError('Pairing credentials not persisted');
      }
      await _attempts.clear();
    }
    _activeTicket = ticket;
    _lastIssuedPairingCode = normalizePairingCode(ticket.code);
    await kvStore.write(kLastIssuedPairingCodeKey, ticket.code);
    _ticketVerified = false;
    if (api is SyncPairingConsentApi) {
      final st = await api.getPairingStatus(
          bearerToken: _state.deviceToken, code: ticket.code);
      _updateClockOffset(st.serverTimeMs);
      if (st.status != 'pending') {
        await _applyPairingStatus(st);
        throw SyncApiException(
            statusCode: 409,
            code: st.status == 'expired' ? 'CODE_EXPIRED' : 'CODE_USED',
            message: 'Pairing code is no longer available.');
      }
    }
    _ticketVerified = ticket.expiresAtMs > _calibratedNowMs;
    startPairingPoll();
    _safeNotify();

    if (isNewGroup) {
      try {
        await flushPending();
      } catch (_) {}
    }
    return ticket;
  }

  void startRealtime() {
    if (_disposed || !_state.isLinked || !isConfigured) return;
    if (apiClient is! SyncApiClientV2) return;
    if (_realtimeClient != null) return;
    _realtimeClient = SyncSseClient(
      baseUrl: baseUrl,
      bearerToken: _state.deviceToken,
      currentServerSeq: () => _state.lastServerSeq,
      currentDevicesRev: () => _state.devicesRev,
      currentGroupId: () => _state.groupId,
      onEvent: _handleRealtimeEvent,
      onRevoked: () {
        unawaited(_handleRevoked());
      },
    )..start();
  }

  void stopRealtime() {
    _realtimeClient?.close();
    _realtimeClient = null;
  }

  void _handleRealtimeEvent(SyncRealtimeEvent ev) {
    if (_disposed || !_state.isLinked) return;
    switch (ev.type) {
      case 'connected':
        // SSE reconnects do not replay missed events. Reconcile both progress
        // and membership after a connection is established again.
        unawaited(syncNow(forcePull: true).catchError((Object error) {
          debugPrint('Automatic sync failed (${error.runtimeType}).');
        }));
        unawaited(refreshDevices().catchError((Object error) {
          debugPrint('Automatic device refresh failed (${error.runtimeType}).');
        }));
      case 'progress_updated':
        if (ev.sourceDeviceId != _state.deviceId &&
            (ev.serverSeq == 0 || ev.serverSeq > _state.lastServerSeq)) {
          unawaited(syncNow(forcePull: true).catchError((_) {}));
        }
      case 'devices_changed':
      case 'group_changed':
        unawaited(syncNow(forcePull: true).catchError((Object error) {
          debugPrint('Automatic sync failed (${error.runtimeType}).');
        }));
        unawaited(refreshDevices().catchError((Object error) {
          debugPrint('Automatic device refresh failed (${error.runtimeType}).');
        }));
      case 'pair_consumed':
        if (_activeTicket != null &&
            (ev.code.isEmpty || ev.code == _activeTicket!.code)) {
          unawaited(_pollTicketOnce());
        }
      case 'handoff_updated':
        if (ev.payload != null) {
          final parsed = SyncHandoffState.fromJson(ev.payload!);
          if (parsed.deviceId != _state.deviceId &&
              parsed.lessonId.isNotEmpty) {
            _activeHandoff = parsed;
            _safeNotify();
          }
        }
    }
  }

  Future<void> reportHandoff({
    required String lessonId,
    required String track,
    required int positionMs,
    required bool isPlaying,
  }) async {
    if (!_state.isLinked || !isConfigured || apiClient is! SyncApiClientV2) {
      return;
    }
    if (!isValidCanonicalLessonId(lessonId)) return;
    try {
      await (apiClient as SyncApiClientV2).setHandoff(
        bearerToken: _state.deviceToken,
        lessonId: lessonId,
        track: track,
        positionMs: positionMs.clamp(0, 7200000),
        isPlaying: isPlaying,
      );
    } catch (_) {}
  }

  Future<void> refreshHandoff() async {
    if (!_state.isLinked || !isConfigured || apiClient is! SyncApiClientV2) {
      return;
    }
    try {
      final h = await (apiClient as SyncApiClientV2).getHandoff(
        bearerToken: _state.deviceToken,
      );
      if (h != null && h.deviceId != _state.deviceId) {
        _activeHandoff = h;
      } else {
        _activeHandoff = null;
      }
      _safeNotify();
    } catch (_) {}
  }

  void startPairingPoll() {
    stopPairingPoll();
    if (_activeTicket == null ||
        !_state.isLinked ||
        _lastPairingStatus?.status == 'expired') {
      return;
    }
    if (apiClient is SyncApiClientV2) {
      _pairingLongPollActive = true;
      unawaited(_runPairingLongPollLoop(_pairPollGeneration));
      return;
    }
    _pairingPollTimer = Timer.periodic(pollInterval, (_) {
      unawaited(_pollTicketOnce());
    });
  }

  void stopPairingPoll() {
    _pairPollGeneration++;
    _pairingLongPollActive = false;
    _pairingPollTimer?.cancel();
    _pairingPollTimer = null;
  }

  Future<void> _runPairingLongPollLoop(int generation) async {
    final v2 = apiClient as SyncApiClientV2;
    while (_pairingLongPollActive &&
        generation == _pairPollGeneration &&
        _activeTicket != null &&
        _state.isLinked &&
        !_disposed) {
      final ticket = _activeTicket!;
      try {
        final st = await v2.getPairingStatusLongPoll(
          bearerToken: _state.deviceToken,
          code: ticket.code,
          waitSeconds: 20,
        );
        if (!_pairingLongPollActive ||
            _disposed ||
            generation != _pairPollGeneration ||
            _activeTicket?.code != ticket.code) {
          return;
        }
        await _applyPairingStatus(st);
        if (st.status == 'consumed' || st.status == 'expired') {
          return;
        }
      } on SyncApiException catch (e) {
        if (generation != _pairPollGeneration) return;
        if (e.code == 'DEVICE_REVOKED') {
          await _handleRevoked();
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
  }

  Future<void> _applyPairingStatus(SyncPairingStatus st) async {
    if (_activeTicket?.code != st.code) return;
    _updateClockOffset(st.serverTimeMs);
    _ticketVerified =
        st.status == 'pending' && st.expiresAtMs > _calibratedNowMs;
    if (st.status == 'consumed') {
      stopPairingPoll();
      _activeTicket = null;
      _lastPairingStatus = st;
      _pairOutcome = SyncPairOutcome.connected;
      _remoteChecked = false;
      final name =
          fixedSyncDeviceName(st.claimedPlatform) ?? st.claimedDeviceName;
      _statusMessage =
          name != null ? 'Device connected: $name' : 'Device connected.';
      _safeNotify();
      try {
        await refreshDevices();
        await syncNow(forcePull: true);
        if (_state.isLinked) {
          _pairOutcome = _remoteChecked && _status == SyncStatus.synced
              ? SyncPairOutcome.completed
              : SyncPairOutcome.syncPending;
        }
      } catch (_) {
        if (_state.isLinked) _pairOutcome = SyncPairOutcome.syncPending;
      }
      if (_state.isLinked) startRealtime();
      _safeNotify();
    } else if (st.status == 'expired') {
      stopPairingPoll();
      _lastPairingStatus = st;
      _safeNotify();
    }
  }

  Future<void> _pollTicketOnce() async {
    if (_pairStatusInFlight) return;
    final generation = _pairPollGeneration;
    final ticket = _activeTicket;
    if (ticket == null || !_state.isLinked || _disposed) {
      stopPairingPoll();
      return;
    }
    _pairStatusInFlight = true;
    try {
      final st = await apiClient.getPairingStatus(
        bearerToken: _state.deviceToken,
        code: ticket.code,
      );
      if (generation == _pairPollGeneration &&
          _activeTicket?.code == ticket.code) {
        await _applyPairingStatus(st);
      }
    } on SyncApiException catch (e) {
      if (generation == _pairPollGeneration && e.code == 'DEVICE_REVOKED') {
        await _handleRevoked();
      }
    } catch (_) {
    } finally {
      _pairStatusInFlight = false;
    }
  }

  /// Joins or smart-merges (Plan A) into a sync group using a scanned QR payload or 8-char code.
  /// When already linked, passes the current device bearer token so the server atomically merges
  /// both groups without disconnecting existing peers.
  Future<SyncClaimResult> claimPairingCode(String rawInput,
      {Future<bool> Function()? confirmMerge}) async {
    if (isCurrentDevicePairingCode(rawInput)) {
      throw const SyncApiException(
        statusCode: 409,
        code: 'OWN_PAIRING_CODE',
        message: 'This pairing code belongs to the current device.',
      );
    }
    if (_pairCommandActive) {
      throw const SyncApiException(
          statusCode: 409,
          code: 'PAIR_BUSY',
          message: 'Pairing is already in progress.');
    }
    _pairCommandActive = true;
    try {
      return await _claimPairingCode(rawInput, confirmMerge: confirmMerge);
    } finally {
      _pairCommandActive = false;
      _safeNotify();
    }
  }

  Future<SyncClaimResult> _claimPairingCode(String rawInput,
      {Future<bool> Function()? confirmMerge}) async {
    final code = normalizePairingCode(rawInput);
    if (code == null) {
      throw const SyncApiException(
        statusCode: 400,
        code: 'INVALID_CODE',
        message: 'Enter a valid 8-character pairing code.',
      );
    }

    final wasLinked = _state.isLinked;
    final prevStatus = _status;
    final prevToken = _state.deviceToken;
    final prevDeviceCount = _state.devices.length;
    bool membershipCommitted = false;
    _pairOutcome = SyncPairOutcome.none;
    _pendingCreation = false;

    _errorMessage = null;
    _errorCode = null;
    stopPairingPoll();
    _pairMutationInProgress = true;
    _membershipGeneration++;
    stopRealtime();
    final inflight = _inFlightSync;
    if (inflight != null) {
      try {
        await inflight;
      } catch (_) {}
    }
    _status = SyncStatus.syncing;
    _safeNotify();

    try {
      final SyncClaimResult res;
      final api = apiClient;
      if (api is SyncPairingConsentApi) {
        final consentApi = api as SyncPairingConsentApi;
        var attempt = await _attempts.read();
        if (attempt == null) {
          final inspected = await consentApi.inspectPairingCode(
              bearerToken: wasLinked ? prevToken : null, code: code);
          if (inspected.kind == SyncPairKind.alreadyConnected) {
            // Inspection is read-only. Claiming an invitation to our current
            // group would consume it and start an unnecessary initial sync.
            if (!wasLinked ||
                !_state.isLinked ||
                prevToken != _state.deviceToken) {
              throw const SyncApiException(
                  statusCode: 409,
                  code: 'PAIR_ATTEMPT_CHANGED',
                  message: 'Device membership changed during inspection.');
            }
            _status = prevStatus;
            _pairOutcome = SyncPairOutcome.alreadyConnected;
            if (_activeTicket != null) startPairingPoll();
            return SyncClaimResult(
              groupId: groupId,
              deviceId: deviceId,
              deviceToken: '',
              serverSeq: lastServerSeq,
              serverTimeMs: 0,
              devices: devices,
              alreadyInGroup: true,
            );
          }
          if (inspected.kind == SyncPairKind.mergeRequired &&
              (confirmMerge == null || !await confirmMerge())) {
            throw const SyncApiException(
                statusCode: 409,
                code: 'PAIR_CANCELLED',
                message: 'Pairing cancelled.');
          }
          attempt = await _attempts.begin(
              action: 'claim',
              callerId: wasLinked ? deviceId : '',
              deviceName: deviceName,
              platform: platform,
              code: code,
              confirmation: inspected.confirmation);
        }
        if (attempt['action'] != 'claim' || attempt['code'] != code) {
          throw const SyncApiException(
              statusCode: 409,
              code: 'PAIR_OUTCOME_UNKNOWN',
              message: 'Recover the previous pairing attempt first.');
        }
        _attempts.validate(attempt, deviceId);
        res = await consentApi.claimInspectedPairingTicket(
          bearerToken:
              (attempt['callerId'] as String).isEmpty ? null : prevToken,
          code: code,
          deviceName: attempt['deviceName'] as String,
          platform: attempt['platform'] as String,
          confirmation: attempt['confirmation'] as String?,
          attemptKey: attempt['attemptKey'] as String,
        );
      } else {
        res = await api.claimPairingTicket(
          bearerToken: wasLinked ? prevToken : null,
          code: code,
          deviceName: deviceName,
          platform: platform,
        );
      }
      _updateClockOffset(res.serverTimeMs);

      final effectiveToken =
          res.deviceToken.isNotEmpty ? res.deviceToken : prevToken;
      if (effectiveToken.isEmpty) {
        throw const SyncApiException(
          statusCode: 500,
          code: 'MISSING_TOKEN',
          message: 'Pairing response was missing a device token. Please retry.',
        );
      }

      _activeTicket = null;
      _ticketVerified = false;
      _lastPairingStatus = null;
      _state = SyncStateSnapshot(
        groupId: res.groupId,
        deviceId: res.deviceId,
        deviceToken: effectiveToken,
        deviceName: deviceName,
        deviceNameIsCustom: _state.deviceNameIsCustom,
        platform: platform,
        lastServerSeq: 0, // Bootstrap pulls from 0 for complete merge.
        clockOffsetMs: _state.clockOffsetMs,
        devices: res.devices,
      );
      _enqueueLocalBaseline();
      _remoteChecked = false;
      await _persistState();
      if (api is SyncPairingConsentApi) {
        final raw = await kvStore.read(kSyncStorageKey);
        if (!_isPersistedCredentialsMatch(raw)) {
          throw StateError('Pairing credentials not persisted');
        }
        await _attempts.clear();
      }
      membershipCommitted = true;
      _pairMutationInProgress = false;
      _pairOutcome = SyncPairOutcome.connected;
      _safeNotify();

      try {
        await syncNow(forcePull: true);
      } catch (_) {
        // Membership has committed; retry sync, never the consumed pairing code.
      }
      if (!_state.isLinked) {
        throw const SyncApiException(
            statusCode: 401,
            code: 'DEVICE_REVOKED',
            message: 'Device disconnected.');
      }
      startRealtime();
      if (res.alreadyInGroup) {
        _pairOutcome = SyncPairOutcome.alreadyConnected;
        _statusMessage = 'This device is already in the sync group.';
      } else if (!_remoteChecked || _status != SyncStatus.synced) {
        _pairOutcome = SyncPairOutcome.syncPending;
        _statusMessage = 'Device connected. Sync pending.';
      } else if (res.merged && prevDeviceCount >= 2) {
        _pairOutcome = SyncPairOutcome.completed;
        _statusMessage =
            'Devices merged. ${res.devices.length} devices now stay in sync.';
      } else {
        _pairOutcome = SyncPairOutcome.completed;
        _statusMessage = 'Device connected. Progress synced.';
      }
      _safeNotify();
      return res;
    } catch (e) {
      if (!membershipCommitted) {
        if (await _attempts.read() != null) {
          if (PairAttemptJournal.definitive(e)) {
            await _attempts.clear();
          } else {
            _pairOutcome = SyncPairOutcome.unknownOutcome;
          }
        }
        _status = _state.isLinked ? prevStatus : SyncStatus.unlinked;
        if (_activeTicket != null && _state.isLinked) startPairingPoll();
      }
      _errorCode = e is SyncApiException ? e.code : 'UNKNOWN_ERROR';
      _errorMessage = e is SyncApiException && e.code == 'PAIR_CANCELLED'
          ? null
          : _friendlyError(e);
      _safeNotify();
      rethrow;
    } finally {
      _pairMutationInProgress = false;
      if (_state.isLinked) startRealtime();
    }
  }

  void _enqueueLocalBaseline() {
    final nowMs = _calibratedNowMs;
    final snapshot = bridge.exportLocalSnapshot(nowMs: nowMs);
    snapshot.forEach((lessonId, delta) {
      _mergeDirtyLesson(
        lessonId: lessonId,
        lessonCompleted: delta.lessonCompleted,
        pb: delta.pb,
        dg: delta.dg,
      );
    });

    final anchor = bridge.exportLastOpenedLessonId();
    if (anchor != null && isValidCanonicalLessonId(anchor)) {
      _state.dirtyLastOpened = SyncLastOpened(
        lessonId: anchor,
        updatedAtMs: nowMs,
        baseSeq: _state.lastOpenedBaseSeq,
      );
    }
  }

  /// Records a committed local progress update (never uncommitted 00:00).
  void recordLocalCommit({
    required String lessonId,
    String? track,
    int? positionMs,
    int? segmentIndex,
    int? durationMs,
    bool lessonCompleted = false,
    required SyncCommitTrigger trigger,
  }) {
    if (!_state.isLinked || !isValidCanonicalLessonId(lessonId)) return;

    final nowMs = _calibratedNowMs;
    SyncTrackPoint? pb;
    SyncTrackPoint? dg;

    if (track == 'pb' && positionMs != null) {
      pb = SyncTrackPoint(
        positionMs: positionMs.clamp(0, 7200000),
        segmentIndex: segmentIndex,
        durationMs: durationMs?.clamp(0, 7200000),
        updatedAtMs: nowMs,
        baseSeq: _state.dirtyLessons[lessonId]?.pb?.baseSeq ??
            _state.trackBaseSeq['$lessonId:pb'] ??
            0,
      );
    } else if (track == 'dg' && positionMs != null) {
      dg = SyncTrackPoint(
        positionMs: positionMs.clamp(0, 7200000),
        segmentIndex: segmentIndex,
        durationMs: durationMs?.clamp(0, 7200000),
        updatedAtMs: nowMs,
        baseSeq: _state.dirtyLessons[lessonId]?.dg?.baseSeq ??
            _state.trackBaseSeq['$lessonId:dg'] ??
            0,
      );
    }

    _mergeDirtyLesson(
      lessonId: lessonId,
      lessonCompleted: lessonCompleted,
      pb: pb,
      dg: dg,
    );
    if (_status != SyncStatus.syncing) {
      _status = SyncStatus.pendingOffline;
    }
    unawaited(_persistState());
    _safeNotify();

    switch (trigger) {
      case SyncCommitTrigger.periodic:
        final wallMs = _clock().millisecondsSinceEpoch;
        if (wallMs - _lastPeriodicPushAttemptMs >=
            heartbeatInterval.inMilliseconds) {
          _lastPeriodicPushAttemptMs = wallMs;
          _flushAfterCommit();
        }
      case SyncCommitTrigger.userSeek:
        _seekDebounceTimer?.cancel();
        _seekDebounceTimer = Timer(seekDebounce, _flushAfterCommit);
      case SyncCommitTrigger.completion:
      case SyncCommitTrigger.pause:
      case SyncCommitTrigger.trackSwitch:
      case SyncCommitTrigger.lessonSwitch:
      case SyncCommitTrigger.returnToLibrary:
      case SyncCommitTrigger.appBackground:
        _seekDebounceTimer?.cancel();
        _flushAfterCommit();
    }
  }

  void _flushAfterCommit() {
    // The sync pass records the failure and preserves pending edits. Only the
    // automatic caller lacks an awaiter. Explicit calls still see the error.
    unawaited(flushPending().catchError((Object error) {
      debugPrint('Automatic progress upload failed (${error.runtimeType}).');
    }));
  }

  void recordLocalLastOpened(String lessonId) {
    if (!_state.isLinked || !isValidCanonicalLessonId(lessonId)) return;
    _state.dirtyLastOpened = SyncLastOpened(
      lessonId: lessonId,
      updatedAtMs: _calibratedNowMs,
      baseSeq: _state.dirtyLastOpened?.baseSeq ?? _state.lastOpenedBaseSeq,
    );
    unawaited(_persistState());
  }

  void _mergeDirtyLesson({
    required String lessonId,
    required bool lessonCompleted,
    SyncTrackPoint? pb,
    SyncTrackPoint? dg,
  }) {
    final prev = _state.dirtyLessons[lessonId];
    final nextCompleted = (prev?.lessonCompleted ?? false) || lessonCompleted;
    final completedAtMs = nextCompleted
        ? ((prev?.completedAtMs ?? 0) > 0
            ? prev!.completedAtMs
            : _calibratedNowMs)
        : 0;
    _state.dirtyLessons[lessonId] = SyncLessonDelta(
      lessonId: lessonId,
      lessonCompleted: nextCompleted,
      completedAtMs: completedAtMs,
      pb: pb ?? prev?.pb,
      dg: dg ?? prev?.dg,
    );
  }

  Future<void> flushPending() => syncNow(forcePull: false);

  Future<void> pullIfDue({
    Duration minInterval = const Duration(seconds: 10),
  }) async {
    if (!_state.isLinked || !isConfigured) return;
    final nowWall = _clock().millisecondsSinceEpoch;
    if (nowWall - _lastPullAttemptMs < minInterval.inMilliseconds &&
        _state.dirtyLessons.isEmpty &&
        _state.dirtyLastOpened == null) {
      return;
    }
    await syncNow(forcePull: true);
  }

  /// M01: distinguish the outcome of this manual request from cached freshness.
  /// Repeated taps share one future; automatic sync keeps its original API.
  Future<ManualSyncResult> manualSyncNow() {
    final active = _manualSyncInFlight;
    if (active != null) return active;
    if (!_state.isLinked) return Future.value(ManualSyncResult.disconnected);
    if (!isConfigured ||
        _pairCommandActive ||
        _pairMutationInProgress ||
        _disposed) {
      return Future.value(ManualSyncResult.unavailable);
    }
    final generation = _membershipGeneration;
    final before = _completedRemotePasses;
    final request = Future<ManualSyncResult>.microtask(() async {
      try {
        await syncNow(forcePull: true);
      } catch (_) {
        // The engine records typed failure and retains pending data.
      }
      if (_disposed || !_state.isLinked) return ManualSyncResult.disconnected;
      if (generation != _membershipGeneration || _pairMutationInProgress) {
        return ManualSyncResult.unavailable;
      }
      if (_status == SyncStatus.error || _errorCode == 'UNKNOWN_ERROR') {
        return ManualSyncResult.error;
      }
      if (_errorCode == 'NETWORK_ERROR') return ManualSyncResult.offline;
      if (pendingCount > 0) return ManualSyncResult.pending;
      if (_status == SyncStatus.pendingOffline) return ManualSyncResult.offline;
      if (_completedRemotePasses > before &&
          _remoteChecked &&
          _status == SyncStatus.synced) {
        return ManualSyncResult.success;
      }
      return ManualSyncResult.unavailable;
    }).whenComplete(() {
      _manualSyncInFlight = null;
      _safeNotify();
    });
    _manualSyncInFlight = request;
    _safeNotify();
    return request;
  }

  Future<void> syncNow({bool forcePull = true}) {
    if (_pairMutationInProgress ||
        !_state.isLinked ||
        !isConfigured ||
        _disposed) {
      return Future<void>.value();
    }
    if (_inFlightSync != null) {
      _resyncRequested = true;
      if (forcePull) _pendingForcePull = true;
      return _inFlightSync!;
    }
    // One shared Future, including its error; do not create an unobserved
    // second Completer error when the first caller awaits a failed sync.
    final task = Future<void>.microtask(() async {
      try {
        var nextForcePull = forcePull;
        do {
          _resyncRequested = false;
          final runForcePull = nextForcePull || _pendingForcePull;
          _pendingForcePull = false;
          nextForcePull = false;
          await _executeSyncPass(forcePull: runForcePull);
        } while (_resyncRequested &&
            _state.isLinked &&
            !_disposed &&
            !_pairMutationInProgress);
      } finally {
        _inFlightSync = null;
      }
    });
    _inFlightSync = task;
    return task;
  }

  void _reconcileGroupMetadata({
    required String remoteGroupId,
    required int remoteDevicesRev,
  }) {
    var shouldRefreshDevices = false;
    if (remoteGroupId.isNotEmpty && remoteGroupId != _state.groupId) {
      _state.groupId = remoteGroupId;
      _state.lastEtag = '';
      shouldRefreshDevices = true;
      // Native SSE was subscribed to the old group; reconnect to the new one.
      stopRealtime();
      startRealtime();
    }
    if (remoteDevicesRev > 0 && remoteDevicesRev != _state.devicesRev) {
      final prev = _state.devicesRev;
      _state.devicesRev = remoteDevicesRev;
      if (prev > 0) {
        shouldRefreshDevices = true;
      }
    }
    if (shouldRefreshDevices) {
      unawaited(refreshDevices().catchError((Object error) {
        debugPrint('Device list refresh failed (${error.runtimeType}).');
      }));
    }
  }

  Future<void> _applyPulledDelta({
    required int serverTimeMs,
    required int serverSeq,
    required String groupId,
    required int devicesRev,
    required String etag,
    required List<SyncLessonDelta> lessons,
    required SyncLastOpened? lastOpened,
  }) async {
    _updateClockOffset(serverTimeMs);
    _reconcileGroupMetadata(
      remoteGroupId: groupId,
      remoteDevicesRev: devicesRev,
    );

    final remoteLessonsToApply = <SyncLessonDelta>[];
    final appliedVersions = <String, int>{};
    for (final item in lessons) {
      // The API returns entire rows. An update to Dialogue can carry an old
      // Podcast point, or echo our own accepted push. Neither should seek
      // the live player. A bootstrap pull still imports the complete snapshot.
      SyncTrackPoint? unseen(String track, SyncTrackPoint? point) {
        if (point == null) return null;
        final key = '${item.lessonId}:$track';
        if (_state.lastServerSeq > 0 &&
            point.seq > 0 &&
            point.seq <= (_state.trackBaseSeq[key] ?? 0)) {
          return null;
        }
        if (point.seq > 0) appliedVersions[key] = point.seq;
        return point;
      }

      final dirty = _state.dirtyLessons[item.lessonId];
      final pb = dirty?.pb == null ? unseen('pb', item.pb) : null;
      final dg = dirty?.dg == null ? unseen('dg', item.dg) : null;
      if (pb != null || dg != null || item.lessonCompleted) {
        remoteLessonsToApply.add(SyncLessonDelta(
          lessonId: item.lessonId,
          lessonCompleted: item.lessonCompleted,
          completedAtMs: item.completedAtMs,
          pb: pb,
          dg: dg,
          seq: item.seq,
        ));
      }
    }

    final remoteAnchor = _state.dirtyLastOpened == null ? lastOpened : null;

    if (remoteLessonsToApply.isNotEmpty || remoteAnchor != null) {
      await bridge.applyRemoteDelta(
        lessons: remoteLessonsToApply,
        lastOpened: remoteAnchor,
      );
    }
    // A failed local apply must be retried. Caching the new ETag before
    // completion would let a subsequent HTTP 304 hide this entire batch.
    _state.trackBaseSeq.addAll(appliedVersions);
    if (remoteAnchor != null) _state.lastOpenedBaseSeq = remoteAnchor.seq;
    _state.lastEtag = etag;
    if (serverSeq > _state.lastServerSeq) {
      _state.lastServerSeq = serverSeq;
    }
  }

  Future<void> _executeSyncPass({required bool forcePull}) async {
    if (_pairMutationInProgress || !_state.isLinked || _disposed) return;
    if (forcePull) _remoteChecked = false;
    _errorCode = null;
    _errorMessage = null;
    _status = SyncStatus.syncing;
    _safeNotify();

    try {
      final dirtyKeys = _state.dirtyLessons.keys.toList()..sort();
      final anchorPending = _state.dirtyLastOpened;
      final hasDirty = dirtyKeys.isNotEmpty || anchorPending != null;

      // Fast path (v2.0): Single-RTT bidirectional POST /sync when pushing + pulling together.
      if (forcePull &&
          hasDirty &&
          apiClient is SyncApiClientV2 &&
          dirtyKeys.length <= kSyncMaxPushBatchLessons) {
        final v2 = apiClient as SyncApiClientV2;
        final chunk = [
          for (final id in dirtyKeys)
            if (_state.dirtyLessons[id] != null) _state.dirtyLessons[id]!,
        ];
        _lastPullAttemptMs = _clock().millisecondsSinceEpoch;
        final res = await v2.sync(
          bearerToken: _state.deviceToken,
          sinceSeq: _state.lastServerSeq,
          lessons: chunk,
          lastOpened: anchorPending,
        );
        await _handlePushResponse(
          SyncPushResponse(
            groupId: res.groupId,
            serverTimeMs: res.serverTimeMs,
            serverSeq: res.serverSeq,
            devicesRev: res.devicesRev,
            acceptedLessons: res.acceptedLessons,
            rejectedConflicts: res.rejectedConflicts,
            lastOpened: res.lastOpened,
          ),
          sentLessons: chunk,
          sentLastOpened: anchorPending,
          pulledLessons: res.lessons,
        );
        if (res.hasMore) {
          throw const SyncApiException(
              statusCode: 409,
              code: 'INCOMPLETE_PULL',
              message: 'Remote check incomplete. Retry sync.');
        }
        await _applyPulledDelta(
          serverTimeMs: res.serverTimeMs,
          serverSeq: res.serverSeq,
          groupId: res.groupId,
          devicesRev: res.devicesRev,
          etag: res.etag,
          lessons: res.lessons,
          lastOpened: res.lastOpened,
        );
      } else {
        // 1. Push dirty lessons in bounded batches.
        if (dirtyKeys.isEmpty && anchorPending != null) {
          final res = await apiClient.push(
            bearerToken: _state.deviceToken,
            lessons: const [],
            lastOpened: anchorPending,
          );
          await _handlePushResponse(res, sentLastOpened: anchorPending);
        } else {
          for (var i = 0; i < dirtyKeys.length; i += kSyncMaxPushBatchLessons) {
            final end = (i + kSyncMaxPushBatchLessons > dirtyKeys.length)
                ? dirtyKeys.length
                : i + kSyncMaxPushBatchLessons;
            final chunkKeys = dirtyKeys.sublist(i, end);
            final chunk = [
              for (final id in chunkKeys)
                if (_state.dirtyLessons[id] != null) _state.dirtyLessons[id]!,
            ];
            final includeAnchor =
                end == dirtyKeys.length ? anchorPending : null;
            final res = await apiClient.push(
              bearerToken: _state.deviceToken,
              lessons: chunk,
              lastOpened: includeAnchor,
            );
            await _handlePushResponse(
              res,
              sentLessons: chunk,
              sentLastOpened: includeAnchor,
            );
          }
        }

        // 2. Pull remote delta if requested (using ETag/304 conditional pull when v2.0 available).
        if (forcePull) {
          _lastPullAttemptMs = _clock().millisecondsSinceEpoch;
          final pullRes = apiClient is SyncApiClientV2
              ? await (apiClient as SyncApiClientV2).pullConditional(
                  bearerToken: _state.deviceToken,
                  sinceSeq: _state.lastServerSeq,
                  ifNoneMatch: _state.lastEtag,
                )
              : await apiClient.pull(
                  bearerToken: _state.deviceToken,
                  sinceSeq: _state.lastServerSeq,
                );
          if (pullRes.hasMore) {
            throw const SyncApiException(
                statusCode: 409,
                code: 'INCOMPLETE_PULL',
                message: 'Remote check incomplete. Retry sync.');
          }
          if (!pullRes.notModified) {
            await _applyPulledDelta(
              serverTimeMs: pullRes.serverTimeMs,
              serverSeq: pullRes.serverSeq,
              groupId: pullRes.groupId,
              devicesRev: pullRes.devicesRev,
              etag: pullRes.etag,
              lessons: pullRes.lessons,
              lastOpened: pullRes.lastOpened,
            );
          }
        }
      }

      if (forcePull) {
        _state.lastSyncedAtMs = _clock().millisecondsSinceEpoch;
      }
      _status =
          (_state.dirtyLessons.isNotEmpty || _state.dirtyLastOpened != null)
              ? SyncStatus.pendingOffline
              : SyncStatus.synced;
      await _persistState();
      if (forcePull) {
        if (manualSyncActive) {
          final saved = await kvStore.read(kSyncStorageKey);
          if (saved != jsonEncode(_serializedStateForPrefs())) {
            throw const SyncApiException(
                statusCode: 500,
                code: 'SYNC_PERSIST_FAILED',
                message: 'Sync state could not be saved.');
          }
        }
        _remoteChecked = true;
        _completedRemotePasses++;
      }
      if (_pairOutcome == SyncPairOutcome.syncPending &&
          _remoteChecked &&
          _status == SyncStatus.synced) {
        _pairOutcome = SyncPairOutcome.completed;
        _statusMessage = 'Your progress is up to date.';
      }
      _safeNotify();
    } on SyncApiException catch (e) {
      if (e.code == 'DEVICE_REVOKED' || e.code == 'UNAUTHORIZED') {
        await _handleRevoked();
        return;
      }
      _updateClockOffset(e.serverTimeMs);
      _status = e.code == 'NETWORK_ERROR'
          ? SyncStatus.pendingOffline
          : SyncStatus.error;
      _errorCode = e.code;
      _errorMessage = _friendlyError(e);
      await _persistState();
      _safeNotify();
      rethrow;
    } catch (e) {
      _status = SyncStatus.pendingOffline;
      _errorCode = 'UNKNOWN_ERROR';
      _errorMessage = _friendlyError(e);
      await _persistState();
      _safeNotify();
      rethrow;
    }
  }

  Future<void> _handlePushResponse(
    SyncPushResponse res, {
    List<SyncLessonDelta> sentLessons = const [],
    SyncLastOpened? sentLastOpened,
    List<SyncLessonDelta> pulledLessons = const [],
  }) async {
    _updateClockOffset(res.serverTimeMs);

    final accepted = res.acceptedLessons.toSet();
    final rejected = {
      for (final conflict in res.rejectedConflicts)
        '${conflict.lessonId}:${conflict.track}': conflict.serverTrack,
    };
    final pulled = {for (final item in pulledLessons) item.lessonId: item};
    final resolutions = <SyncLessonDelta>[];
    for (final sent in sentLessons) {
      final id = sent.lessonId;
      final dirty = _state.dirtyLessons[id];
      if (dirty == null) continue;

      // The server can accept DG and reject PB (or vice versa) in one row.
      // Local commits replace only the edited immutable track. Identity, unlike
      // a wall-clock timestamp, distinguishes two edits in the same millisecond.
      SyncTrackPoint? remotePb;
      SyncTrackPoint? remoteDg;
      SyncTrackPoint? acknowledge(
        String track,
        SyncTrackPoint? submitted,
        SyncTrackPoint? latest,
      ) {
        if (submitted == null || latest == null) return latest;
        final key = '$id:$track';
        if (rejected.containsKey(key)) {
          final winner = rejected[key];
          if (winner == null || !identical(submitted, latest)) return latest;
          // A conflict invalidates our prior version even if we had already
          // seen the server sequence while a local edit was pending.
          _state.trackBaseSeq.remove(key);
          if (track == 'pb' && pulled[id]?.pb == null) remotePb = winner;
          if (track == 'dg' && pulled[id]?.dg == null) remoteDg = winner;
          return null;
        }
        if (!accepted.contains(id)) return latest;
        _state.trackBaseSeq[key] = res.serverSeq;
        // A rewind made during our own accepted push follows that version,
        // even if the server would otherwise break a timestamp tie by position.
        return identical(submitted, latest)
            ? null
            : latest.copyWith(baseSeq: res.serverSeq);
      }

      final pb = acknowledge('pb', sent.pb, dirty.pb);
      final dg = acknowledge('dg', sent.dg, dirty.dg);
      if (remotePb != null || remoteDg != null) {
        resolutions.add(SyncLessonDelta(
          lessonId: id,
          lessonCompleted: false,
          pb: remotePb,
          dg: remoteDg,
        ));
      }
      final pendingCompletion = dirty.lessonCompleted &&
          !(sent.lessonCompleted && accepted.contains(id));
      if (pb == null && dg == null && !pendingCompletion) {
        _state.dirtyLessons.remove(id);
      } else {
        _state.dirtyLessons[id] = SyncLessonDelta(
          lessonId: id,
          lessonCompleted: pendingCompletion,
          completedAtMs: pendingCompletion ? dirty.completedAtMs : 0,
          pb: pb,
          dg: dg,
        );
      }
    }

    final latest = _state.dirtyLastOpened;
    if (sentLastOpened != null && latest != null) {
      if (identical(latest, sentLastOpened)) {
        _state.dirtyLastOpened = null;
      } else if (res.lastOpened?.lessonId == sentLastOpened.lessonId) {
        _state.dirtyLastOpened = SyncLastOpened(
          lessonId: latest.lessonId,
          updatedAtMs: latest.updatedAtMs,
          baseSeq: res.lastOpened!.seq,
        );
      }
    }
    if (res.lastOpened != null) {
      _state.lastOpenedBaseSeq = res.lastOpened!.seq;
    }
    if (resolutions.isNotEmpty) {
      await bridge.applyRemoteDelta(lessons: resolutions);
      for (final item in resolutions) {
        if (item.pb != null) {
          _state.trackBaseSeq['${item.lessonId}:pb'] = item.pb!.seq;
        }
        if (item.dg != null) {
          _state.trackBaseSeq['${item.lessonId}:dg'] = item.dg!.seq;
        }
      }
    }
  }

  SyncDeviceSummary? get _currentDevice => _state.devices
      .where(
          (d) => d.isCurrent && d.deviceId == deviceId && deviceId.isNotEmpty)
      .firstOrNull;

  String? get _modelUpgrade {
    if (_state.deviceNameIsCustom) return null;
    final model = sanitizeSyncDisplayName(defaultDeviceName, '');
    if (model.isEmpty ||
        !hasDeviceModelPlatform(platform) ||
        isDefaultDeviceLabel(platform, model)) {
      return null;
    }
    // A non-default saved name could be a legacy user choice. The one
    // exception is the same model already present in the local cache.
    if (deviceName != model && !isDefaultDeviceLabel(platform, deviceName)) {
      return null;
    }
    final row = _currentDevice;
    if (row != null && !isDefaultDeviceLabel(platform, row.deviceName)) {
      return null;
    }
    return model;
  }

  /// A Harmony long poll can take 25 seconds to deliver its first event.
  /// Check the live member list first when an older install needs repair.
  Future<void> refreshModelIfNeeded() async {
    if (_modelUpgrade != null && isConfigured && isLinked) {
      await refreshDevices();
    }
  }

  bool _sameMembership(int generation, String group, String id) =>
      !_disposed &&
      !_pairMutationInProgress &&
      isLinked &&
      generation == _membershipGeneration &&
      group == groupId &&
      id == deviceId;

  Future<void> refreshDevices() async {
    if (_disposed || !isLinked || _pairMutationInProgress) return;
    final generation = _membershipGeneration;
    final group = groupId;
    final id = deviceId;
    final request = ++_devicesRequest;
    bool current() => _sameMembership(generation, group, id);
    try {
      final (serverTimeMs, list) =
          await apiClient.listDevices(bearerToken: _state.deviceToken);
      if (!current() || request != _devicesRequest) return;
      _updateClockOffset(serverTimeMs);
      _state.devices = list;
      final self = _currentDevice;
      if (hasDeviceModelPlatform(platform) &&
          self != null &&
          self.deviceName.isNotEmpty &&
          !isDefaultDeviceLabel(platform, self.deviceName)) {
        // Reconcile a remote rename and the local name used on future pairing.
        if (self.deviceName != _state.deviceName) {
          _state.deviceName = self.deviceName;
          _state.deviceNameIsCustom = false;
        }
      }
      await _persistState();
      if (!current() || request != _devicesRequest) return;
      _safeNotify();
      // Never derive another member's name from this phone. A local fallback
      // alone cannot authorize a rename: check the fresh, authenticated row.
      final model = _modelUpgrade;
      if (self == null ||
          model == null ||
          _nameWrite != null ||
          !isConfigured ||
          _pairCommandActive ||
          !current()) {
        return;
      }
      try {
        await _writeDeviceName(model, custom: false);
      } on SyncApiException catch (error) {
        if (error.code == 'DEVICE_REVOKED' || error.code == 'UNAUTHORIZED') {
          rethrow;
        }
        // The list is valid even if this optional update failed. Retry on
        // the next refresh, without rolling back any learning progress.
        debugPrint('Device model update failed (${error.statusCode}).');
      }
    } on SyncApiException catch (e) {
      if (!current()) return;
      if (e.code == 'DEVICE_REVOKED' || e.code == 'UNAUTHORIZED') {
        await _handleRevoked();
        return;
      }
      rethrow;
    }
  }

  Future<void> renameCurrentDevice(String newName) async {
    if (_disposed || !isLinked || _pairMutationInProgress) return;
    final generation = _membershipGeneration;
    final group = groupId;
    final id = deviceId;
    // An explicit choice must be sent last, even during an automatic upgrade.
    while (_nameWrite != null) {
      await _nameWrite;
      if (!_sameMembership(generation, group, id)) return;
    }
    await _writeDeviceName(newName, custom: true);
  }

  Future<void> _writeDeviceName(String name, {required bool custom}) async {
    final generation = _membershipGeneration;
    final group = groupId;
    final id = deviceId;
    final done = Completer<void>();
    _nameWrite = done.future;
    try {
      final (serverTimeMs, updated) = await apiClient.renameDevice(
        bearerToken: _state.deviceToken,
        deviceName: name,
      );
      if (!_sameMembership(generation, group, id)) return;
      if (updated.deviceId != id ||
          !updated.isCurrent ||
          updated.deviceName.isEmpty ||
          (!custom && updated.deviceName != name)) {
        throw const SyncApiException(
            statusCode: 502,
            code: 'INVALID_RENAME',
            message: 'Invalid device name response.');
      }
      // An older GET may still be on its way back from the server.
      _devicesRequest++;
      _updateClockOffset(serverTimeMs);
      _state.deviceName = updated.deviceName;
      _state.deviceNameIsCustom = custom;
      _state.devices = [
        for (final d in _state.devices)
          d.deviceId == updated.deviceId ? updated : d,
      ];
      await _persistState();
      _safeNotify();
    } finally {
      _nameWrite = null;
      done.complete();
    }
  }

  Future<void> revokeDevice(String targetDeviceId) async {
    // Serialize an explicitly confirmed membership mutation with a real
    // manual refresh, never with the purely visual success hold.
    final manual = _manualSyncInFlight;
    if (manual != null) await manual;
    if (!_state.isLinked) return;
    try {
      final serverTimeMs = await apiClient.revokeDevice(
        bearerToken: _state.deviceToken,
        deviceId: targetDeviceId,
      );
      _updateClockOffset(serverTimeMs);
      if (targetDeviceId == _state.deviceId || targetDeviceId == 'me') {
        await _clearCredentials(
          nextStatus: SyncStatus.unlinked,
          message: 'Left sync group. Local progress kept.',
        );
      } else {
        _membershipGeneration++;
        _state.devices =
            _state.devices.where((d) => d.deviceId != targetDeviceId).toList();
        await _persistState();
        _safeNotify();
      }
    } on SyncApiException catch (e) {
      if (e.code == 'DEVICE_REVOKED' || e.code == 'UNAUTHORIZED') {
        await _handleRevoked();
        return;
      }
      rethrow;
    }
  }

  Future<void> leaveGroup() async {
    if (!_state.isLinked) return;
    try {
      await revokeDevice(_state.deviceId);
    } on SyncApiException {
      await _clearCredentials(
        nextStatus: SyncStatus.unlinked,
        message: 'Disconnected from this device. Local progress kept.',
      );
    }
  }

  Future<void> _handleRevoked() async {
    await _clearCredentials(
      nextStatus: SyncStatus.revoked,
      message: 'Sync disconnected. Local progress kept.',
    );
  }

  Future<void> _clearCredentials({
    required SyncStatus nextStatus,
    String? message,
  }) async {
    stopRealtime();
    stopPairingPoll();
    _seekDebounceTimer?.cancel();
    _activeTicket = null;
    _lastIssuedPairingCode = null;
    await kvStore.write(kLastIssuedPairingCodeKey, '');
    _lastPairingStatus = null;
    _activeHandoff = null;
    _membershipGeneration++;
    _ticketVerified = false;
    _pairOutcome = SyncPairOutcome.none;
    _remoteChecked = false;
    _errorCode = null;
    _errorMessage = null;
    _statusMessage = message;
    _state = SyncStateSnapshot(
      deviceName: deviceName,
      deviceNameIsCustom: _state.deviceNameIsCustom,
      platform: platform,
    );
    _status = nextStatus;
    await _persistState();
    _safeNotify();
  }

  String _friendlyError(Object err) {
    if (err is SyncApiException) {
      switch (err.code) {
        case 'INVALID_CODE':
          return 'Invalid pairing code format. Check all 8 characters.';
        case 'CODE_NOT_FOUND':
          return 'Pairing code not found. Check for typos.';
        case 'CODE_USED':
          return 'This pairing code was already used. Generate a new one.';
        case 'CODE_EXPIRED':
          return 'Pairing code expired (5 min limit). Generate a new one.';
        case 'GROUP_FULL':
          return 'Sync group reached the 10-device limit. Remove an unused device first.';
        case 'RATE_LIMITED':
          return err.retryAfterSec > 0
              ? 'Too many attempts. Try again in ${err.retryAfterSec}s.'
              : 'Too many attempts. Try again shortly.';
        case 'SYNC_NOT_CONFIGURED':
          return 'Sync server is not configured in this build.';
        case 'NETWORK_ERROR':
          return 'Offline. Changes saved locally and will sync automatically.';
      }
      return err.message;
    }
    return 'Sync unavailable. Retrying automatically.';
  }

  @override
  void dispose() {
    _disposed = true;
    stopRealtime();
    stopPairingPoll();
    _seekDebounceTimer?.cancel();
    super.dispose();
  }
}

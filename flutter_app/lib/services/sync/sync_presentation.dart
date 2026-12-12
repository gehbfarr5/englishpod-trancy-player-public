// EP-SYNC-UX-001 presentation projection. No widgets or animation dependencies.
import 'sync_engine.dart';
import 'sync_models.dart';

enum SyncRelation { localOnly, unknown, linked, revoked }
enum SyncFreshness { localOnly, unknown, checking, upToDate, pending, offline, error }

String manualSyncStatusLabel(SyncFreshness freshness, {required bool manualActive, required String lastSyncedLabel}) => manualActive && freshness != SyncFreshness.checking ? 'Checking…' : switch (freshness) {
  SyncFreshness.checking => 'Syncing…',
  SyncFreshness.upToDate => 'Up to date · $lastSyncedLabel',
  SyncFreshness.pending => 'Pending sync',
  SyncFreshness.offline => 'Offline',
  SyncFreshness.error => "Couldn't sync",
  SyncFreshness.localOnly => 'Disconnected',
  SyncFreshness.unknown => manualActive ? 'Checking…' : 'Not checked yet',
};

String syncPlatformIcon(String platform) => switch (platform.trim().toLowerCase()) {
  'ios' || 'ipad' => 'apple',
  'android' => 'android',
  'harmonyos' || 'ohos' || 'hmos' || 'harmony' => 'harmonyos',
  'wechat' => 'miniprogram',
  _ => 'web',
};

class SyncDisplayTicket {
  final String displayCode, qrPayload;
  final int expiresAtMs;
  const SyncDisplayTicket(this.displayCode, this.qrPayload, this.expiresAtMs);
}

class SyncPresentation {
  final SyncRelation relation;
  final SyncFreshness freshness;
  final SyncPairOutcome pairingOutcome;
  final List<SyncDeviceSummary> devices;
  final bool canScanQr;
  final bool pairingBusy;
  final bool manualSyncActive;
  final int pendingCount;
  final int lastSuccessfulSyncAtMs;
  final int pairingRemainingMs;
  final String? errorCode;
  final SyncDisplayTicket? actionableTicket;
  const SyncPresentation({
    required this.relation, required this.freshness, required this.pairingOutcome,
    required this.devices, required this.canScanQr, required this.pairingBusy,
    required this.pendingCount, required this.lastSuccessfulSyncAtMs,
    required this.pairingRemainingMs, this.manualSyncActive = false, this.errorCode, this.actionableTicket,
  });
  factory SyncPresentation.fromEngine(SyncEngine engine, {required bool canScanQr}) {
    final devices = engine.devices.toList()..sort((a,b) {
      if (a.isCurrent != b.isCurrent) return a.isCurrent ? -1 : 1;
      final c = b.lastSeenAtMs.compareTo(a.lastSeenAtMs);
      return c != 0 ? c : a.deviceId.compareTo(b.deviceId);
    });
    final relation = engine.status == SyncStatus.revoked ? SyncRelation.revoked
        : !engine.isLinked ? SyncRelation.localOnly
        : devices.isEmpty ? SyncRelation.unknown
        : engine.hasLinkedPeers ? SyncRelation.linked : SyncRelation.localOnly;
    final freshness = !engine.isLinked ? SyncFreshness.localOnly
        : switch (engine.status) {
          SyncStatus.syncing => SyncFreshness.checking,
          SyncStatus.error => SyncFreshness.error,
          SyncStatus.pendingOffline => engine.errorCode == 'UNKNOWN_ERROR' ? SyncFreshness.error : engine.pendingCount > 0 ? SyncFreshness.pending : SyncFreshness.offline,
          SyncStatus.synced => engine.pendingCount > 0 ? SyncFreshness.pending : engine.remoteChecked ? SyncFreshness.upToDate : SyncFreshness.unknown,
          _ => SyncFreshness.unknown,
        };
    final ticket = engine.activeTicket;
    return SyncPresentation(
      relation: relation, freshness: freshness, pairingOutcome: engine.pairOutcome,
      devices: List.unmodifiable(devices), canScanQr: canScanQr, pairingBusy: engine.pairCommandActive,
      manualSyncActive: engine.manualSyncActive,
      pendingCount: engine.pendingCount, lastSuccessfulSyncAtMs: engine.lastSyncedAtMs,
      pairingRemainingMs: engine.pairingRemainingMs, errorCode: engine.errorCode,
      actionableTicket: ticket != null && engine.ticketVerified && engine.pairingRemainingMs > 0 ? SyncDisplayTicket(ticket.displayCode, ticket.qrPayload, ticket.expiresAtMs) : null,
    );
  }
}

/// M08: UI result is a projection of the current pairing operation, never
/// inferred from ticket consumption, a timer or a clean cached queue.
enum PairFeedback { none, connecting, syncing, completed, pending, alreadyConnected, unknown, disconnected }

PairFeedback projectPairFeedback(SyncPairOutcome outcome,{
  required bool linked,required bool verified,required bool active,required bool revoked,
}){
  if(revoked)return PairFeedback.disconnected;
  return switch(outcome){
    SyncPairOutcome.unknownOutcome=>PairFeedback.unknown,
    SyncPairOutcome.connected=>linked?PairFeedback.syncing:PairFeedback.disconnected,
    SyncPairOutcome.completed=>!linked?PairFeedback.disconnected:verified?PairFeedback.completed:PairFeedback.pending,
    SyncPairOutcome.alreadyConnected=>!linked?PairFeedback.disconnected:verified?PairFeedback.alreadyConnected:PairFeedback.pending,
    SyncPairOutcome.syncPending=>linked?(active?PairFeedback.syncing:PairFeedback.pending):PairFeedback.disconnected,
    SyncPairOutcome.none=>active?PairFeedback.connecting:PairFeedback.none,
  };
}

// EP-SYNC-UX-001 presentation projection. No platform or animation dependencies.
import { PairingTicket, PairOutcome, SyncDeviceSummary, SyncEngineSnapshot, withSyncDeviceLabel } from './syncModels';

export type SyncRelation = 'localOnly' | 'unknown' | 'linked' | 'revoked';
export type SyncFreshness = 'localOnly' | 'unknown' | 'checking' | 'upToDate' | 'pending' | 'offline' | 'error';

export function syncPlatformIcon(platform: string): string {
  switch (platform) {
    case 'ios': case 'ipad': return 'apple';
    case 'android': return 'android';
    case 'harmonyos': return 'harmonyos';
    case 'wechat': return 'miniprogram';
    default: return 'web';
  }
}
export interface SyncPresentation {
  readonly relation: SyncRelation;
  readonly freshness: SyncFreshness;
  readonly pairingOutcome: PairOutcome;
  readonly pairingBusy: boolean;
  readonly devices: readonly SyncDeviceSummary[];
  readonly canScanQr: boolean;
  readonly pendingCount: number;
  readonly lastSuccessfulSyncAtMs: number;
  readonly pairingRemainingMs: number;
  readonly errorCode: string;
  readonly actionableTicket: Pick<PairingTicket,'displayCode'|'qrPayload'|'expiresAtMs'> | null;
}
export function projectSyncPresentation(snapshot: SyncEngineSnapshot, canScanQr: boolean): SyncPresentation {
  const devices = snapshot.devices.map(withSyncDeviceLabel).sort((a,b) => Number(b.isCurrent) - Number(a.isCurrent)
    || b.lastSeenAtMs - a.lastSeenAtMs || a.deviceId.localeCompare(b.deviceId));
  const relation: SyncRelation = snapshot.revokedNotice ? 'revoked' : !snapshot.linked ? 'localOnly'
    : devices.length === 0 ? 'unknown' : snapshot.hasLinkedPeers ? 'linked' : 'localOnly';
  const freshness: SyncFreshness = !snapshot.linked ? 'localOnly'
    : snapshot.status === 'syncing' ? 'checking' : snapshot.status === 'error' ? 'error'
    : snapshot.status === 'offline' ? (snapshot.pendingCount ? 'pending' : 'offline')
    : snapshot.pendingCount ? 'pending' : snapshot.status === 'synced' && snapshot.remoteChecked ? 'upToDate' : 'unknown';
  const remaining = snapshot.pairingRemainingMs ?? 0;
  return {
    relation, freshness, pairingOutcome: snapshot.pairOutcome ?? 'none', pairingBusy: snapshot.pairingBusy ?? false, devices, canScanQr,
    pendingCount: snapshot.pendingCount, lastSuccessfulSyncAtMs: snapshot.lastSyncedAtMs,
    pairingRemainingMs: remaining, errorCode: snapshot.errorCode,
    actionableTicket: snapshot.activeTicket && snapshot.ticketVerified && snapshot.ticketStatus === 'pending' && remaining > 0 ? {displayCode:snapshot.activeTicket.displayCode,qrPayload:snapshot.activeTicket.qrPayload,expiresAtMs:snapshot.activeTicket.expiresAtMs} : null,
  };
}

/** M01: a successful return is necessary but not sufficient for a checkmark. */
export function manualSyncSucceeded(ok: boolean, snapshot: SyncEngineSnapshot): boolean {
  const p = projectSyncPresentation(snapshot, false);
  return ok && p.relation === 'linked' && p.freshness === 'upToDate' && !p.pairingBusy;
}
export function manualSyncStatusLabel(freshness: SyncFreshness, lastSyncedLabel: string, manualActive = false): string {
  if (manualActive && freshness !== 'checking') return 'Checking…';
  switch (freshness) {
    case 'checking': return 'Syncing…';
    case 'upToDate': return 'Up to date · ' + lastSyncedLabel;
    case 'pending': return 'Sync pending.';
    case 'offline': return 'Offline';
    case 'error': return "Couldn't sync";
    case 'localOnly': return 'Disconnected';
    default: return manualActive ? 'Checking…' : 'Not checked yet';
  }
}

/** M02: only an engine-verified, unexpired ticket matching the visible code is copyable. */
export function copyablePairingCode(snapshot: SyncEngineSnapshot, visibleCode: string): string | null {
  const ticket = projectSyncPresentation(snapshot, false).actionableTicket;
  return ticket && visibleCode && ticket.displayCode === visibleCode ? ticket.displayCode : null;
}

/** M08 result projection; a successful connection is not a successful sync. */
export type PairFeedback='none'|'connecting'|'syncing'|'completed'|'pending'|'alreadyConnected'|'unknown'|'disconnected';
export function projectPairFeedback(snapshot:SyncEngineSnapshot,active=false):PairFeedback{
  if(snapshot.revokedNotice)return 'disconnected';
  const outcome=snapshot.pairOutcome??'none';
  const verified=snapshot.linked&&snapshot.remoteChecked===true&&snapshot.pendingCount===0&&snapshot.status==='synced';
  switch(outcome){
    case 'unknownOutcome':return 'unknown';
    case 'connected':return snapshot.linked?'syncing':'disconnected';
    case 'completed':return !snapshot.linked?'disconnected':verified?'completed':'pending';
    case 'alreadyConnected':return !snapshot.linked?'disconnected':verified?'alreadyConnected':'pending';
    case 'syncPending':return snapshot.linked?(active?'syncing':'pending'):'disconnected';
    default:return active?'connecting':'none';
  }
}

/** M-QA2: invert a measured final rectangle to the current painted rectangle. */
export interface MotionRect {left:number;top:number;width:number;height:number}
export function invertSurface(source:MotionRect,target:MotionRect):string|null {
  const values=[source.left,source.top,source.width,source.height,target.left,target.top,target.width,target.height];
  if(!values.every(Number.isFinite)||source.width<=0||source.height<=0||target.width<=0||target.height<=0)return null;
  return 'translate('+(source.left-target.left)+'px,'+(source.top-target.top)+'px) scale('+(source.width/target.width)+','+(source.height/target.height)+')';
}

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { projectSyncPresentation, syncPlatformIcon } from './syncPresentation';
import { SyncEngineSnapshot } from './syncModels';

const snapshot: SyncEngineSnapshot = {
  linked: true, hasLinkedPeers: true, status: 'synced', groupId: 'g', deviceId: 'a', deviceName: 'A',
  lastSyncedSeq: 0, lastSyncedAtMs: 10, pendingCount: 0, activeTicket: null, ticketStatus: null,
  lastClaimedDevice: null, errorMessage: '', errorCode: '', revokedNotice: false,
  devices: [
    { deviceId: 'b', deviceName: 'B', platform: 'wechat', createdAtMs: 1, lastSeenAtMs: 20, isCurrent: false },
    { deviceId: 'a', deviceName: 'A', platform: 'ios', createdAtMs: 1, lastSeenAtMs: 10, isCurrent: true },
  ],
};
test('cached clean progress does not assert remote freshness, current device sorts first', () => {
  const p = projectSyncPresentation(snapshot, true);
  assert.equal(p.relation, 'linked');
  assert.equal(p.freshness, 'unknown');
  assert.equal(p.devices[0].deviceId, 'a');
  assert.equal(projectSyncPresentation({...snapshot, remoteChecked: true}, true).freshness, 'upToDate');
  assert.equal(projectSyncPresentation({...snapshot, status: 'offline'}, true).relation, 'linked');
  assert.equal(projectSyncPresentation({...snapshot, pairOutcome: 'syncPending'}, true).pairingOutcome, 'syncPending');
});
test('five icon mappings include iPad and WeChat', () => {
  assert.deepEqual(['web','ios','ipad','android','harmonyos','wechat'].map(syncPlatformIcon),
    ['web','apple','apple','android','harmonyos','miniprogram']);
});

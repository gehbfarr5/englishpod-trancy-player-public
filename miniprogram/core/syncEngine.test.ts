import assert from 'node:assert/strict';
// The existing npm test command explicitly enumerates this entrypoint.
import './inlineActionFeedback.test';
import { describe, test } from 'node:test';

import { LEARNING_SCHEMA_VERSION, LessonLearningRecord } from './learningRecord';
import { SyncEngine, SyncTimerHandle } from './syncEngine';
import {
  SYNC_STATE_STORAGE_KEY,
  SyncApiError,
  SyncDeviceSummary,
  SyncLastOpenedOutput,
  SyncLessonPullOutput,
  SyncProgressBridge,
  SyncPushRequest,
  SyncTransport,
  buildQrPayload,
  formatCodeInput,
  formatDisplayCode,
  isValidCanonicalLessonId,
  normalizePairingCode,
  sanitizeDeviceName,
} from './syncModels';
import { createMemoryKeyValue } from '../test-support/memoryKeyValue';

function makeRecord(
  lessonId: string,
  opts: {
    completed?: boolean;
    pbPos?: number;
    pbSeg?: number;
    dgPos?: number;
    dgSeg?: number;
    updatedAtMs?: number;
  } = {},
): LessonLearningRecord {
  return {
    schemaVersion: LEARNING_SCHEMA_VERSION,
    lessonId,
    lessonCompleted: Boolean(opts.completed),
    podcast:
      opts.pbPos !== undefined
        ? { committedPositionMs: opts.pbPos, committedSegmentIndex: opts.pbSeg ?? 0, durationMs: 600_000 }
        : null,
    dialogue:
      opts.dgPos !== undefined
        ? { committedPositionMs: opts.dgPos, committedSegmentIndex: opts.dgSeg ?? 0, durationMs: 180_000 }
        : null,
    revision: 1,
    updatedAtMs: opts.updatedAtMs ?? 1_760_000_000_000,
  };
}

class FakeProgressBridge implements SyncProgressBridge {
  records = new Map<string, LessonLearningRecord>();
  lastOpened = '';
  appliedBatches: Array<{
    lessons: readonly SyncLessonPullOutput[];
    lastOpened: SyncLastOpenedOutput | null;
  }> = [];

  readRecord(lessonId: string): LessonLearningRecord {
    return this.records.get(lessonId) ?? makeRecord(lessonId);
  }

  readAllNonEmptyRecords(): LessonLearningRecord[] {
    return Array.from(this.records.values()).filter(
      (r) => r.lessonCompleted || r.podcast !== null || r.dialogue !== null,
    );
  }

  lastOpenedLessonId(): string {
    return this.lastOpened;
  }

  applyRemoteSync(params: {
    lessons: readonly SyncLessonPullOutput[];
    lastOpened: SyncLastOpenedOutput | null;
  }): boolean {
    this.appliedBatches.push(params);
    for (const item of params.lessons) {
      const existing = this.readRecord(item.lessonId);
      const next: LessonLearningRecord = {
        ...existing,
        lessonCompleted: existing.lessonCompleted || item.lessonCompleted,
        podcast: item.pb
          ? {
              committedPositionMs: item.pb.positionMs,
              committedSegmentIndex: item.pb.segmentIndex ?? 0,
              durationMs: item.pb.durationMs,
            }
          : existing.podcast,
        dialogue: item.dg
          ? {
              committedPositionMs: item.dg.positionMs,
              committedSegmentIndex: item.dg.segmentIndex ?? 0,
              durationMs: item.dg.durationMs,
            }
          : existing.dialogue,
        revision: existing.revision + 1,
        updatedAtMs: Date.now(),
      };
      this.records.set(item.lessonId, next);
    }
    if (params.lastOpened?.lessonId) {
      this.lastOpened = params.lastOpened.lessonId;
    }
    return true;
  }
}

class FakeTimerScheduler {
  nextId = 1;
  pending = new Map<number, { ms: number; fn: () => void }>();

  setTimer = (fn: () => void, ms: number): SyncTimerHandle => {
    const id = this.nextId++;
    this.pending.set(id, { ms, fn });
    return id as unknown as SyncTimerHandle;
  };

  clearTimer = (handle: SyncTimerHandle): void => {
    this.pending.delete(handle as unknown as number);
  };

  runByDelay(ms: number): void {
    for (const [id, item] of Array.from(this.pending.entries())) {
      if (item.ms === ms) {
        this.pending.delete(id);
        item.fn();
      }
    }
  }
}

function createFakeTransport(): SyncTransport & {
  pushCalls: SyncPushRequest[];
  pullSinceSeqs: number[];
  revokedTargets: string[];
  failWithRevoked: boolean;
  failWithNetwork: boolean;
  nextPairStatus: 'pending' | 'consumed' | 'expired';
  pullPages: Array<{
    serverSeq: number;
    hasMore: boolean;
    lessons: SyncLessonPullOutput[];
    lastOpened: SyncLastOpenedOutput | null;
  }>;
  conflictsOnNextPush: Array<{
    lessonId: string;
    track: 'pb' | 'dg';
    reason: string;
    serverTrack: { positionMs: number; segmentIndex: number; updatedAtMs: number; seq: number };
  }>;
} {
  const devices: SyncDeviceSummary[] = [
    {
      deviceId: 'dev-wechat-1',
      deviceName: 'iPhone 微信端',
      platform: 'wechat',
      createdAtMs: 1_760_000_000_000,
      lastSeenAtMs: 1_760_000_000_000,
      isCurrent: true,
    },
    {
      deviceId: 'dev-ipad-2',
      deviceName: 'iPad Pro',
      platform: 'ipad',
      createdAtMs: 1_760_000_000_100,
      lastSeenAtMs: 1_760_000_000_200,
      isCurrent: false,
    },
  ];

  const transport = {
    pushCalls: [] as SyncPushRequest[],
    pullSinceSeqs: [] as number[],
    revokedTargets: [] as string[],
    failWithRevoked: false,
    failWithNetwork: false,
    nextPairStatus: 'pending' as 'pending' | 'consumed' | 'expired',
    pullPages: [] as Array<{
      serverSeq: number;
      hasMore: boolean;
      lessons: SyncLessonPullOutput[];
      lastOpened: SyncLastOpenedOutput | null;
    }>,
    conflictsOnNextPush: [] as Array<{
      lessonId: string;
      track: 'pb' | 'dg';
      reason: string;
      serverTrack: { positionMs: number; segmentIndex: number; updatedAtMs: number; seq: number };
    }>,

    async pairCreate(params: { token?: string; deviceName: string }) {
      if (transport.failWithNetwork) {
        throw new SyncApiError({ status: 502, code: 'UPSTREAM_UNREACHABLE', message: 'offline' });
      }
      return {
        groupId: 'grp-1',
        deviceId: 'dev-wechat-1',
        deviceToken: params.token ? undefined : 'b'.repeat(64),
        code: 'K7M9P2XR',
        displayCode: 'K7M9-P2XR',
        qrPayload: buildQrPayload('K7M9P2XR'),
        expiresAtMs: 1_760_000_300_000,
        serverTimeMs: 1_760_000_000_000,
      };
    },

    async pairStatus(params: { code: string }) {
      if (transport.failWithRevoked) {
        throw new SyncApiError({ status: 401, code: 'DEVICE_REVOKED', message: 'revoked' });
      }
      return {
        code: params.code,
        displayCode: formatDisplayCode(params.code),
        status: transport.nextPairStatus,
        expiresAtMs: 1_760_000_300_000,
        serverTimeMs: 1_760_000_002_000,
        claimedDevice:
          transport.nextPairStatus === 'consumed'
            ? {
                deviceId: 'dev-ipad-2',
                deviceName: 'iPad Pro',
                platform: 'ipad',
                consumedAtMs: 1_760_000_002_000,
              }
            : undefined,
      };
    },

    async pairClaim() {
      if (transport.failWithNetwork) {
        throw new SyncApiError({ status: 502, code: 'UPSTREAM_UNREACHABLE', message: 'offline' });
      }
      return {
        groupId: 'grp-joined',
        deviceId: 'dev-wechat-1',
        deviceToken: 'c'.repeat(64),
        serverSeq: 12,
        serverTimeMs: 1_760_000_000_000,
        devices,
      };
    },

    async push(params: { payload: SyncPushRequest }) {
      if (transport.failWithRevoked) {
        throw new SyncApiError({ status: 401, code: 'DEVICE_REVOKED', message: 'revoked' });
      }
      if (transport.failWithNetwork) {
        throw new SyncApiError({ status: 502, code: 'UPSTREAM_UNREACHABLE', message: 'offline' });
      }
      transport.pushCalls.push(params.payload);
      const conflicts = [...transport.conflictsOnNextPush];
      transport.conflictsOnNextPush = [];
      return {
        serverSeq: 20 + transport.pushCalls.length,
        serverTimeMs: 1_760_000_010_000,
        acceptedLessons: params.payload.lessons.map((l) => l.lessonId),
        rejectedConflicts: conflicts,
        lastOpened: params.payload.lastOpened
          ? {
              lessonId: params.payload.lastOpened.lessonId,
              updatedAtMs: params.payload.lastOpened.updatedAtMs,
              seq: 20 + transport.pushCalls.length,
            }
          : null,
      };
    },

    async pull(params: { sinceSeq: number }) {
      if (transport.failWithRevoked) {
        throw new SyncApiError({ status: 401, code: 'DEVICE_REVOKED', message: 'revoked' });
      }
      if (transport.failWithNetwork) {
        throw new SyncApiError({ status: 502, code: 'UPSTREAM_UNREACHABLE', message: 'offline' });
      }
      transport.pullSinceSeqs.push(params.sinceSeq);
      const next = transport.pullPages.shift();
      if (next) {
        return {
          ...next,
          serverTimeMs: 1_760_000_010_000,
        };
      }
      return {
        serverSeq: params.sinceSeq,
        serverTimeMs: 1_760_000_010_000,
        hasMore: false,
        lastOpened: null,
        lessons: [],
      };
    },

    async listDevices() {
      if (transport.failWithRevoked) {
        throw new SyncApiError({ status: 401, code: 'DEVICE_REVOKED', message: 'revoked' });
      }
      return { serverTimeMs: 1_760_000_010_000, devices };
    },

    async renameSelf(params: { deviceName: string }) {
      devices[0] = { ...devices[0], deviceName: params.deviceName };
      return { serverTimeMs: 1_760_000_010_000, device: devices[0] };
    },

    async revokeDevice(params: { deviceId: string }) {
      transport.revokedTargets.push(params.deviceId);
      return { serverTimeMs: 1_760_000_010_000, revokedDeviceId: params.deviceId };
    },
  };

  return transport;
}

describe('core/syncModels · whitelist & pairing code validation', () => {
  test('validates exact 335 canonical lesson IDs excluding 0121..0150', () => {
    let validCount = 0;
    for (let n = 0; n <= 400; n += 1) {
      const id = String(n).padStart(4, '0');
      if (isValidCanonicalLessonId(id)) {
        validCount += 1;
      }
    }
    assert.equal(validCount, 335);
    assert.equal(isValidCanonicalLessonId('0001'), true);
    assert.equal(isValidCanonicalLessonId('0120'), true);
    assert.equal(isValidCanonicalLessonId('0121'), false);
    assert.equal(isValidCanonicalLessonId('0150'), false);
    assert.equal(isValidCanonicalLessonId('0151'), true);
    assert.equal(isValidCanonicalLessonId('0365'), true);
    assert.equal(isValidCanonicalLessonId('0366'), false);
    assert.equal(isValidCanonicalLessonId('lesson-1'), false);
  });

  test('normalizes raw, hyphenated, lowercase, and epsync QR codes while rejecting ambiguous chars', () => {
    assert.equal(normalizePairingCode('k7m9-p2xr'), 'K7M9P2XR');
    assert.equal(normalizePairingCode('epsync://v1/pair?c=K7M9P2XR'), 'K7M9P2XR');
    assert.equal(normalizePairingCode('  k7m9 p2xr  '), 'K7M9P2XR');
    assert.equal(normalizePairingCode('K7M0P2XR'), null); // 0 excluded
    assert.equal(normalizePairingCode('K7MOP2XR'), null); // O excluded
    assert.equal(normalizePairingCode('K7M1P2XR'), null); // 1 excluded
    assert.equal(normalizePairingCode('K7MIP2XR'), null); // I excluded
    assert.equal(normalizePairingCode('K7MLP2XR'), null); // L excluded
    assert.equal(formatCodeInput('k7m0-p2xr9'), 'K7MP-2XR9');
    assert.equal(sanitizeDeviceName('  <b>My iPhone</b>\n  '), 'bMy iPhone/b'.replace(/\s+/, ' '));
  });
});

describe('core/syncEngine · pairing, chunking, conflicts & revocation', () => {
  test('createPairingCode splits >80 local baseline lessons into 80-lesson chunks and handles 2s consumed poll', async () => {
    const kv = createMemoryKeyValue();
    const bridge = new FakeProgressBridge();
    const transport = createFakeTransport();
    const scheduler = new FakeTimerScheduler();

    // Seed 170 canonical lessons (all 0001..0120 = 120 + 0151..0200 = 50)
    for (let i = 1; i <= 120; i += 1) {
      const id = String(i).padStart(4, '0');
      bridge.records.set(id, makeRecord(id, { completed: true, pbPos: 500_000 }));
    }
    for (let i = 151; i <= 200; i += 1) {
      const id = String(i).padStart(4, '0');
      bridge.records.set(id, makeRecord(id, { dgPos: 45_000 }));
    }
    bridge.lastOpened = '0200';

    const engine = new SyncEngine({
      kv,
      transport,
      bridge,
      now: () => 1_760_000_000_000,
      setTimer: scheduler.setTimer,
      clearTimer: scheduler.clearTimer,
    });
    engine.init();

    const ticket = await engine.createPairingCode();
    assert.equal(ticket?.code, 'K7M9P2XR');
    // v2.0 raises chunk cap to 335 lessons so 170 lessons push in a single batch.
    assert.deepEqual(
      transport.pushCalls.map((c) => c.lessons.length),
      [170],
    );
    assert.equal(transport.pushCalls[0].lastOpened?.lessonId, '0200');
    assert.equal(engine.getSnapshot().pendingCount, 0);

    // Advance 2s pairing status poll and mark consumed
    transport.nextPairStatus = 'consumed';
    scheduler.runByDelay(2000);
    await new Promise((r) => setTimeout(r, 10));

    assert.equal(engine.getSnapshot().ticketStatus, 'consumed');
    assert.equal(engine.getSnapshot().lastClaimedDevice?.deviceName, 'iPad Pro');
    assert.equal(engine.getSnapshot().devices.length, 2);
    engine.dispose();
  });

  test('claimPairingCode pushes local baseline and loops while pull hasMore is true', async () => {
    const kv = createMemoryKeyValue();
    const bridge = new FakeProgressBridge();
    const transport = createFakeTransport();
    const scheduler = new FakeTimerScheduler();

    bridge.records.set('0005', makeRecord('0005', { completed: true, pbPos: 320_000 }));
    transport.pullPages.push(
      {
        serverSeq: 8,
        hasMore: true,
        lastOpened: { lessonId: '0012', updatedAtMs: 1_760_000_005_000, seq: 8 },
        lessons: [
          {
            lessonId: '0010',
            lessonCompleted: true,
            seq: 8,
            pb: { positionMs: 590_000, segmentIndex: 30, updatedAtMs: 1_760_000_005_000, seq: 8 },
            dg: null,
          },
        ],
      },
      {
        serverSeq: 12,
        hasMore: false,
        lastOpened: { lessonId: '0012', updatedAtMs: 1_760_000_006_000, seq: 12 },
        lessons: [
          {
            lessonId: '0012',
            lessonCompleted: false,
            seq: 12,
            pb: { positionMs: 140_000, segmentIndex: 8, updatedAtMs: 1_760_000_006_000, seq: 12 },
            dg: { positionMs: 65_000, segmentIndex: 4, updatedAtMs: 1_760_000_006_000, seq: 12 },
          },
        ],
      },
    );

    const engine = new SyncEngine({
      kv,
      transport,
      bridge,
      setTimer: scheduler.setTimer,
      clearTimer: scheduler.clearTimer,
    });
    engine.init();

    const ok = await engine.claimPairingCode('epsync://v1/pair?c=K7M9P2XR');
    assert.equal(ok, true);
    assert.deepEqual(transport.pullSinceSeqs, [0, 8]);
    assert.equal(bridge.readRecord('0010').lessonCompleted, true);
    assert.equal(bridge.readRecord('0012').podcast?.committedPositionMs, 140_000);
    assert.equal(bridge.readRecord('0012').dialogue?.committedPositionMs, 65_000);
    assert.equal(bridge.lastOpened, '0012');
    assert.equal(engine.getSnapshot().lastSyncedSeq, 12);
    engine.dispose();
  });

  test('switchGroupWithCode performs Plan A smart merge with bearer token and preserves 100% local progress', async () => {
    const kv = createMemoryKeyValue();
    const bridge = new FakeProgressBridge();
    const transport = createFakeTransport();
    const scheduler = new FakeTimerScheduler();

    bridge.records.set('0002', makeRecord('0002', { completed: true, pbPos: 450_000 }));
    kv.set(
      SYNC_STATE_STORAGE_KEY,
      JSON.stringify({
        schemaVersion: 1,
        groupId: 'old-group',
        deviceId: 'dev-old',
        deviceToken: '1'.repeat(64),
        deviceName: 'Old Phone',
        lastSyncedSeq: 99,
        lastSyncedAtMs: 1_760_000_000_000,
        clockOffsetMs: 0,
        trackBaseSeq: { '0002:pb': 99 },
        lastOpenedSeq: 99,
        dirtyLessonIds: [],
        dirtyLastOpened: false,
        devices: [],
      }),
    );

    const engine = new SyncEngine({
      kv,
      transport,
      bridge,
      setTimer: scheduler.setTimer,
      clearTimer: scheduler.clearTimer,
    });
    engine.init();

    const switched = await engine.switchGroupWithCode('K7M9-P2XR');
    assert.equal(switched, true);
    assert.deepEqual(transport.revokedTargets, []);
    assert.equal(engine.getSnapshot().groupId, 'grp-joined');
    assert.equal(bridge.readRecord('0002').lessonCompleted, true);
    assert.equal(bridge.readRecord('0002').podcast?.committedPositionMs, 450_000);
    engine.dispose();
  });

  test('adopts rejectedConflicts server track and handles 401 DEVICE_REVOKED without losing progress', async () => {
    const kv = createMemoryKeyValue();
    const bridge = new FakeProgressBridge();
    const transport = createFakeTransport();
    const scheduler = new FakeTimerScheduler();

    const engine = new SyncEngine({
      kv,
      transport,
      bridge,
      setTimer: scheduler.setTimer,
      clearTimer: scheduler.clearTimer,
    });
    engine.init();
    await engine.claimPairingCode('K7M9P2XR');

    // Simulate local seek while remote server rejects with newer serverTrack
    bridge.records.set('0003', makeRecord('0003', { pbPos: 90_000, pbSeg: 5 }));
    transport.conflictsOnNextPush.push({
      lessonId: '0003',
      track: 'pb',
      reason: 'server_newer',
      serverTrack: { positionMs: 240_000, segmentIndex: 14, updatedAtMs: 1_760_000_099_000, seq: 55 },
    });

    engine.recordLocalLessonChange('0003', false);
    scheduler.runByDelay(2000);
    await new Promise((r) => setTimeout(r, 10));

    assert.equal(bridge.readRecord('0003').podcast?.committedPositionMs, 240_000);
    assert.equal(bridge.readRecord('0003').podcast?.committedSegmentIndex, 14);

    // Offline failure marks offline & retains dirty lesson, then recovers on syncNow
    transport.failWithNetwork = true;
    bridge.records.set('0004', makeRecord('0004', { pbPos: 120_000 }));
    engine.recordLocalLessonChange('0004', true);
    await new Promise((r) => setTimeout(r, 10));
    assert.equal(engine.getSnapshot().status, 'offline');
    assert.equal(engine.getSnapshot().pendingCount, 1);

    transport.failWithNetwork = false;
    assert.equal(await engine.syncNow(), true);
    assert.equal(engine.getSnapshot().status, 'synced');
    assert.equal(engine.getSnapshot().pendingCount, 0);

    // 401 DEVICE_REVOKED clears credentials + shows notice while preserving all local progress
    transport.failWithRevoked = true;
    await engine.syncNow();
    const snap = engine.getSnapshot();
    assert.equal(snap.linked, false);
    assert.equal(snap.status, 'unlinked');
    assert.equal(snap.revokedNotice, true);
    assert.equal(bridge.readRecord('0003').podcast?.committedPositionMs, 240_000);
    assert.equal(bridge.readRecord('0004').podcast?.committedPositionMs, 120_000);

    engine.dispose();
  });

  test('supports renameSelf, removeDevice, and leaveGroup cleanly', async () => {
    const kv = createMemoryKeyValue();
    const bridge = new FakeProgressBridge();
    const transport = createFakeTransport();
    const scheduler = new FakeTimerScheduler();

    const engine = new SyncEngine({
      kv,
      transport,
      bridge,
      setTimer: scheduler.setTimer,
      clearTimer: scheduler.clearTimer,
    });
    engine.init();
    await engine.claimPairingCode('K7M9P2XR');

    assert.equal(await engine.renameSelf('我的主力手机'), true);
    assert.equal(JSON.parse(kv.data.get(SYNC_STATE_STORAGE_KEY)!).deviceName, '我的主力手机');
    assert.equal(engine.getSnapshot().deviceName, 'Mini Program');
    assert.equal(engine.getSnapshot().devices[0].deviceName, 'Mini Program');

    assert.equal(await engine.removeDevice('dev-ipad-2'), true);
    assert.equal(engine.getSnapshot().devices.length, 1);

    await engine.leaveGroup();
    assert.equal(engine.getSnapshot().linked, false);
    assert.equal(kv.get(SYNC_STATE_STORAGE_KEY), '');
    engine.dispose();
  });
});

test('one corrupt cached device leaves valid labels, membership and pending progress intact', () => {
  const kv = createMemoryKeyValue(), scheduler = new FakeTimerScheduler();
  const row = {deviceId: 'me', deviceName: 'Old Phone', platform: 'wechat',
    createdAtMs: 1, lastSeenAtMs: 2, isCurrent: true};
  kv.set(SYNC_STATE_STORAGE_KEY, JSON.stringify({
    groupId: 'g', deviceId: 'me', deviceToken: '1'.repeat(64), lastSyncedSeq: 42,
    dirtyLessonIds: ['0001'], devices: [null, row, {}, {...row, deviceId: 'peer', isCurrent: false, platform: 'web'}],
  }));
  const engine = new SyncEngine({kv, transport: createFakeTransport(), bridge: new FakeProgressBridge(),
    setTimer: scheduler.setTimer, clearTimer: scheduler.clearTimer});
  const snap = engine.init();
  assert.equal(snap.linked, true);
  assert.equal(snap.groupId, 'g');
  assert.equal(snap.deviceId, 'me');
  assert.equal(snap.lastSyncedSeq, 42);
  assert.equal(snap.pendingCount, 1);
  assert.deepEqual(snap.devices.map(d => [d.deviceId, d.deviceName]), [['me', 'Mini Program'], ['peer', 'Web']]);
  engine.dispose();
});

test('stored and refreshed devices use platform labels without renaming records or conflating IDs', async () => {
  const kv = createMemoryKeyValue(), transport = createFakeTransport(), scheduler = new FakeTimerScheduler();
  const base = {createdAtMs: 1, lastSeenAtMs: 2, isCurrent: false};
  const devices = [
    {...base, deviceId: 'me', platform: 'wechat', deviceName: 'Old Phone', isCurrent: true},
    {...base, deviceId: 'peer', platform: 'wechat', deviceName: 'Tablet'},
    {...base, deviceId: 'browser', platform: 'web', deviceName: 'Chrome on macOS'},
    {...base, deviceId: 'other', platform: 'web', deviceName: 'Web Browser'},
    {...base, deviceId: 'native', platform: 'ipad', deviceName: 'My iPad'},
    {...base, deviceId: 'future', platform: 'unknown', deviceName: 'My Device'},
  ];
  const labels = ['Mini Program','Mini Program','Web','Web','My iPad','My Device'];
  const names = (rows: readonly SyncDeviceSummary[]) => rows.map(d => d.deviceName);
  kv.set(SYNC_STATE_STORAGE_KEY, JSON.stringify({
    groupId: 'g', deviceId: 'me', deviceToken: '1'.repeat(64), deviceName: 'Old Phone', devices,
  }));
  let renames = 0;
  transport.renameSelf = async () => { renames++; throw new Error('unexpected rename'); };
  transport.listDevices = async () => ({devices, serverTimeMs: 10});
  const engine = new SyncEngine({kv, transport, bridge: new FakeProgressBridge(),
    setTimer: scheduler.setTimer, clearTimer: scheduler.clearTimer});
  const cached = engine.init();
  assert.equal(cached.deviceName, 'Mini Program');
  assert.deepEqual(names(cached.devices), labels);
  assert.deepEqual(names(await engine.refreshDevices()), labels);
  assert.deepEqual(JSON.parse(kv.data.get(SYNC_STATE_STORAGE_KEY)!).devices, devices);
  assert.equal(JSON.parse(kv.data.get(SYNC_STATE_STORAGE_KEY)!).deviceName, 'Old Phone');
  transport.listDevices = async () => { throw new Error('offline'); };
  assert.deepEqual(names(await engine.refreshDevices()), labels);
  assert.equal(await engine.removeDevice('other'), true);
  assert.deepEqual(transport.revokedTargets, ['other']);
  assert.deepEqual(engine.getSnapshot().devices.map(d => d.deviceId), ['me','peer','browser','native','future']);
  assert.equal(renames, 0);
  engine.dispose();
});

test('new create and claim ignore the cached host name, including when the ticket was consumed by web', async () => {
  const kv = createMemoryKeyValue(), transport = createFakeTransport(), scheduler = new FakeTimerScheduler();
  kv.set(SYNC_STATE_STORAGE_KEY, JSON.stringify({
    groupId: 'g', deviceId: 'dev-wechat-1', deviceToken: '1'.repeat(64), deviceName: 'Old Phone',
  }));
  const sent: string[] = [];
  const create = transport.pairCreate, claim = transport.pairClaim, status = transport.pairStatus;
  transport.pairCreate = async p => { sent.push(p.deviceName); return create(p); };
  transport.pairClaim = async p => { sent.push(p.deviceName); return claim(p); };
  transport.pairStatus = async p => ({...await status(p), status: 'consumed',
    claimedDevice: {deviceId: 'web-1', deviceName: 'Edge', platform: 'web', consumedAtMs: 1}});
  let counter = 0;
  transport.makePairAttemptKey = async () => (++counter).toString().padStart(64, '0');
  const engine = new SyncEngine({kv, transport, bridge: new FakeProgressBridge(),
    setTimer: scheduler.setTimer, clearTimer: scheduler.clearTimer});
  await engine.createPairingCode();
  assert.equal(engine.getSnapshot().lastClaimedDevice?.deviceName, 'Web');
  assert.equal(await engine.claimPairingCode('23456789'), true);
  assert.deepEqual(sent, ['Mini Program', 'Mini Program']);
  assert.deepEqual(engine.getSnapshot().devices.map(d => d.deviceName), ['Mini Program', 'iPad Pro']);
  engine.dispose();
});

for (const action of ['create', 'claim'] as const) {
  test('pre-upgrade ' + action + ' recovery replays the original name without displaying it', async () => {
    const kv = createMemoryKeyValue(), transport = createFakeTransport(), scheduler = new FakeTimerScheduler();
    const attemptKey = 'e'.repeat(64), deviceName = 'Legacy model', now = 1_760_000_000_000;
    const extra = action === 'claim' ? {code: 'K7M9P2XR', confirmation: 'consent'} : {};
    kv.set('ep_sync_pair_attempt_v1', JSON.stringify({
      action, callerId: '', deviceName, code: '', ...extra, attemptKey, createdAtMs: now - 10,
    }));
    const sent: unknown[] = [];
    const create = transport.pairCreate, claim = transport.pairClaim;
    transport.makePairAttemptKey = async () => { throw new Error('unexpected new attempt'); };
    transport.pairCreate = async p => { sent.push(p); return create(p); };
    transport.pairClaim = async p => { sent.push(p); return claim(p); };
    const engine = new SyncEngine({kv, transport, bridge: new FakeProgressBridge(), now: () => now,
      setTimer: scheduler.setTimer, clearTimer: scheduler.clearTimer});
    engine.init();
    await engine.recoverPendingPairing();
    assert.deepEqual(sent, [{token: undefined, platform: 'wechat', deviceName, attemptKey, ...extra}]);
    assert.equal(kv.get('ep_sync_pair_attempt_v1'), '');
    assert.equal(engine.getSnapshot().deviceName, 'Mini Program');
    assert.equal(engine.getSnapshot().devices[0].deviceName, 'Mini Program');
    engine.dispose();
  });
}

test('lost create response reopens Refresh and reuses the persisted request', async () => {
  const kv = createMemoryKeyValue(), bridge = new FakeProgressBridge();
  const transport = createFakeTransport(), scheduler = new FakeTimerScheduler();
  const proofs: Array<string|undefined> = [];
  const original = transport.pairCreate.bind(transport);
  let generated = 0;
  transport.makePairAttemptKey = async () => (++generated).toString(16).padStart(64, '0');
  transport.pairCreate = async params => {
    proofs.push(params.attemptKey);
    const ticket = await original(params);
    if (proofs.length === 1) throw new SyncApiError({status:504,code:'UPSTREAM_TIMEOUT',message:'timeout'});
    return ticket;
  };
  const options = {kv,bridge,transport,now:()=>1760000000000,setTimer:scheduler.setTimer,clearTimer:scheduler.clearTimer};
  let engine = new SyncEngine(options);
  engine.init();
  await assert.rejects(engine.createPairingCode(), /timeout/);
  assert.equal(engine.getSnapshot().pendingPairAction, 'create');
  engine.dispose();
  engine = new SyncEngine(options);
  const restarted = engine.init();
  assert.equal(restarted.pairOutcome, 'unknownOutcome');
  assert.equal(restarted.pendingPairAction, 'create');
  assert.equal(restarted.activeTicket, null);
  const created = await engine.createPairingCode();
  assert.equal(created?.displayCode, 'K7M9-P2XR');
  assert.equal(engine.getSnapshot().pendingPairAction, undefined);
  assert.equal(engine.getSnapshot().ticketVerified, true);
  assert.equal(proofs.length, 2);
  assert.equal(proofs[0], proofs[1]);
  assert.equal(generated, 1);
  assert.equal(kv.get('ep_sync_pair_attempt_v1'), '');
  let claims = 0;
  transport.pairClaim = async () => { claims++; throw new Error('unexpected claim'); };
  assert.equal(await engine.claimPairingCode('k7m9-p2xr'), false);
  assert.equal(engine.getSnapshot().errorCode, 'OWN_PAIRING_CODE');
  engine.clearActiveTicket();
  assert.equal(await engine.claimPairingCode('K7M9P2XR'), false);
  assert.equal(claims, 0);
  engine.dispose();
});

test('lost claim response is recovered using the same persisted random proof after restart', async () => {
  const kv = createMemoryKeyValue();
  const bridge = new FakeProgressBridge();
  const transport = createFakeTransport();
  const scheduler = new FakeTimerScheduler();
  const proofs: Array<string|undefined> = [];
  let inspectCalls = 0;
  const original = transport.pairClaim.bind(transport);
  transport.makePairAttemptKey = async () => 'd'.repeat(64);
  transport.pairInspect = async () => { inspectCalls++; return {kind:'NEW_CONNECTION',expiresAtMs:1760000300000}; };
  transport.pairClaim = async params => {
    proofs.push(params.attemptKey);
    const result = await original(params);
    if (proofs.length === 1) throw new SyncApiError({status:502,code:'UPSTREAM_UNREACHABLE',message:'lost response'});
    return result;
  };
  const options = {kv,bridge,transport,now:()=>1760000000000,setTimer:scheduler.setTimer,clearTimer:scheduler.clearTimer};
  let engine = new SyncEngine(options);
  engine.init();
  assert.equal(await engine.claimPairingCode('K7M9P2XR'),false);
  assert.equal(engine.getSnapshot().pairOutcome,'unknownOutcome');
  assert.equal(engine.getSnapshot().pendingPairAction,'claim');
  engine.dispose();
  engine = new SyncEngine(options);
  engine.init();
  assert.equal(engine.getSnapshot().pairOutcome,'unknownOutcome');
  assert.equal(engine.getSnapshot().pendingPairAction,'claim');
  await engine.recoverPendingPairing();
  assert.equal(engine.getSnapshot().pairOutcome,'completed');
  assert.deepEqual(proofs,['d'.repeat(64),'d'.repeat(64)]);
  assert.equal(inspectCalls,1);
  assert.equal(kv.get('ep_sync_pair_attempt_v1'),'');
  engine.dispose();
});

test('M01 manual sync coalesces repeated calls and rejects stale success after failure', async () => {
  const kv=createMemoryKeyValue(), bridge=new FakeProgressBridge(), transport=createFakeTransport(), scheduler=new FakeTimerScheduler();
  const engine=new SyncEngine({kv,bridge,transport,now:()=>1760000000000,setTimer:scheduler.setTimer,clearTimer:scheduler.clearTimer});
  engine.init();
  assert.equal(await engine.syncNow(),false);
  await engine.claimPairingCode('K7M9P2XR');
  const before=transport.pullSinceSeqs.length;
  const one=engine.syncNow(), two=engine.syncNow();
  assert.equal(one,two);
  assert.equal(await one,true);
  assert.equal(transport.pullSinceSeqs.length,before+1);
  transport.pullPages.push({serverSeq:engine.getSnapshot().lastSyncedSeq,hasMore:true,lessons:[],lastOpened:null});
  assert.equal(await engine.syncNow(),false);
  assert.equal(engine.getSnapshot().remoteChecked,false);
  transport.failWithNetwork=true;
  assert.equal(await engine.syncNow(),false);
  transport.failWithNetwork=false;
  transport.failWithRevoked=true;
  assert.equal(await engine.syncNow(),false);
  assert.equal(engine.getSnapshot().linked,false);
  engine.dispose();
});

test('SRV-03 pairInspect ALREADY_CONNECTED returns early without calling pairClaim', async () => {
  const kv = createMemoryKeyValue();
  const bridge = new FakeProgressBridge();
  const transport = createFakeTransport();
  const scheduler = new FakeTimerScheduler();
  let inspectCalls = 0;
  let claimCalls = 0;
  const origClaim = transport.pairClaim.bind(transport);
  transport.pairInspect = async () => {
    inspectCalls += 1;
    return { kind: 'ALREADY_CONNECTED', expiresAtMs: 1760000300000 };
  };
  transport.pairClaim = async (params) => {
    claimCalls += 1;
    return origClaim(params);
  };
  const engine = new SyncEngine({
    kv,
    bridge,
    transport,
    now: () => 1760000000000,
    setTimer: scheduler.setTimer,
    clearTimer: scheduler.clearTimer,
  });
  engine.init();

  // First create a group so the device is already linked.
  await engine.createPairingCode();
  const beforeGroup = engine.getSnapshot().groupId;
  const beforeDevice = engine.getSnapshot().deviceId;
  assert.equal(engine.getSnapshot().linked, true);

  // Inspect returns ALREADY_CONNECTED for a code from another device in the same group.
  const ok = await engine.claimPairingCode('B2CD2345');
  assert.equal(ok, true);
  assert.equal(inspectCalls, 1);
  assert.equal(claimCalls, 0, 'ALREADY_CONNECTED must not consume ticket via pairClaim');
  assert.equal(engine.getSnapshot().pairOutcome, 'alreadyConnected');
  assert.equal(engine.getSnapshot().groupId, beforeGroup);
  assert.equal(engine.getSnapshot().deviceId, beforeDevice);
  engine.dispose();
});

test('SRV-14 mapSyncErrorMessage returns concise English for all E1 pairing/consent/recovery codes', async () => {
  const { mapSyncErrorMessage } = await import('./syncModels');
  const codes = [
    'SYNC_NOT_CONFIGURED',
    'CODE_NOT_FOUND',
    'INVALID_CODE',
    'CODE_EXPIRED',
    'CODE_USED',
    'OWN_PAIRING_CODE',
    'PAIR_CANCELLED',
    'MERGE_CONFIRMATION_REQUIRED',
    'INVALID_PAIR_ATTEMPT',
    'PAIR_ATTEMPT_MISMATCH',
    'PAIR_ATTEMPT_EXPIRED',
    'PAIR_ATTEMPT_CHANGED',
    'MISSING_TOKEN',
    'INCOMPLETE_PULL',
    'SYNC_PERSIST_FAILED',
    'INVALID_NAME',
    'GROUP_FULL',
    'DEVICE_NOT_FOUND',
    'DEVICE_REVOKED',
    'UNAUTHORIZED',
    'RATE_LIMITED',
    'UPSTREAM_TIMEOUT',
    'UPSTREAM_UNREACHABLE',
    'PAYLOAD_TOO_LARGE',
    'DB_UNAVAILABLE',
    'INTERNAL_ERROR',
    'INVALID_QUERY',
    'INVALID_JSON',
    'INVALID_PLATFORM',
    'INVALID_LESSON_ID',
    'INVALID_POSITION',
    'TOO_MANY_LESSONS',
    'DUPLICATE_LESSON_ID',
  ];
  for (const code of codes) {
    const mapped = mapSyncErrorMessage(new SyncApiError({ status: 400, code, message: 'raw' }));
    assert.equal(mapped.code, code);
    assert.ok(mapped.message.length > 0 && mapped.message !== 'raw', `missing English copy for ${code}`);
    assert.doesNotMatch(mapped.message, /[\u4e00-\u9fff]/, `unexpected Chinese copy for ${code}`);
  }
  const rl = mapSyncErrorMessage(new SyncApiError({ status: 429, code: 'RATE_LIMITED', message: 'raw', retryAfterSec: 12 }));
  assert.match(rl.message, /12s/);
});

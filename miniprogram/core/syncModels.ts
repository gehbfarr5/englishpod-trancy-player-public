/**
 * ============================================================================
 *  多端进度同步核心数据契约与纯函数（core/syncModels.ts —— 零平台依赖）
 * ============================================================================
 *  规范来源：EP-SYNC-001 v1.0（与 sync_server Go DTO 完全一一对应）
 *  约束：严禁引用 wx.*、DOM 或 Node 专属 API。
 * ============================================================================
 */

import { LessonLearningRecord } from './learningRecord';
import { AudioTrackKey } from './types';

export const SYNC_SCHEMA_VERSION = 1;
export const MINI_PROGRAM_DEVICE_NAME = 'Mini Program';
export const SYNC_STATE_STORAGE_KEY = 'ep_sync_v1_state';
export const CANONICAL_LESSON_COUNT = 335;
export const SYNC_PUSH_CHUNK_SIZE = 335;
export const SYNC_DEBOUNCE_MS = 2000;
export const SYNC_HEARTBEAT_INTERVAL_MS = 45000;
export const SYNC_IDLE_PULL_INTERVAL_MS = 180000;
export const SYNC_PAIR_POLL_INTERVAL_MS = 2000;
export const SYNC_PULL_MIN_INTERVAL_MS = 10000;
export const MAX_TRACK_DURATION_MS = 7_200_000;
export const MAX_SEGMENT_INDEX = 5000;

/** 31 位无歧义配对码字符表（剔除 0, O, 1, I, L）。 */
export const PAIRING_ALPHABET = '23456789ABCDEFGHJKMNPQRSTUVWXYZ';
export const PAIRING_CODE_LENGTH = 8;

const PAIRING_CHAR_SET = new Set(PAIRING_ALPHABET.split(''));

export type SyncPlatform = 'ios' | 'ipad' | 'android' | 'web' | 'wechat' | 'harmonyos';

export type SyncConnectionStatus = 'unlinked' | 'synced' | 'syncing' | 'offline' | 'error';

export type PairingTicketStatus = 'pending' | 'consumed' | 'expired';

export interface SyncKeyValuePort {
  get(key: string): unknown;
  set(key: string, value: string): boolean;
  remove(key: string): boolean;
}

export interface SyncDeviceSummary {
  readonly deviceId: string;
  readonly deviceName: string;
  readonly platform: SyncPlatform | string;
  readonly createdAtMs: number;
  readonly lastSeenAtMs: number;
  readonly isCurrent: boolean;
}

export interface PairingTicket {
  readonly groupId: string;
  readonly deviceId: string;
  readonly deviceToken?: string;
  readonly code: string;
  readonly displayCode: string;
  readonly qrPayload: string;
  readonly expiresAtMs: number;
  readonly serverTimeMs: number;
}

export interface ClaimedDeviceInfo {
  readonly deviceId: string;
  readonly deviceName: string;
  readonly platform: string;
  readonly consumedAtMs: number;
}

// Preserve the stored name and device identity. Only the display label is platform-specific.
export function withSyncDeviceLabel<T extends SyncDeviceSummary | ClaimedDeviceInfo>(device: T): T {
  const name = device.platform === 'wechat' ? MINI_PROGRAM_DEVICE_NAME
    : device.platform === 'web' ? 'Web' : device.deviceName;
  return name === device.deviceName ? device : { ...device, deviceName: name };
}

export interface PairingStatusResult {
  readonly code: string;
  readonly displayCode: string;
  readonly status: PairingTicketStatus;
  readonly expiresAtMs: number;
  readonly serverTimeMs: number;
  readonly claimedDevice?: ClaimedDeviceInfo;
}

export interface PairInspection {
  readonly kind: 'NEW_CONNECTION' | 'MERGE_REQUIRED' | 'ALREADY_CONNECTED';
  readonly expiresAtMs: number;
  readonly confirmation?: string;
}
export type PairOutcome = 'none' | 'connected' | 'completed' | 'syncPending' | 'alreadyConnected' | 'unknownOutcome';

export interface ClaimPairResult {
  readonly groupId: string;
  readonly deviceId: string;
  readonly deviceToken?: string;
  readonly serverSeq: number;
  readonly serverTimeMs: number;
  readonly devices: readonly SyncDeviceSummary[];
  readonly merged?: boolean;
  readonly alreadyInGroup?: boolean;
}

export interface SyncTrackPointInput {
  readonly positionMs: number;
  readonly segmentIndex?: number;
  readonly durationMs?: number;
  readonly updatedAtMs: number;
  readonly baseSeq: number;
}

export interface SyncTrackPointOutput {
  readonly positionMs: number;
  readonly segmentIndex?: number;
  readonly durationMs?: number;
  readonly updatedAtMs: number;
  readonly seq: number;
}

export interface SyncLastOpenedInput {
  readonly lessonId: string;
  readonly updatedAtMs: number;
  readonly baseSeq: number;
}

export interface SyncLastOpenedOutput {
  readonly lessonId: string;
  readonly updatedAtMs: number;
  readonly seq: number;
}

export interface SyncLessonPushInput {
  readonly lessonId: string;
  readonly lessonCompleted: boolean;
  readonly completedAtMs?: number;
  readonly pb?: SyncTrackPointInput;
  readonly dg?: SyncTrackPointInput;
}

export interface SyncPushRequest {
  readonly lessons: readonly SyncLessonPushInput[];
  readonly lastOpened?: SyncLastOpenedInput;
}

export interface SyncRejectedConflict {
  readonly lessonId: string;
  readonly track: AudioTrackKey;
  readonly reason: string;
  readonly serverTrack: SyncTrackPointOutput;
}

export interface SyncPushResult {
  readonly groupId?: string;
  readonly serverSeq: number;
  readonly devicesRev?: number;
  readonly serverTimeMs: number;
  readonly acceptedLessons: readonly string[];
  readonly rejectedConflicts: readonly SyncRejectedConflict[];
  readonly lastOpened?: SyncLastOpenedOutput | null;
}

export interface SyncLessonPullOutput {
  readonly lessonId: string;
  readonly lessonCompleted: boolean;
  readonly completedAtMs?: number;
  readonly seq: number;
  readonly pb: SyncTrackPointOutput | null;
  readonly dg: SyncTrackPointOutput | null;
}

export interface SyncPullResult {
  readonly groupId?: string;
  readonly serverSeq: number;
  readonly devicesRev?: number;
  readonly serverTimeMs: number;
  readonly hasMore: boolean;
  readonly lastOpened: SyncLastOpenedOutput | null;
  readonly lessons: readonly SyncLessonPullOutput[];
}

export interface SyncBidirectionalRequest {
  readonly sinceSeq: number;
  readonly limit?: number;
  readonly lessons?: readonly SyncLessonPushInput[];
  readonly lastOpened?: SyncLastOpenedInput;
}

export interface SyncBidirectionalResult {
  readonly groupId: string;
  readonly serverSeq: number;
  readonly devicesRev: number;
  readonly serverTimeMs: number;
  readonly hasMore: boolean;
  readonly acceptedLessons: readonly string[];
  readonly rejectedConflicts: readonly SyncRejectedConflict[];
  readonly lastOpened: SyncLastOpenedOutput | null;
  readonly lessons: readonly SyncLessonPullOutput[];
}

export interface SyncErrorPayload {
  readonly status: number;
  readonly code: string;
  readonly message: string;
  readonly retryAfterSec?: number;
}

export class SyncApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly retryAfterSec?: number;

  constructor(payload: SyncErrorPayload) {
    super(payload.message);
    this.name = 'SyncApiError';
    this.status = payload.status;
    this.code = payload.code;
    this.retryAfterSec = payload.retryAfterSec;
  }
}

export interface PersistedSyncState {
  schemaVersion: number;
  groupId: string;
  deviceId: string;
  deviceToken: string;
  deviceName: string;
  lastSyncedSeq: number;
  lastSyncedAtMs: number;
  clockOffsetMs: number;
  trackBaseSeq: Record<string, number>;
  lastOpenedSeq: number;
  dirtyLessonIds: string[];
  dirtyLastOpened: boolean;
  devices: SyncDeviceSummary[];
}

export interface SyncEngineSnapshot {
  readonly linked: boolean;
  readonly hasLinkedPeers: boolean;
  readonly status: SyncConnectionStatus;
  readonly groupId: string;
  readonly deviceId: string;
  readonly deviceName: string;
  readonly lastSyncedSeq: number;
  readonly lastSyncedAtMs: number;
  readonly pendingCount: number;
  readonly devices: readonly SyncDeviceSummary[];
  readonly activeTicket: PairingTicket | null;
  readonly pairOutcome?: PairOutcome;
  /** Action only. Recovery keys and submitted codes stay inside the engine. */
  readonly pendingPairAction?: 'create' | 'claim';
  readonly pairingBusy?: boolean;
  readonly ticketVerified?: boolean;
  readonly remoteChecked?: boolean;
  readonly pairingRemainingMs?: number;
  readonly ticketStatus: PairingTicketStatus | null;
  readonly lastClaimedDevice: ClaimedDeviceInfo | null;
  readonly errorMessage: string;
  readonly errorCode: string;
  readonly revokedNotice: boolean;
}

export interface SyncTransport {
  makePairAttemptKey?(): Promise<string>;
  pairCreate(params: {
    token?: string;
    attemptKey?: string;
    deviceName: string;
    platform: SyncPlatform;
  }): Promise<PairingTicket>;
  pairStatus(params: { token: string; code: string }): Promise<PairingStatusResult>;
  pairInspect?(params: { token?: string; code: string }): Promise<PairInspection>;
  pairClaim(params: {
    token?: string;
    code: string;
    confirmation?: string;
    attemptKey?: string;
    deviceName: string;
    platform: SyncPlatform;
  }): Promise<ClaimPairResult>;
  push(params: { token: string; payload: SyncPushRequest }): Promise<SyncPushResult>;
  pull(params: { token: string; sinceSeq: number }): Promise<SyncPullResult>;
  sync?(params: { token: string; payload: SyncBidirectionalRequest }): Promise<SyncBidirectionalResult>;
  listDevices(params: { token: string }): Promise<{
    serverTimeMs: number;
    devices: readonly SyncDeviceSummary[];
  }>;
  renameSelf(params: { token: string; deviceName: string }): Promise<{
    serverTimeMs: number;
    device: SyncDeviceSummary;
  }>;
  revokeDevice(params: { token: string; deviceId: string }): Promise<{
    serverTimeMs: number;
    revokedDeviceId: string;
  }>;
}

export interface SyncProgressBridge {
  readRecord(lessonId: string): LessonLearningRecord;
  readAllNonEmptyRecords(): LessonLearningRecord[];
  lastOpenedLessonId(): string;
  applyRemoteSync(params: {
    lessons: readonly SyncLessonPullOutput[];
    lastOpened: SyncLastOpenedOutput | null;
  }): boolean;
}

/** 校验 4 位课程 ID 是否属于标准 335 课集合（0001..0120 及 0151..0365，排除 0121..0150）。 */
export function isValidCanonicalLessonId(id: string): boolean {
  if (typeof id !== 'string' || !/^\d{4}$/.test(id)) {
    return false;
  }
  const num = Number(id);
  return (num >= 1 && num <= 120) || (num >= 151 && num <= 365);
}

/** 提取 `epsync://v1/pair?c=XXXXXXXX` 中的查询参数 `c`（纯字符串解析，不依赖 URL 全局对象）。 */
function extractPairingCodeFromUri(uri: string): string | null {
  const qIndex = uri.indexOf('?');
  const pathPart = (qIndex >= 0 ? uri.slice(0, qIndex) : uri).toLowerCase();
  if (pathPart !== 'epsync://v1/pair' && pathPart !== 'epsync://v1/pair/') {
    return null;
  }
  if (qIndex < 0) {
    return null;
  }
  const query = uri.slice(qIndex + 1);
  for (const part of query.split('&')) {
    const eq = part.indexOf('=');
    const key = (eq >= 0 ? part.slice(0, eq) : part).trim().toLowerCase();
    if (key === 'c') {
      const val = eq >= 0 ? part.slice(eq + 1) : '';
      try {
        return decodeURIComponent(val.replace(/\+/g, ' '));
      } catch {
        return val;
      }
    }
  }
  return null;
}

/**
 * 归一化设备配对码：支持原始 8 位码、含连字符/空格、小写及 `epsync://v1/pair?c=...` URI。
 */
export function normalizePairingCode(raw: string): string | null {
  if (typeof raw !== 'string') {
    return null;
  }
  let s = raw.trim();
  if (!s) {
    return null;
  }
  if (s.toLowerCase().startsWith('epsync://')) {
    const extracted = extractPairingCodeFromUri(s);
    if (!extracted) {
      return null;
    }
    s = extracted.trim();
  }

  let out = '';
  for (let i = 0; i < s.length; i += 1) {
    let ch = s[i];
    if (ch === '-' || ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r') {
      continue;
    }
    if (ch >= 'a' && ch <= 'z') {
      ch = ch.toUpperCase();
    }
    if (!PAIRING_CHAR_SET.has(ch)) {
      return null;
    }
    out += ch;
  }
  return out.length === PAIRING_CODE_LENGTH ? out : null;
}

export function formatDisplayCode(code: string): string {
  const clean = normalizePairingCode(code);
  if (!clean) {
    return code;
  }
  return `${clean.slice(0, 4)}-${clean.slice(4)}`;
}

/** 用于输入框实时过滤与自动分段 `XXXX-XXXX`。 */
export function formatCodeInput(raw: string): string {
  if (typeof raw !== 'string') {
    return '';
  }
  const trimmed = raw.trim();
  if (trimmed.toLowerCase().startsWith('epsync://')) {
    const normalized = normalizePairingCode(trimmed);
    if (normalized) {
      return formatDisplayCode(normalized);
    }
  }
  let clean = '';
  for (let i = 0; i < raw.length; i += 1) {
    const ch = raw[i].toUpperCase();
    if (PAIRING_CHAR_SET.has(ch)) {
      clean += ch;
      if (clean.length >= PAIRING_CODE_LENGTH) {
        break;
      }
    }
  }
  return clean.length > 4 ? `${clean.slice(0, 4)}-${clean.slice(4)}` : clean;
}

export function buildQrPayload(code: string): string {
  const normalized = normalizePairingCode(code) ?? code.trim().toUpperCase();
  return `epsync://v1/pair?c=${normalized}`;
}

/** 清理设备名称：剥离控制字符和 HTML 符号，压缩空白并截断至 32 个字符。 */
export function sanitizeDeviceName(raw: string, fallback = MINI_PROGRAM_DEVICE_NAME): string {
  if (typeof raw !== 'string') {
    return fallback;
  }
  let filtered = '';
  for (let i = 0; i < raw.length; i += 1) {
    const code = raw.charCodeAt(i);
    const ch = raw[i];
    if (code < 32 || code === 127) {
      continue;
    }
    if (ch === '<' || ch === '>' || ch === '&' || ch === '"' || ch === "'") {
      continue;
    }
    filtered += ch;
  }
  const collapsed = filtered.trim().replace(/\s+/g, ' ');
  if (!collapsed) {
    return fallback;
  }
  return Array.from(collapsed).slice(0, 32).join('').trim() || fallback;
}

export function createEmptyPersistedState(defaultDeviceName = MINI_PROGRAM_DEVICE_NAME): PersistedSyncState {
  return {
    schemaVersion: SYNC_SCHEMA_VERSION,
    groupId: '',
    deviceId: '',
    deviceToken: '',
    deviceName: sanitizeDeviceName(defaultDeviceName),
    lastSyncedSeq: 0,
    lastSyncedAtMs: 0,
    clockOffsetMs: 0,
    trackBaseSeq: {},
    lastOpenedSeq: 0,
    dirtyLessonIds: [],
    dirtyLastOpened: false,
    devices: [],
  };
}

export function trackBaseKey(lessonId: string, track: AudioTrackKey): string {
  return `${lessonId}:${track}`;
}

export function mapSyncErrorMessage(err: unknown): { code: string; message: string } {
  if (err instanceof SyncApiError) {
    switch (err.code) {
      case 'SYNC_NOT_CONFIGURED':
        return { code: err.code, message: 'Sync service is not configured yet.' };
      case 'CODE_NOT_FOUND':
      case 'INVALID_CODE':
        return { code: err.code, message: 'Invalid pairing code.' };
      case 'CODE_EXPIRED':
        return { code: err.code, message: 'Pairing code expired.' };
      case 'CODE_USED':
        return { code: err.code, message: 'Pairing code already used.' };
      case 'OWN_PAIRING_CODE':
        return { code: err.code, message: 'Use this code on another device.' };
      case 'PAIR_CANCELLED':
        return { code: err.code, message: 'Pairing cancelled.' };
      case 'MERGE_CONFIRMATION_REQUIRED':
        return { code: err.code, message: 'Confirm merging devices to continue.' };
      case 'INVALID_PAIR_ATTEMPT':
        return { code: err.code, message: 'Invalid pairing attempt. Try again.' };
      case 'PAIR_ATTEMPT_MISMATCH':
        return { code: err.code, message: 'Pairing request does not match. Try again.' };
      case 'PAIR_ATTEMPT_EXPIRED':
        return { code: err.code, message: 'Pairing attempt expired. Start again.' };
      case 'PAIR_ATTEMPT_CHANGED':
        return { code: err.code, message: 'Device membership changed. Try again.' };
      case 'MISSING_TOKEN':
        return { code: err.code, message: 'Missing device credentials. Try again.' };
      case 'INCOMPLETE_PULL':
        return { code: err.code, message: 'Sync incomplete. Try again.' };
      case 'SYNC_PERSIST_FAILED':
        return { code: err.code, message: 'Could not save sync state locally.' };
      case 'INVALID_NAME':
        return { code: err.code, message: 'Device name cannot be empty.' };
      case 'GROUP_FULL':
        return { code: err.code, message: 'Sync group limit reached (10 devices).' };
      case 'DEVICE_NOT_FOUND':
        return { code: err.code, message: 'Device not found in sync group.' };
      case 'DEVICE_REVOKED':
      case 'UNAUTHORIZED':
        return { code: err.code, message: 'Device disconnected. Local progress is preserved.' };
      case 'RATE_LIMITED':
        return {
          code: err.code,
          message: err.retryAfterSec
            ? `Too many requests. Try again in ${err.retryAfterSec}s.`
            : 'Too many requests. Try again later.',
        };
      case 'UPSTREAM_TIMEOUT':
        return { code: err.code, message: 'Connection timed out. Changes are queued.' };
      case 'UPSTREAM_UNREACHABLE':
        return { code: err.code, message: 'Server unavailable. Changes are queued.' };
      case 'PAYLOAD_TOO_LARGE':
        return { code: err.code, message: 'Sync payload is too large.' };
      case 'DB_UNAVAILABLE':
      case 'INTERNAL_ERROR':
        return { code: err.code, message: 'Sync service unavailable. Try again later.' };
      case 'INVALID_QUERY':
      case 'INVALID_JSON':
      case 'INVALID_PLATFORM':
      case 'INVALID_LESSON_ID':
      case 'INVALID_POSITION':
      case 'TOO_MANY_LESSONS':
      case 'DUPLICATE_LESSON_ID':
        return { code: err.code, message: 'Sync request rejected. Update and try again.' };
      default:
        return { code: err.code || 'SYNC_ERROR', message: err.message || 'Sync failed. Try again.' };
    }
  }
  const msg = err instanceof Error ? err.message : String(err);
  return { code: 'NETWORK_ERROR', message: msg || 'Network error. Try again.' };
}

import { SyncApiError, SyncKeyValuePort } from './syncModels';
const key = 'ep_sync_pair_attempt_v1';
export interface PairAttempt {
  action: 'create'|'claim'; callerId: string; deviceName: string; code: string; confirmation?: string; attemptKey: string; createdAtMs: number;
}
export class PairAttemptJournal {
  constructor(private readonly kv: SyncKeyValuePort, private readonly now: () => number) {}
  read(): PairAttempt|null {
    const raw = this.kv.get(key);
    if (typeof raw !== 'string' || !raw) return null;
    const data = JSON.parse(raw) as PairAttempt;
    if (!data || !/^[a-f0-9]{64}$/.test(data.attemptKey)) throw new Error('Invalid pending pairing attempt');
    return data;
  }
  async begin(params: Omit<PairAttempt,'attemptKey'|'createdAtMs'>, random: () => Promise<string>): Promise<PairAttempt> {
    const prior = this.read();
    if (prior) {
      if (prior.action !== params.action || prior.code !== params.code) throw new Error('Recover the previous pairing attempt first.');
      return prior;
    }
    const attemptKey = await random();
    if (!/^[a-f0-9]{64}$/.test(attemptKey)) throw new Error('Invalid secure random');
    const data = {...params, attemptKey, createdAtMs:this.now()};
    const raw = JSON.stringify(data);
    if (!this.kv.set(key,raw) || this.kv.get(key) !== raw) throw new Error('Pairing recovery could not be saved');
    return data;
  }
  validate(data: PairAttempt, currentId: string): void {
    if ((data.callerId && data.callerId !== currentId) || this.now()-data.createdAtMs >= 86400000) throw new Error('Previous pairing recovery unavailable');
  }
  clear(): void { this.kv.remove(key); }
  static definitive(error: unknown): boolean {
    return error instanceof SyncApiError && ['INVALID_CODE','CODE_NOT_FOUND','CODE_EXPIRED','CODE_USED','GROUP_FULL','MERGE_CONFIRMATION_REQUIRED','INVALID_PAIR_ATTEMPT','INVALID_PLATFORM'].includes(error.code);
  }
}

import 'package:englishpod_trancy/services/sync/pair_attempt_journal.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pairing recovery proof persists and is reused for the original request only', () async {
    final kv = InMemorySyncKeyValueStore();
    var journal = PairAttemptJournal(kv);
    final first = await journal.begin(action:'claim',callerId:'a',deviceName:'A',platform:'ios',code:'K7M9P2XR',confirmation:'context');
    expect(first['attemptKey'], matches(RegExp(r'^[a-f0-9]{64}$')));
    journal = PairAttemptJournal(kv);
    final replay = await journal.begin(action:'claim',callerId:'a',deviceName:'B',platform:'ios',code:'K7M9P2XR');
    expect(replay, first);
    expect(() => journal.validate(replay,'b'), throwsA(anything));
    await expectLater(journal.begin(action:'create',callerId:'a',deviceName:'A',platform:'ios'), throwsA(anything));
    await journal.clear();
    expect(await journal.read(),isNull);
  });
}

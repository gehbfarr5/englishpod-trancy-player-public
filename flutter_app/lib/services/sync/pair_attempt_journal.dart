import 'dart:convert';
import 'dart:math';

import 'sync_api_client.dart';
import 'sync_storage_bridge.dart';

const _key = 'ep_sync_pair_attempt_v1';
class PairAttemptJournal {
  final SyncKeyValueStore store;
  PairAttemptJournal(this.store);
  Future<Map<String,dynamic>?> read() async {
    final raw = await store.read(_key);
    if (raw == null || raw.isEmpty) return null;
    final data = jsonDecode(raw);
    if (data is! Map<String,dynamic>) throw const FormatException('Invalid pending pairing attempt');
    return data;
  }
  Future<Map<String,dynamic>> begin({required String action, required String callerId,
      required String deviceName, required String platform, String code = '', String? confirmation}) async {
    final prior = await read();
    if (prior != null) {
      if (prior['action'] != action || prior['code'] != code) {
        throw const SyncApiException(statusCode: 409, code: 'PAIR_OUTCOME_UNKNOWN', message: 'Recover the previous pairing attempt first.');
      }
      return prior;
    }
    final random = Random.secure();
    final proof = List.generate(32, (_) => random.nextInt(256).toRadixString(16).padLeft(2,'0')).join();
    final data = <String,dynamic>{'action':action,'callerId':callerId,'deviceName':deviceName,'platform':platform,
      'code':code,'confirmation':confirmation,'attemptKey':proof,'createdAtMs':DateTime.now().millisecondsSinceEpoch};
    final raw = jsonEncode(data);
    await store.write(_key,raw);
    if (await store.read(_key) != raw) throw StateError('Pairing recovery could not be saved');
    return data;
  }
  void validate(Map<String,dynamic> data, String currentId) {
    final caller = data['callerId'] as String;
    if (caller.isNotEmpty && caller != currentId) throw const SyncApiException(statusCode:409,code:'PAIR_OUTCOME_UNKNOWN',message:'Previous device identity changed.');
    final created = data['createdAtMs'] as int;
    if (DateTime.now().millisecondsSinceEpoch-created >= 24*60*60*1000) {
      throw const SyncApiException(statusCode:409,code:'PAIR_OUTCOME_UNKNOWN',message:'Previous pairing recovery expired.');
    }
  }
  Future<void> clear() => store.write(_key,'');
  // Only explicit, unambiguous rejection permits discarding a submitted attempt.
  static bool definitive(Object error) => error is SyncApiException &&
      ['INVALID_CODE','CODE_NOT_FOUND','CODE_EXPIRED','CODE_USED','GROUP_FULL','MERGE_CONFIRMATION_REQUIRED','INVALID_PAIR_ATTEMPT','INVALID_PLATFORM'].contains(error.code);
}

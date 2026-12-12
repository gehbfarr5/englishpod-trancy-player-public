import 'package:flutter_test/flutter_test.dart';
import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/services/sync/sync_presentation.dart';
void main(){
  PairFeedback phase(SyncPairOutcome o,{bool linked=true,bool verified=false,bool active=false,bool revoked=false})=>
    projectPairFeedback(o,linked:linked,verified:verified,active:active,revoked:revoked);
  test('M08 completion requires verified current sync and connection',(){
    expect(phase(SyncPairOutcome.connected),PairFeedback.syncing);
    expect(phase(SyncPairOutcome.completed),PairFeedback.pending);
    expect(phase(SyncPairOutcome.completed,verified:true),PairFeedback.completed);
    expect(phase(SyncPairOutcome.completed,linked:false,verified:true),PairFeedback.disconnected);
    expect(phase(SyncPairOutcome.completed,verified:true,revoked:true),PairFeedback.disconnected);
    expect(phase(SyncPairOutcome.syncPending,active:true),PairFeedback.syncing);
    expect(phase(SyncPairOutcome.unknownOutcome),PairFeedback.unknown);
    expect(phase(SyncPairOutcome.alreadyConnected,verified:true),PairFeedback.alreadyConnected);
    expect(phase(SyncPairOutcome.none,active:true),PairFeedback.connecting);
  });
}

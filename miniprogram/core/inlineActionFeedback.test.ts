import {test} from 'node:test';
import assert from 'node:assert/strict';
import {MOTION,feedbackPhase} from './motionTokens';
import {manualSyncSucceeded,manualSyncStatusLabel} from './syncPresentation';
import {SyncEngineSnapshot} from './syncModels';
const snapshot: SyncEngineSnapshot={linked:true,hasLinkedPeers:true,status:'synced',groupId:'g',deviceId:'a',deviceName:'A',lastSyncedSeq:1,lastSyncedAtMs:1,pendingCount:0,activeTicket:null,ticketStatus:null,lastClaimedDevice:null,errorMessage:'',errorCode:'',revokedNotice:false,remoteChecked:true,devices:[
 {deviceId:'a',deviceName:'A',platform:'wechat',createdAtMs:1,lastSeenAtMs:1,isCurrent:true},
 {deviceId:'b',deviceName:'B',platform:'ios',createdAtMs:1,lastSeenAtMs:1,isCurrent:false}
]};
test('M01 success requires current manual result and verified remote freshness',()=>{
 assert.equal(manualSyncSucceeded(true,snapshot),true);
 for(const s of [{...snapshot,remoteChecked:false},{...snapshot,pendingCount:1},{...snapshot,linked:false},{...snapshot,pairingBusy:true},{...snapshot,status:'offline' as const}]) assert.equal(manualSyncSucceeded(true,s),false);
 assert.equal(manualSyncSucceeded(false,snapshot),false);
 assert.equal(manualSyncStatusLabel('unknown','Just now'),'Not checked yet');
 assert.equal(manualSyncStatusLabel('offline','Just now'),'Offline');
});
test('M01 phase precedence and timing tokens',()=>{
 assert.equal(feedbackPhase(true,true),'running');
 assert.equal(feedbackPhase(false,true),'success');
 assert.equal(feedbackPhase(false,false),'idle');
 assert.equal(MOTION.feedbackSuccess,220);
 assert.equal(MOTION.reduced,150);
});

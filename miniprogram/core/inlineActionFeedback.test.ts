import {test} from 'node:test';
import { C2_CYCLE_MS, showcaseFrameAt, nextShowcaseDelay } from './syncShowcase';
import assert from 'node:assert/strict';
import {MOTION,feedbackPhase} from './motionTokens';
import {copyablePairingCode,manualSyncSucceeded,manualSyncStatusLabel,projectPairFeedback,invertSurface} from './syncPresentation';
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

test('M02 copy rejects stale, expired, unverified and consumed tickets',()=>{
 const ticket={groupId:'g',deviceId:'a',code:'K7M9P2XR',displayCode:'K7M9-P2XR',qrPayload:'epsync://v1/pair?c=K7M9P2XR',expiresAtMs:300000,serverTimeMs:1};
 const ready:SyncEngineSnapshot={...snapshot,activeTicket:ticket,ticketStatus:'pending',ticketVerified:true,pairingRemainingMs:1000};
 assert.equal(copyablePairingCode(ready,ticket.displayCode),ticket.displayCode);
 assert.equal(copyablePairingCode(ready,'OTHER'),null);
 assert.equal(copyablePairingCode({...ready,ticketVerified:false},ticket.displayCode),null);
 assert.equal(copyablePairingCode({...ready,pairingRemainingMs:0},ticket.displayCode),null);
 assert.equal(copyablePairingCode({...ready,ticketStatus:'consumed'},ticket.displayCode),null);
});

test('M08 completion is a verified result, not a consumed ticket or clean cache',()=>{
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'connected'}),'syncing');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'completed',remoteChecked:false}),'pending');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'completed',pendingCount:1}),'pending');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'completed'}),'completed');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'completed',linked:false}),'disconnected');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'completed',revokedNotice:true}),'disconnected');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'unknownOutcome'}),'unknown');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'alreadyConnected'}),'alreadyConnected');
 assert.equal(projectPairFeedback({...snapshot,pairOutcome:'syncPending'},true),'syncing');
});
test('M-QA2 reverse surface uses measured current geometry and rejects invalid targets',()=>{
 const source={left:20,top:120,width:200,height:150};
 const target={left:40,top:400,width:100,height:30};
 assert.equal(invertSurface(source,target),'translate(-20px,-280px) scale(2,5)');
 assert.equal(invertSurface(source,{...target,width:0}),null);
 assert.equal(invertSurface({...source,top:NaN},target),null);
 assert.equal(invertSurface(target,target),'translate(0px,0px) scale(1,1)');
});
test('C2 three-card example updates in order and resets after 6.8s',()=>{
 assert.equal(C2_CYCLE_MS,6800);
 assert.deepEqual(showcaseFrameAt(0).cards.map(c=>c.label),['iPhone','Android','Web']);
 assert.equal(showcaseFrameAt(649).expanded,false);
 assert.equal(showcaseFrameAt(650).expanded,true);
 assert.deepEqual(showcaseFrameAt(1450).cards.map(c=>c.percent),['35%','35%','72%']);
 assert.deepEqual(showcaseFrameAt(2150).cards.map(c=>c.percent),['35%','72%','72%']);
 assert.deepEqual(showcaseFrameAt(2700).cards.map(c=>c.percent),['72%','72%','72%']);
 assert.equal(showcaseFrameAt(4000).status,'All devices in sync');
 assert.equal(showcaseFrameAt(5700).expanded,false);
 assert.deepEqual(showcaseFrameAt(6200).cards.map(c=>c.percent),['35%','35%','35%']);
 assert.deepEqual(showcaseFrameAt(6800),showcaseFrameAt(0));
 assert.equal(nextShowcaseDelay(0),650);
 assert.equal(nextShowcaseDelay(650),800);
 assert.equal(nextShowcaseDelay(6799),1);
});
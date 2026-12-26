import {test} from 'node:test';
import { C2_CYCLE_MS, showcaseFrameAt, nextShowcaseDelay, showcasePlatformsFor } from './syncShowcase';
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
 assert.deepEqual(showcaseFrameAt(5699).cards.map(c=>c.percent),['72%','72%','72%']);
 assert.deepEqual(showcaseFrameAt(5700).cards.map(c=>c.percent),['35%','35%','35%']);
 assert.equal(showcaseFrameAt(5700).status,'Progress across devices');
 assert.deepEqual(showcaseFrameAt(6200).cards.map(c=>c.percent),['35%','35%','35%']);
 assert.deepEqual(showcaseFrameAt(6800),showcaseFrameAt(0));
 assert.equal(nextShowcaseDelay(0),650);
 assert.equal(nextShowcaseDelay(650),800);
 assert.equal(nextShowcaseDelay(5700),1100);
 assert.equal(nextShowcaseDelay(6799),1);
});

test('C2 keeps current platform in front and randomly orders the other two',()=>{
 for(const [host,expected] of [['ios','apple'],['ipad','apple'],['android','android'],['web','web'],['ohos','harmonyos'],['wechat','miniprogram'],['windows','web']] as const){
  const first=showcasePlatformsFor(host,false);
  const second=showcasePlatformsFor(host,true);
  assert.equal(first[2].key,expected);
  assert.equal(second[2].key,expected);
  const third=expected==='harmonyos'||expected==='miniprogram'?expected:'web';
  assert.deepEqual(first.map(p=>p.key).sort(),['android','apple',third].sort());
  assert.deepEqual(first.slice(0,2).map(p=>p.key),second.slice(0,2).map(p=>p.key).reverse());
  for(const [ms,updated] of [[1450,[third]],[2150,['android',third]],[2700,['android','apple',third]]] as const){
   assert.deepEqual(showcaseFrameAt(ms,second).cards.filter(c=>c.updated).map(c=>c.key).sort(),[...updated].sort());
  }
 }
});

test('C2 component stops timers on page hide, subview change, and detach',async()=>{
 const globals=globalThis as unknown as {Component:unknown;wx:unknown};
 const oldComponent=globals.Component,oldWx=globals.wx;
 let definition:any;
 globals.Component=(value:unknown)=>{definition=value;};
 let hostReads=0;
 const readHost=()=>{hostReads++;return {platform:'android',brand:'Phone',model:'Legacy'};};
 globals.wx={getDeviceInfo:readHost,getSystemInfoSync:readHost,getStorageSync:()=>undefined,setStorageSync:()=>{},removeStorageSync:()=>{}};
 try{
  await import('../components/sync-modal/index');
  assert.ok(definition);
  const oldSetTimeout=globalThis.setTimeout,oldClearTimeout=globalThis.clearTimeout,oldNow=Date.now;
  let now=10000,nextId=0;
  const timers=new Map<number,{fn:()=>void;delay:number}>();
  globalThis.setTimeout=((fn:()=>void,delay:number)=>{const id=++nextId;timers.set(id,{fn,delay});return id;}) as unknown as typeof setTimeout;
  globalThis.clearTimeout=((id:number)=>{timers.delete(id);}) as unknown as typeof clearTimeout;
  Date.now=()=>now;
  try{
   let writes=0;
   const modal:any={...definition.methods,data:{visible:true,showcaseForeground:true,subView:'home',hasLinkedPeers:false},
    setData(patch:Record<string,unknown>){Object.assign(this.data,patch);writes++;
     if(['visible','showcaseForeground','subView','hasLinkedPeers'].some(key=>key in patch))
      definition.observers['visible, showcaseForeground, subView, hasLinkedPeers'].call(this);
    }};
   modal.reconcileShowcase();
   assert.equal(hostReads,0);
   assert.equal(definition.data.showcaseFrame.cards[2].label,'Mini Program');
   assert.equal(modal.data.showcaseFrame.cards[2].label,'Mini Program');
   assert.equal(timers.size,1);
   const stale=[...timers.values()][0].fn;
   now+=300;
   definition.pageLifetimes.hide.call(modal);
   assert.equal(timers.size,0);
   const afterHide=writes;
   stale();
   assert.equal(writes,afterHide);
   now+=10000;
   definition.pageLifetimes.show.call(modal);
   assert.equal([...timers.values()][0].delay,350);
   now+=350;
   const [id,timer]=[...timers.entries()][0];timers.delete(id);timer.fn();
   assert.equal(modal.data.showcaseFrame.expanded,true);
   modal.setData({subView:'qr'});
   assert.equal(timers.size,0);
   modal.setData({subView:'home'});
   assert.equal(timers.size,1);
   // The entire sheet accepts a downward drag without mistaking horizontal
   // movement or a cancelled gesture for a request to close.
   let closes=0;
   modal.onClose=()=>{closes++;};
   modal.data.busy=false;modal.data.dragging=false;modal.data.dragOffsetPx=0;
   const touch=(x:number,y:number)=>({touches:[{clientX:x,clientY:y}]});
   modal.onSheetTouchStart(touch(100,200));
   modal.onSheetTouchMove(touch(103,290));
   assert.equal(modal.data.dragging,true);
   modal.onSheetTouchEnd();
   assert.equal(closes,1);
   modal.data.dragging=false;modal.data.dragOffsetPx=0;
   modal.onSheetTouchStart(touch(100,200));
   modal.onSheetTouchMove(touch(150,205));
   modal.onSheetTouchEnd();
   assert.equal(closes,1);
   modal.onSheetTouchStart(touch(100,200));
   modal.onSheetTouchMove(touch(101,230));
   modal.onSheetTouchCancel();
   assert.equal(modal.data.dragging,false);
   assert.equal(modal.data.dragOffsetPx,0);
   let toast:any;
   (globals.wx as any).getClipboardData=({success}:any)=>success({data:''});
   (globals.wx as any).showToast=(options:any)=>{toast=options;};
   modal.data.subView='code';
   modal.onPasteCode();
   assert.equal(toast,undefined);
   assert.equal(modal.data.connectFeedback,'Clipboard is empty');
   assert.equal('errorMessage' in modal.data,false);
   for(const name of ['resetCapsuleFlight','resetReturnMorph','resetCopyFeedback','resetDeviceMenu','resetInputMorph','resetQrMorph','resetRowMotion','clearCountdownTimer','clearQrRetryTimer'])modal[name]=()=>{};
   definition.lifetimes.detached.call(modal);
   assert.equal(timers.size,0);
  }finally{
   globalThis.setTimeout=oldSetTimeout;globalThis.clearTimeout=oldClearTimeout;Date.now=oldNow;
  }
 }finally{globals.Component=oldComponent;globals.wx=oldWx;}
});

import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { SyncEngineSnapshot } from './syncModels';

test('sync modal connects directly, confirms group merges inline and clears invalid codes', async () => {
  const globals=globalThis as unknown as {Component:unknown;wx:unknown};
  const oldComponent=globals.Component,oldWx=globals.wx;
  let definition:any;
  globals.Component=(value:unknown)=>{definition=value;};
  globals.wx={getDeviceInfo:()=>({platform:'android'}),getStorageSync:()=>undefined,
    setStorageSync:()=>{},removeStorageSync:()=>{},scanCode:()=>{}};
  const {syncService}=await import('../services/syncService');
  const service=syncService as any;
  const original={claim:service.claimPairingCode,snapshot:service.getSnapshot,ack:service.acknowledgePairOutcome};
  const snapshot:SyncEngineSnapshot={linked:true,hasLinkedPeers:true,status:'synced',groupId:'g',deviceId:'a',deviceName:'A',
    lastSyncedSeq:1,lastSyncedAtMs:1,pendingCount:0,activeTicket:null,ticketStatus:null,lastClaimedDevice:null,
    errorMessage:'',errorCode:'',revokedNotice:false,remoteChecked:true,pairOutcome:'completed',devices:[
      {deviceId:'a',deviceName:'A',platform:'wechat',createdAtMs:1,lastSeenAtMs:1,isCurrent:true},
      {deviceId:'b',deviceName:'B',platform:'ios',createdAtMs:1,lastSeenAtMs:1,isCurrent:false}]};
  try {
    await import('../components/sync-modal/index');
    const modal:any={...definition.methods,data:{...definition.data,visible:true,subView:'code',busy:false},
      setData(patch:Record<string,unknown>,done?:()=>void){Object.assign(this.data,patch);done?.();},triggerEvent(){}};
    let acknowledged=0;
    service.getSnapshot=()=>snapshot;
    service.acknowledgePairOutcome=()=>{acknowledged++;};
    service.claimPairingCode=async()=>true;
    await modal.performPlanAClaim('K7M9P2XR');
    assert.equal(modal.data.subView,'home');
    assert.equal(acknowledged,1);
    assert.equal(modal.data.departingPage,'code');
    assert.equal(modal.data.departingCodeCells.map((cell:{char:string})=>cell.char).join(''), 'K7M9P2XR');

    modal.data.subView='code';
    service.getSnapshot=()=>({...snapshot,pairOutcome:'none'});
    let accepted:boolean|undefined;
    service.claimPairingCode=async(_code:string,confirm:()=>Promise<boolean>)=>{accepted=await confirm();return false;};
    const pending=modal.performPlanAClaim('K7M9P2XR');
    assert.equal(modal.data.mergeConfirm,true);
    modal.onMergeCancel();
    await pending;
    assert.equal(accepted,false);
    assert.equal(modal.data.subView,'code');
    assert.equal(modal.data.codeInput,'K7M9-P2XR');

    modal.data.codeInvalid=true;
    modal.onCodeInput({detail:{value:'K7M9-P2X'}});
    assert.equal(modal.data.codeClearing,true);
    await new Promise(resolve=>setTimeout(resolve,450));
    assert.equal(modal.data.codeInput,'');
    assert.equal(modal.data.codeInvalid,false);
    assert.equal(modal.data.departingPage,'');
    assert.deepEqual(modal.data.departingCodeCells,[]);

    let removed='',disconnected=false;
    modal.data.devices=[{deviceId:'a',deviceName:'A',isCurrent:true},{deviceId:'b',deviceName:'B',isCurrent:false}];
    modal.confirmRemoveDevice=(id:string)=>{removed=id;};
    modal.onLeaveGroup=()=>{disconnected=true;};
    modal.onDirectDeviceAction({currentTarget:{dataset:{id:'b'}}});
    modal.onDirectDeviceAction({currentTarget:{dataset:{id:'a'}}});
    assert.equal(removed,'b');
    assert.equal(disconnected,true);
  } finally {
    service.claimPairingCode=original.claim;service.getSnapshot=original.snapshot;service.acknowledgePairOutcome=original.ack;
    globals.Component=oldComponent;globals.wx=oldWx;
  }
});

import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { SyncEngineSnapshot } from './syncModels';

test('sync modal supports pairing and inline membership changes', async (t) => {
  const globals=globalThis as unknown as {Component:unknown;wx:unknown};
  const oldComponent=globals.Component,oldWx=globals.wx;
  let definition:any;
  globals.Component=(value:unknown)=>{definition=value;};
  globals.wx={getDeviceInfo:()=>({platform:'android'}),getStorageSync:()=>undefined,
    setStorageSync:()=>{},removeStorageSync:()=>{},scanCode:()=>{}};
  const {syncService}=await import('../services/syncService');
  const service=syncService as any;
  const original={claimPairingCode:service.claimPairingCode,getSnapshot:service.getSnapshot,
    acknowledgePairOutcome:service.acknowledgePairOutcome,clearError:service.clearError,
    removeDevice:service.removeDevice,leaveGroup:service.leaveGroup,
    createPairingCode:service.createPairingCode,recoverPendingPairing:service.recoverPendingPairing,
    syncNow:service.syncNow};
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

    const tap=(id:string)=>modal.onDirectDeviceAction({currentTarget:{dataset:{id}}});
    const current={...snapshot,pairOutcome:'none' as const};
    const unlinked:SyncEngineSnapshot={...current,linked:false,hasLinkedPeers:false,status:'unlinked',devices:[]};
    service.getSnapshot=()=>current;
    modal.data.subView='home';
    modal.applySnapshot(current);
    let removals=0,leaves=0;
    service.clearError=()=>{};
    service.removeDevice=async()=>{removals++;return false;};
    service.leaveGroup=async()=>{leaves++;service.getSnapshot=()=>unlinked;modal.applySnapshot(unlinked);};

    await t.test('only a new pull from the top of the device list can dismiss the sheet',()=>{
      let closes=0;
      const view={...modal,data:{...modal.data},triggerEvent(name:string){if(name==='close')closes++;}};
      const touch=(clientY:number,devices=true)=>({mark:{devices},touches:[{clientX:40,clientY}]});
      const scroll=(scrollTop:number)=>view.onDeviceListScroll({detail:{scrollTop}});
      const pull=()=>{
        view.onSheetTouchMove(touch(215));
        view.onSheetTouchEnd();
      };
      scroll(80);
      view.applySnapshot(current);
      view.onSheetTouchStart(touch(100));
      scroll(0);
      pull();
      assert.equal(view.data.dragging,false);
      assert.equal(closes,0);
      view.onSheetTouchStart(touch(100));
      view.onSheetTouchMove(touch(65));
      pull();
      assert.equal(closes,0);
      view.onSheetTouchStart(touch(100));
      pull();
      assert.equal(closes,1);
      view.onSheetTouchCancel();

      // The header and footer remain draggable even when the list has scrolled.
      scroll(80);
      view.onSheetTouchStart(touch(100,false));
      pull();
      assert.equal(closes,2);
      view.onSheetTouchCancel();
      view.setPanelData({subView:'code'});
      view.resetPageMotion();
      view.setPanelData({subView:'home'});
      view.onSheetTouchStart(touch(100));
      pull();
      assert.equal(closes,3);
      view.handleCloseCleanup();
      assert.equal(view.data.dragging,false);
      assert.equal(view.data.dragOffsetPx,115,'closing continues from release beyond 93.5px');
    });

    await t.test('Back reverses mounted pages without restaging or accepting a stale render',()=>{
      const renders: (() => void)[] = [];
      const view = {
        ...modal, data:{ ...modal.data, subView:'home', hasLinkedPeers:true, departingPage:'' },
        setData(patch:Record<string,unknown>, done?:()=>void) {
          Object.assign(this.data,patch);
          if(done) renders.push(done);
        },
      };
      view.setPanelData({subView:'code'});
      assert.equal(view.data.departingPage,'devices');
      assert.equal(view.data.pageStaging,true);
      renders.shift()!();
      assert.equal(view.data.pageStaging,false);
      view.setPanelData({subView:'home',pageDirection:'back'});
      assert.equal(view.data.departingPage,'code');
      assert.equal(view.data.pageDirection,'back');
      assert.equal(view.data.pageStaging,false);
      renders.shift()!(); // Late forward callback
      assert.equal(view.data.departingPage,'code');
      renders.shift()!();
      view.resetPageMotion();
      view.setPanelData({subView:'qr'});
      assert.equal(view.data.pageStaging,true);
      view.handleCloseCleanup();
      renders.shift()!();
      assert.equal(view.data.pageStaging,false);
      assert.equal(view.data.departingPage,'');
      assert.equal(renders.length,0);
    });

    await t.test('first tap only arms one row and cancel sends no request',()=>{
      tap('b');
      assert.equal(modal.data.confirmRemovalId,'b');
      tap('a');
      assert.equal(modal.data.confirmRemovalId,'a');
      modal.cancelRemoveDevice();
      tap('unknown');
      assert.equal(modal.data.confirmRemovalId,'');
      assert.equal(removals+leaves,0);
    });

    await t.test('failed confirmation retains the row and requires another first tap',async()=>{
      tap('b');tap('b');
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(removals,1);
      assert.equal(modal.data.confirmRemovalId,'');
      assert.equal(modal.data.busy,false);
      assert.equal(modal.data.deviceCount,2);
      assert.deepEqual(modal.data.actionFeedback, {target:'device',deviceId:'b',label:"Couldn't remove device."});
      assert.equal('errorMessage' in modal.data,false);
      tap('b');
      assert.equal(modal.data.confirmRemovalId,'b');
      assert.equal(modal.data.actionFeedback.target,'');
      assert.equal(removals,1, 'Retry must never skip confirmation');
      modal.cancelRemoveDevice();
    });

    await t.test('fold only after acknowledgement and reject repeat taps during removal',async()=>{
      const remaining={...current,devices:current.devices.slice(0,1),hasLinkedPeers:false};
      service.removeDevice=async(id:string)=>{
        removals++;
        assert.equal(id,'b');
        service.getSnapshot=()=>remaining;
        modal.applySnapshot(remaining);
        return true;
      };
      tap('b');tap('b');tap('b');
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(modal.data.removingId,'b');
      assert.equal(modal.data.busy,true);
      assert.equal(modal.data.deviceCount,2);
      tap('a');tap('b');
      assert.equal(removals,2);
      assert.equal(leaves,0);
      await new Promise(resolve=>setTimeout(resolve,270));
      assert.equal(modal.data.deviceCount,1);
      assert.equal(modal.data.hasLinkedPeers,false);
      assert.equal(modal.data.busy,false);
      assert.equal(modal.data.confirmRemovalId,'');
      assert.equal(modal.data.removingId,'');
      assert.equal(modal.data.actionFeedback.target,'');
    });

    await t.test('second tap on self leaves without a success or revocation banner',async()=>{
      service.getSnapshot=()=>current;
      modal.applySnapshot(current);
      tap('a');tap('a');
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(leaves,1);
      assert.equal(modal.data.linked,false);
      assert.equal(modal.data.hasLinkedPeers,false);
      assert.equal(modal.data.subView,'home');
      assert.equal(modal.data.actionFeedback.target,'');
      modal.applySnapshot({...unlinked,revokedNotice:true,errorMessage:'Device disconnected.'});
      assert.equal(modal.data.actionFeedback.target,'');
    });
    modal.resetPageMotion();

    // WeChat data observers run for every field written by setData, even
    // when the field's value did not change during a live sync refresh.
    const scanModal=(source:'code'|'qr')=>{
      const view:any={...definition.methods,
        data:{...definition.data,canScan:true,visible:true,subView:source},
        setData(patch:Record<string,unknown>,done?:()=>void){
          Object.assign(this.data,patch);
          if('subView' in patch)definition.observers.subView.call(this,patch.subView);
          done?.();
        },
        triggerEvent(){},
      };
      const scans:WechatMiniprogram.ScanCodeOption[]=[];
      (globals.wx as any).scanCode=(options:WechatMiniprogram.ScanCodeOption)=>scans.push(options);
      return {view,scans};
    };
    const validQr={result:'epsync://v1/pair?c=K7M9P2XR'} as WechatMiniprogram.ScanCodeSuccessCallbackResult;
    for(const source of ['qr','code'] as const){
      await t.test('scan from '+source+' survives same-page snapshots and connects once',async()=>{
        const {view,scans}=scanModal(source);
        const submitted:string[]=[];
        service.claimPairingCode=async(code:string)=>{
          submitted.push(code);
          view.applySnapshot(snapshot);
          return true;
        };
        service.getSnapshot=()=>snapshot;
        view.onScanQr();
        definition.pageLifetimes.hide.call(view);
        view.applySnapshot(unlinked);
        definition.pageLifetimes.show.call(view);
        view.onScanQr();
        assert.equal(scans.length,1);
        assert.deepEqual(scans[0].scanType,['qrCode']);
        scans[0].success!(validQr);
        assert.equal(view.data.subView,'code');
        assert.equal(view.data.busy,true);
        assert.equal(view.data.codeInput,'K7M9-P2XR');
        assert.equal(view.data.codeCells.map((cell:{char:string})=>cell.char).join(''),'K7M9P2XR');
        await new Promise(resolve=>setImmediate(resolve));
        scans[0].success!(validQr);
        assert.deepEqual(submitted,['K7M9P2XR']);
        assert.equal(view.data.subView,'home');
        assert.equal(view.data.hasLinkedPeers,true);
        assert.equal(view.data.actionFeedback.target,'');
        view.handleCloseCleanup();
      });

      await t.test('invalid QR, denied access and unavailable camera use Connect from '+source,()=>{
        for(const [reason,expected] of [
          ['invalid','Invalid pairing QR code'],
          ['scanCode:fail auth deny','Camera access denied'],
          ['scanCode:fail permission denied','Camera access denied'],
          ['scanCode:fail not supported','Camera unavailable'],
        ]){
          const {view,scans}=scanModal(source);
          try{
            view.onScanQr();
            if(reason==='invalid')scans[0].success!({...validQr,result:'not a pairing code'});
            else scans[0].fail!({errMsg:reason});
            assert.equal(view.data.subView,'code');
            assert.equal(view.data.actionFeedback.target,'');
            assert.equal(view.data.connectFeedback,expected);
            assert.equal(view.data.busy,false);
          }finally{view.handleCloseCleanup();}
        }
      });
    }

    await t.test('QR and retry failures stay inside their button, close cancels feedback',async()=>{
      const {view}=scanModal('qr');
      const bad={...unlinked,errorMessage:'Server unavailable',errorCode:'UPSTREAM_TIMEOUT'};
      service.getSnapshot=()=>bad;
      service.createPairingCode=async()=>{throw new Error('timeout');};
      view.onGenerateCode();
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(view.data.actionFeedback.target,'qr');
      assert.equal(view.data.actionFeedback.label,'Connection timed out');
      assert.equal(view.data.busy,false);
      view.setPanelData({subView:'result',pairCanRetry:true,pairFeedback:'unknown'});
      assert.equal(view.data.actionFeedback.target,'');
      service.getSnapshot=()=>({...bad,pairOutcome:'unknownOutcome'});
      service.recoverPendingPairing=async()=>{throw new Error('timeout');};
      await view.onPairRetry();
      assert.equal(view.data.actionFeedback.target,'result');
      assert.equal(view.data.actionFeedback.label,'Connection timed out');
      view.handleCloseCleanup();
      assert.equal(view.data.actionFeedback.target,'');
    });

    await t.test('only a new background error shows one non-blocking toast',()=>{
      const {view}=scanModal('code');
      const toasts:unknown[]=[];
      (globals.wx as any).showToast=(o:unknown)=>toasts.push(o);
      view.setPanelData({subView:'home'});
      const bad={...unlinked,errorMessage:'Network unreachable',errorCode:'NETWORK_ERROR'};
      view.applySnapshot(bad);
      view.applySnapshot(bad);
      assert.deepEqual(toasts,[{title:'No network connection',icon:'none',duration:2400,mask:false}]);
      view.applySnapshot(unlinked);
      view.applySnapshot(bad);
      assert.equal(toasts.length,2);
      view.handleCloseCleanup();
    });

    await t.test('manual sync uses the status control without an additional toast',async()=>{
      const {view}=scanModal('code');
      let toasts = 0;
      (globals.wx as any).showToast=()=>{toasts++;};
      const bad={...current,status:'offline' as const,errorCode:'NETWORK_ERROR',errorMessage:'Offline'};
      service.getSnapshot=()=>bad;
      service.syncNow=async()=>{view.applySnapshot(bad);return false;};
      view.setPanelData({subView:'home'});
      view.applySnapshot(current);
      view.onSyncNow();
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(view.data.statusLabel,'No network connection');
      assert.equal(view.data.manualFeedback,'idle');
      assert.equal(toasts,0);
      view.handleCloseCleanup();
    });

    await t.test('leaving QR and opening another page ignores the late generation failure',async()=>{
      const {view}=scanModal('qr');
      let fail!: (error: Error) => void;
      service.createPairingCode=()=>new Promise((_,reject)=>{fail=reject;});
      view.onGenerateCode();
      view.onCancelSubView();
      view.onShowCodeInput();
      fail(new Error('timeout'));
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(view.data.subView,'code');
      assert.equal(view.data.actionFeedback.target,'');
      assert.equal(view.data.busy,false);
      view.handleCloseCleanup();
    });

    await t.test('scan cancellation, navigation and closing discard late callbacks and preserve paste',()=>{
      const {view,scans}=scanModal('code');
      let calls=0;
      service.claimPairingCode=async()=>{calls++;return true;};
      const wx=globals.wx as any;
      wx.getClipboardData=(options:any)=>options.success({data:'k7m9-p2xr'});
      wx.hideToast=()=>{};
      view.onPasteCode();
      assert.equal(view.data.codeInput,'K7M9-P2XR');
      view.onScanQr();
      scans[0].fail!({errMsg:'scanCode:fail cancel'});
      scans[0].success!(validQr);
      assert.equal(view.data.codeInput,'K7M9-P2XR');
      assert.equal(view.data.codeReady,true);
      assert.equal(view.data.connectFeedback,'');
      assert.equal(calls,0);
      view.onScanQr();
      view.onCancelSubView();
      view.onShowCodeInput();
      view.onScanQr();
      scans[1].success!(validQr);
      view.onClose();
      scans[2].success!(validQr);
      assert.equal(calls,0);
      assert.equal(view.data.codeInput,'');
      view.handleCloseCleanup();
    });
  } finally {
    Object.assign(service,original);
    globals.Component=oldComponent;globals.wx=oldWx;
  }
});

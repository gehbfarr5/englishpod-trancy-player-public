import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import type { SyncEngineSnapshot } from './syncModels';
import { DARK_COLORS, PAPER_COLORS } from './themeTokens';

test('sync and playback actions share the same accent in both themes', () => {
  for (const colors of [DARK_COLORS, PAPER_COLORS]) {
    assert.equal(colors.accentCtaBg, colors.accent);
    assert.equal(colors.accentText, colors.accent);
    assert.equal(colors.vocabHlActive, colors.accent);
  }
  const styles = (component: string) =>
    readFileSync(join(__dirname, '../components', component, 'index.wxss'), 'utf8');
  assert.match(styles('control-dock'), /\.dock__play\s*\{[^}]*background-color:\s*var\(--ep-accent-cta-bg\)/);
  assert.match(styles('sync-modal'), /\.sync-btn--primary\s*\{[^}]*background-color:\s*var\(--ep-accent-cta-bg\)/);
  assert.match(styles('sync-modal'), /\.sync-subtle-link__text\s*\{[^}]*color:\s*var\(--ep-accent\)/);
});

test('the library progress pill always has a measurable dot, including before pairing', () => {
  const deck = join(__dirname, '../components/pinned-top-deck/index');
  const markup = readFileSync(deck + '.wxml', 'utf8');
  const dots = markup.match(/<view\b[^>]*class="deck__sync-dot\b[^>]*>/g);
  assert.equal(dots?.length, 1);
  assert.doesNotMatch(dots![0], /wx:if|hidden=/);
  assert.match(dots![0], /deck__sync-dot--\{\{syncStatus\}\}/);
  assert.doesNotMatch(markup, /is-linked/);

  const css = readFileSync(deck + '.wxss', 'utf8');
  assert.match(css, /\.deck__sync-dot\s*\{[^}]*animation:\s*epSyncDotPulse\b/);
  assert.match(css, /prefers-reduced-motion:\s*reduce\)\s*\{\s*\.deck__sync-dot\s*\{[^}]*animation:\s*none/);
  const pulse = css.match(/@keyframes epSyncDotPulse\s*\{((?:[^{}]|\{[^{}]*\})*)\}/)?.[1];
  assert.ok(pulse);
  // SelectorQuery measures the dot as the origin for the sync sheet transition.
  assert.doesNotMatch(pulse, /transform|width|height/);
  const opacity = [...pulse.matchAll(/opacity:\s*([\d.]+)/g)].map(match => Number(match[1]));
  assert.ok(Math.min(...opacity) > 0 && Math.min(...opacity) < 1);
  assert.equal(Math.max(...opacity), 1);
});

test('progress capsule centers one, two and three digits inside a stable shell', () => {
  const globals = globalThis as unknown as {Component:unknown};
  const previous = globals.Component;
  let deck: any;
  try {
    globals.Component = (component: unknown) => { deck = component; };
    require('../components/pinned-top-deck/index');
    const data = { completionReserve: '', leadingOne: false };
    const context = { setData: (patch: object) => Object.assign(data, patch) };
    for (const count of [0, 1, 9, 10, 14, 88, 99, 100, 111, 335]) {
      deck.observers.completionText.call(context, `${count} / 335 Done`);
      assert.equal(data.completionReserve, '335 / 335 Done');
      assert.equal(data.leadingOne, String(count).startsWith('1'));
    }
    deck.observers.completionText.call(context, '1 / 21 Done');
    assert.equal(data.completionReserve, '21 / 21 Done');
  } finally {
    globals.Component = previous;
  }
});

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
    await t.test('device rows and pairing results hide old host names and select duplicate labels by ID',()=>{
      const view={...modal,data:{...modal.data,subView:'home',hasLinkedPeers:false}};
      const browser={...snapshot.devices[1],platform:'web',deviceName:'Chrome on Mac',lastSeenAtMs:3};
      const legacy={...snapshot,devices:[snapshot.devices[0],browser,{...browser,deviceId:'c',lastSeenAtMs:2},
        {...snapshot.devices[1],deviceId:'d',deviceName:'My iPhone'}]};
      view.applySnapshot(legacy);
      assert.equal(view.data.deviceName,'Mini Program');
      assert.deepEqual(view.data.devices.map((d:{deviceId:string;deviceName:string})=>[d.deviceId,d.deviceName]),
        [['a','Mini Program'],['b','Web'],['c','Web'],['d','My iPhone']]);
      assert.deepEqual(view.pairResultPatch(legacy).resultDevices.map((d:{deviceId:string;deviceName:string})=>d.deviceName),['Mini Program','Web']);
      view.onDirectDeviceAction({currentTarget:{dataset:{id:'c'}}});
      assert.equal(view.data.confirmRemovalId,'c');
      assert.equal(browser.deviceName,'Chrome on Mac');
      view.handleCloseCleanup();
    });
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
    await t.test('Copy and Paste share Replay timing and ignore duplicate or stale callbacks', (ctx) => {
      ctx.mock.timers.enable({ apis: ['setTimeout'] });
      const { view: copy } = scanModal('qr');
      const { view: paste } = scanModal('code');
      const prevSnapshot = service.getSnapshot;
      const wx = globals.wx as any;
      const before = { ...wx };
      const writes: WechatMiniprogram.SetClipboardDataOption[] = [];
      const reads: WechatMiniprogram.GetClipboardDataOption[] = [];
      const displayCode = 'K7M9-P2XR';
      service.getSnapshot = () => ({ ...unlinked, ticketVerified: true, pairingRemainingMs: 300000,
        ticketStatus: 'pending', activeTicket: { code: 'K7M9P2XR', displayCode } });
      wx.setClipboardData = (request: WechatMiniprogram.SetClipboardDataOption) => writes.push(request);
      wx.getClipboardData = (request: WechatMiniprogram.GetClipboardDataOption) => reads.push(request);
      wx.hideToast = () => {};
      copy.setData({ displayCode, qrReady: true });
      const copied = { errMsg: 'setClipboardData:ok' };
      const pasted = { data: 'B2CD-2345', errMsg: 'getClipboardData:ok' };
      try {
        const glyphs = copy.data.clipboard;
        assert.deepEqual(glyphs.copied.map((g:any) => g.delay), glyphs.pasted.map((g:any) => g.delay));
        for (const name of ['copy', 'paste', 'copied', 'pasted']) {
          const enter = name.endsWith('ed');
          glyphs[name].forEach((glyph:any, i:number) => {
            assert.equal(+glyph.delay, +((i + 1) * (enter ? 12.92 : 9)).toFixed(2));
            assert.equal(+glyph.delay + +glyph.duration, enter ? 380 : 250);
          });
        }
        copy.onCopyCode(); paste.onPasteCode();
        copy.onCopyCode(); paste.onPasteCode();
        assert.equal(writes.length, 1);
        assert.equal(reads.length, 1);
        assert.equal(writes[0].data, displayCode);
        writes[0].success!(copied); reads[0].success!(pasted);
        ctx.mock.timers.tick(1599);
        assert.equal(copy.data.copyFeedback, 'copied');
        assert.equal(paste.data.pasteConfirmed, true);
        copy.onCopyCode(); paste.onPasteCode();
        writes[1].success!(copied); reads[1].success!(pasted);
        ctx.mock.timers.tick(1599);
        assert.equal(copy.data.copyFeedback, 'copied');
        assert.equal(paste.data.pasteConfirmed, true);
        ctx.mock.timers.tick(1);
        assert.equal(copy.data.copyFeedback, 'idle');
        assert.equal(paste.data.pasteConfirmed, false);
        assert.equal(paste.data.codeInput, pasted.data);
        copy.onCopyCode();
        writes[2].fail!({ errMsg: 'setClipboardData:fail' });
        assert.equal(copy.data.copyFeedback, 'failed');
        ctx.mock.timers.tick(1600);
        assert.equal(copy.data.copyFeedback, 'idle');
        copy.onCopyCode(); paste.onPasteCode();
        copy.onCancelSubView(); paste.onCancelSubView();
        writes[3].success!(copied); reads[2].success!(pasted);
        assert.equal(copy.data.copyFeedback, 'idle');
        assert.equal(paste.data.pasteConfirmed, false);
        assert.equal(paste.data.codeInput, '');
      } finally {
        copy.handleCloseCleanup(); paste.handleCloseCleanup();
        service.getSnapshot = prevSnapshot;
        globals.wx = before;
      }
    });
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

    await t.test('QR timeouts reopen on Refresh, preserve Back, and never become a connection result', async ctx => {
      const {view, scans} = scanModal('qr');
      const bad = {...unlinked,errorMessage:'Server unavailable',errorCode:'UPSTREAM_TIMEOUT',
        pairOutcome:'unknownOutcome' as const,pendingPairAction:'create' as const};
      ctx.mock.method(service,'init',()=>bad);
      ctx.mock.method(service,'subscribe',()=>()=>{});
      service.getSnapshot=()=>bad;
      let requests=0;
      service.createPairingCode=async()=>{requests++;view.applySnapshot(bad);throw new Error('timeout');};
      view.handleOpen();
      assert.equal(view.data.subView,'qr');
      assert.equal(view.data.qrSettled,true);
      assert.equal(view.data.qrReady,false);
      view.onScanQr();
      assert.equal(scans.length,0);
      assert.equal(view.data.actionFeedback.label,'Refresh first');
      view.onGenerateCode();
      view.onGenerateCode();
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(requests,1);
      assert.equal(view.data.subView,'qr');
      assert.equal(view.data.actionFeedback.target,'qr');
      assert.equal(view.data.actionFeedback.label,'Timed out');
      assert.equal(view.data.busy,false);
      view.onCancelSubView();
      view.applySnapshot(bad);
      assert.equal(view.data.subView,'home');
      assert.equal(view.data.actionFeedback.target,'');
      view.onShowCodeInput();
      assert.equal(view.data.subView,'qr');
      assert.equal(view.data.actionFeedback.label,'Refresh first');
      view.handleCloseCleanup();
      assert.equal(view.data.actionFeedback.target,'');
    });

    await t.test('lost claim response retries inside Connect, including after reopening', async ctx => {
      const {view}=scanModal('code');
      const bad={...unlinked,errorMessage:'Server unavailable',errorCode:'UPSTREAM_TIMEOUT',
        pairOutcome:'unknownOutcome' as const,pendingPairAction:'claim' as const};
      ctx.mock.method(service,'init',()=>bad);
      ctx.mock.method(service,'subscribe',()=>()=>{});
      service.getSnapshot=()=>unlinked;
      let claims=0, retries=0;
      service.claimPairingCode=async()=>{claims++;service.getSnapshot=()=>bad;view.applySnapshot(bad);return false;};
      await view.performPlanAClaim('K7M9P2XR');
      assert.equal(view.data.subView,'code');
      assert.equal(view.data.connectFeedback,'Connection timed out');
      assert.equal(view.data.claimRecovery,true);
      view.handleCloseCleanup();
      view.handleOpen();
      assert.equal(view.data.subView,'code');
      assert.equal(view.data.codeReady,false);
      assert.equal(view.data.claimRecovery,true);
      view.onCancelSubView();
      assert.equal(view.data.subView,'home');
      view.onGenerateCode();
      assert.equal(view.data.subView,'code');
      service.recoverPendingPairing=async()=>{
        retries++;
        if(retries===1)throw new Error('timeout');
        service.getSnapshot=()=>snapshot;
      };
      view.onSubmitCode();
      view.onSubmitCode();
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(view.data.connectFeedback,'Connection timed out');
      assert.equal(view.data.subView,'code');
      view.onSubmitCode();
      await new Promise(resolve=>setImmediate(resolve));
      assert.equal(view.data.subView,'home');
      assert.equal(view.data.claimRecovery,false);
      assert.equal(claims,1);
      assert.equal(retries,2);
      view.handleCloseCleanup();
    });

    await t.test('own code pasted, typed or scanned shows a notice without delaying Back', ctx => {
      ctx.mock.timers.enable({apis:['setTimeout']});
      const {view,scans}=scanModal('code');
      const current={...unlinked,activeTicket:{code:'K7M9P2XR',displayCode:'K7M9-P2XR'}};
      service.getSnapshot=()=>current;
      let claims=0;
      service.claimPairingCode=async()=>{claims++;return true;};
      const wx=globals.wx as any;
      wx.getClipboardData=(opts:any)=>opts.success({data:'k7m9-p2xr'});
      wx.hideToast=()=>{};
      for (const action of ['paste','type','scan']) {
        view.onShowCodeInput();
        if(action==='paste') {
          view.onPasteCode();
          assert.equal(view.data.pasteConfirmed,true);
        } else if(action==='type') view.onCodeInput({detail:{value:'k7m9p2xr'}});
        else {view.onScanQr();scans[0].success!(validQr);}
        assert.match(view.data.connectFeedback,/your own code/);
        view.onSubmitCode();
        assert.equal(view.data.subView,'code');
        assert.equal(view.data.busy,false);
        view.onCancelSubView();
        assert.equal(view.data.subView,'home');
        assert.equal(view.data.connectFeedback,'');
        assert.equal(view.data.pasteConfirmed,false);
        ctx.mock.timers.tick(2400);
        assert.equal(view.data.subView,'home');
      }
      view.onShowCodeInput();
      view.onPasteCode();
      ctx.mock.timers.tick(2400);
      view.onSubmitCode();
      assert.match(view.data.connectFeedback,/your own code/);
      assert.equal(claims,0);
      view.handleCloseCleanup();
      service.getSnapshot=()=>unlinked;
    });

    await t.test('a missing QR canvas and an expired ticket return to the same disabled Copy row', () => {
      const {view}=scanModal('qr');
      const ticket={code:'K7M9P2XR',displayCode:'K7M9-P2XR',qrPayload:'epsync://v1/pair?c=K7M9P2XR',
        groupId:'g',deviceId:'a',expiresAtMs:300000,serverTimeMs:1};
      view.setData({qrSettled:true,qrReady:true,qrVerifiedCode:ticket.code,displayCode:ticket.displayCode,qrPayload:ticket.qrPayload});
      view.createSelectorQuery=()=>({select(){return this;},fields(){return this;},exec(cb:any){cb([]);}});
      view.drawQrCanvas(ticket.qrPayload,3);
      assert.equal(view.data.actionFeedback.target,'qr');
      assert.equal(view.data.qrReady,false);
      assert.equal(view.data.displayCode,'');
      view.applySnapshot({...unlinked,activeTicket:ticket,ticketStatus:'expired',ticketVerified:false,pairingRemainingMs:0});
      assert.equal(view.data.ticketExpired,true);
      assert.equal(view.data.subView,'qr');
      assert.equal(view.data.qrSettled,true);
      assert.equal(view.data.qrPayload,'');
      view.handleCloseCleanup();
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

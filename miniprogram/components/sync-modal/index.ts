/**
 * ============================================================================
 *  多端设备同步弹窗组件（components/sync-modal/index.ts）
 * ============================================================================
 *  - 移动端原生 Bottom Sheet：无右上角关闭按钮，支持点遮罩或下滑关闭；
 *  - 去掉重型光束动画与整窗滚动，一屏极简展示；
 *  - 方案 A 双向自由配对与智能合组：单机展码未扫不锁死界面，已入组仍可直接扫码合组。
 * ============================================================================
 */

import { generateQrMatrix } from '../../core/qrMatrix';
import { MOTION, InlineFeedbackPhase } from '../../core/motionTokens';
import { C2_CYCLE_MS, showcaseFrameAt, nextShowcaseDelay, showcasePlatformsFor, ShowcasePlatform } from '../../core/syncShowcase';
import { copyablePairingCode, manualSyncStatusLabel, manualSyncSucceeded, projectSyncPresentation, projectPairFeedback, PairFeedback, syncPlatformIcon, invertSurface } from '../../core/syncPresentation';
import {
  SyncDeviceSummary,
  SyncEngineSnapshot,
  PAIRING_ALPHABET,
  formatCodeInput,
  normalizePairingCode,
} from '../../core/syncModels';
import { syncService } from '../../services/syncService';

interface DeviceViewModel {
  readonly deviceId: string;
  readonly deviceName: string;
  readonly platformLabel: string;
  readonly isWeb: boolean;
  readonly platformMark:string;
  readonly lastSeenLabel: string;
  readonly isCurrent: boolean;
}

type ModalSubView = 'home' | 'qr' | 'code' | 'result';
type ModalPage = Exclude<ModalSubView, 'home'> | 'intro' | 'devices';

// Match the player's Hold to replay wave. The icon occupies index zero.
// Keep timing in the view layer so no animation frames cross the JS bridge.
const CLIPBOARD_HOLD_MS = 1600;
function clipboardCaption(text: string, entering: boolean) {
  const total = entering ? 380 : 250;
  return text.split('').map((char, i) => {
    const index = i + 1;
    const delay = total * index * (entering ? .034 : .036);
    return { char, index, delay: delay.toFixed(2), duration: (total - delay).toFixed(2) };
  });
}

const PAGE_TRANSITION_MS = 250;
const DEVICE_FOLD_MS = 240;

function pageFor(subView: ModalSubView, hasLinkedPeers: boolean): ModalPage {
  if (subView !== 'home') return subView;
  return hasLinkedPeers ? 'devices' : 'intro';
}

interface ModalRuntime {
  unsubscribeSync?: () => void;
  countdownTimer?: ReturnType<typeof setInterval>;
  qrRetryTimer?: ReturnType<typeof setTimeout>;
  lastDrawnQrPayload: string;
  lastCopiedCode?: string;
  touchStartX: number | null;
  touchStartY: number | null;
  touchDeltaY: number;
  deviceListScrolled?: boolean;
  manualGeneration: number;
  copyGeneration: number;
  inputGeneration: number;
  qrGeneration: number;
  rowGeneration:number;
  capsuleGeneration:number;
  capsuleReturn?:{surface:string;label:string;dot:string};
  capsuleStartedAt?:number;
  pairFlowGeneration:number;
  pairCelebrated:boolean;
  scan?: { source: 'qr' | 'code' };
  showcaseEpoch?:number;
  showcaseTimer?:ReturnType<typeof setTimeout>;
  showcaseElapsed?:number;
  showcaseStartedAt?:number;
  showcasePlatforms?:ShowcasePlatform[];
  pageTransitionTimer?: ReturnType<typeof setTimeout>;
  pageTransitionToken?: object;
  capsuleTimer?:ReturnType<typeof setTimeout>;
  rowTimer?:ReturnType<typeof setTimeout>;
  qrMorphTimer?: ReturnType<typeof setTimeout>;
  inputTimer?: ReturnType<typeof setTimeout>;
  copyTimer?: ReturnType<typeof setTimeout>;
  copyPending?: boolean;
  pasteRequest?: object;
  pasteTimer?: ReturnType<typeof setTimeout>;
  feedbackTimer?: ReturnType<typeof setTimeout>;
  actionTimer?: ReturnType<typeof setTimeout>;
  lastError?: string;
  codeNoticeTimer?: ReturnType<typeof setTimeout>;
  codeClearTimer?: ReturnType<typeof setTimeout>;
  removalTimer?: ReturnType<typeof setTimeout>;
  removalToken?: object;
  mergeDecision?: (confirmed:boolean)=>void;
}

const runtimeByInstance = new WeakMap<object, ModalRuntime>();

function getModalRuntime(instance: object): ModalRuntime {
  let rt = runtimeByInstance.get(instance);
  if (!rt) {
    rt = { lastDrawnQrPayload: '', touchStartX: null, touchStartY: null, touchDeltaY: 0, manualGeneration: 0, copyGeneration: 0, inputGeneration:0, qrGeneration:0, rowGeneration:0,capsuleGeneration:0,pairFlowGeneration:0,pairCelebrated:false };
    runtimeByInstance.set(instance, rt);
  }
  return rt;
}

const OWN_CODE_NOTICE = '✨ You found your own code. Use it on another device.';

function recoveryPage(snap: SyncEngineSnapshot): 'qr' | 'code' | undefined {
  if (snap.pairOutcome !== 'unknownOutcome') return;
  return snap.pendingPairAction === 'create' ? 'qr' : 'code';
}

function qrFailure(snapshot: SyncEngineSnapshot): string {
  const labels: Record<string, string> = {
    NETWORK_ERROR: 'Offline', UPSTREAM_TIMEOUT: 'Timed out', RATE_LIMITED: 'Try later',
    GROUP_FULL: 'Group full', CODE_EXPIRED: 'Expired', CODE_USED: 'Code used',
    PAIRING_UNAVAILABLE: 'Unavailable', SYNC_NOT_CONFIGURED: 'Unavailable',
  };
  return labels[snapshot.errorCode] || 'Code failed';
}

function syncFailure(snapshot: SyncEngineSnapshot): string {
  const labels: Record<string, string> = {
    OWN_PAIRING_CODE: OWN_CODE_NOTICE,
    INVALID_CODE: 'Invalid pairing code', CODE_NOT_FOUND: 'Invalid pairing code',
    CODE_EXPIRED: 'Pairing code expired', CODE_USED: 'Code already used',
    PAIRING_UNAVAILABLE: 'Pairing unavailable', SYNC_NOT_CONFIGURED: 'Sync unavailable',
    HTTP_404: 'Sync request failed (404)', NETWORK_ERROR: 'No network connection',
    UPSTREAM_TIMEOUT: 'Connection timed out', UPSTREAM_UNREACHABLE: 'Server unavailable',
    GROUP_FULL: 'Device limit reached', RATE_LIMITED: 'Too many tries. Try later',
  };
  return labels[snapshot.errorCode] || 'Sync request failed';
}

function formatSyncTime(ms: number): string {
  if (!ms || ms <= 0) return 'Never';
  const sec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (sec < 60) return 'Just now';
  if (sec < 3600) return Math.floor(sec / 60) + 'm ago';
  if (sec < 86400) return Math.floor(sec / 3600) + 'h ago';
  return Math.floor(sec / 86400) + 'd ago';
}

function formatCountdown(remainingMs: number): string {
  const remainingSec = Math.min(300, Math.max(0, Math.ceil(remainingMs / 1000)));
  const m = Math.floor(remainingSec / 60);
  const s = remainingSec % 60;
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`;
}

function buildCodeCells(clean: string): Array<{ char: string; filled: boolean; active: boolean }> {
  const focusIdx = Math.min(clean.length, 7);
  const cells: Array<{ char: string; filled: boolean; active: boolean }> = [];
  for (let i = 0; i < 8; i += 1) {
    const ch = clean[i] || '';
    cells.push({
      char: ch,
      filled: Boolean(ch),
      active: i === focusIdx,
    });
  }
  return cells;
}

function toDeviceViewModels(devices: readonly SyncDeviceSummary[]): DeviceViewModel[] {
  return devices.map((d) => {
    const isWeb = d.platform === 'web';
    return {
      deviceId: d.deviceId,
      deviceName: d.deviceName,
      platformLabel: syncPlatformIcon(d.platform),
      isWeb,platformMark:syncPlatformIcon(d.platform),
      lastSeenLabel: formatSyncTime(d.lastSeenAtMs),
      isCurrent: d.isCurrent,
    };
  });
}

Component({
  properties: {
    visible: {
      type: Boolean,
      value: false,
      observer(nextVisible: boolean) {
        if (nextVisible) {
          this.handleOpen();
        } else {
          this.handleCloseCleanup();
        }
      },
    },
    capsuleOrigin:{type:Object,value:null},
    completedCount: {
      type: Number,
      value: 0,
    },
    totalCount: {
      type: Number,
      value: 335,
    },
  },

  data: {
    capsuleStage:'idle',capsuleTransform:'none',capsuleLabelTransform:'none',
    capsuleLabelLeft:0,capsuleLabelTop:0,capsuleLabelWidth:0,capsuleLabelHeight:0,capsuleLabelText:'',
    capsuleDotVisible:false,capsuleDotHasTarget:false,capsuleDotLeft:0,capsuleDotTop:0,capsuleDotWidth:6,capsuleDotHeight:6,
    capsuleDotTransform:'none',capsuleDotStatus:'unlinked',
    canScan: false,
    hasLinkedPeers: false,
    linked: false,
    status: 'unlinked',
    statusLabel: 'Not connected',
    deviceName: 'WeChat Mini Program',
    deviceCount: 0,
    devices: [] as DeviceViewModel[],
    subView: 'home' as ModalSubView,
    pageDirection: 'forward',
    pageStaging: false,
    departingPage: '' as ModalPage | '',
    departingCodeCells: buildCodeCells(''),
    departingConnectLabel: '',
    departingQr: { ready: false, code: '', countdown: '' },
    showcaseForeground:true,pairCelebrate:false,
    claimRecovery: false,
    pairFlowActive:false,pairFeedback:'none' as PairFeedback,pairResultTitle:'',pairResultDescription:'',pairCanDone:false,pairCanRetry:false,
    resultDevices:[] as DeviceViewModel[],showcaseFrame:showcaseFrameAt(0),
    displayCode: '',
    qrPayload: '',
    qrSizePx: 148,
    countdownText: '05:00',
    ticketExpired: false,
    qrMorph:false,qrTransform:'none',qrSettled:false,qrRequestActive:false,qrReady:false,qrVerifiedCode:'',
    codeInput: '',
    codeCells: buildCodeCells(''),
    codeReady: false,
    codeFocus: false,codeInvalid:false,codeClearing:false,connectFeedback:'',mergeConfirm:false,removingId:'',
    inputMorph:false,inputTransform:'none',
    busy: false,
    manualFeedback: 'idle' as InlineFeedbackPhase,
    clipboard: {
      copy: clipboardCaption('Copy', false),
      paste: clipboardCaption('Paste', false),
      retry: clipboardCaption('Retry', false),
      copied: clipboardCaption('Copied', true),
      pasted: clipboardCaption('Pasted', true),
    },
    copyFeedback: 'idle',
    pasteConfirmed: false,
    confirmRemovalId:'',rowPositioning:false,rowTransforms:{} as Record<string,string>,
    actionFeedback: {target: '', label: '', deviceId: ''},
    dragOffsetPx: 0,
    dragging: false,
  },

  observers: {
    'visible, showcaseForeground, subView, hasLinkedPeers'(){this.reconcileShowcase();},
    subView(next: ModalSubView) {
      // applySnapshot also writes subView when it has not changed. A sync
      // refresh while the system scanner is open must not cancel its result.
      const rt = getModalRuntime(this);
      if (rt.scan && rt.scan.source !== next) rt.scan = undefined;
      if (next !== 'qr') {this.resetCopyFeedback();this.resetQrMorph();}
      if (next !== 'code') this.resetInputMorph();
      if (next !== 'home') {
        this.resetRowMotion();
        if(this.data.confirmRemovalId)this.setData({confirmRemovalId:''});
        rt.manualGeneration++;
        if (rt.feedbackTimer !== undefined) clearTimeout(rt.feedbackTimer);
        rt.feedbackTimer = undefined;
        if (this.data.manualFeedback !== 'idle') this.setData({ manualFeedback: 'idle' });
      }
    },
  },

  lifetimes: {
    detached() {
      this.handleCloseCleanup();
    },
  },

  pageLifetimes:{
    hide(){this.setData({showcaseForeground:false});},
    show(){this.setData({showcaseForeground:true});},
  },

  methods: {
    setPanelData(
      patch: Record<string, unknown> & {
        subView?: ModalSubView;
        hasLinkedPeers?: boolean;
        pageDirection?: 'back' | 'forward';
      },
      done?: () => void,
    ): void {
      const { pageDirection = 'forward', ...changes } = patch;
      const previous = pageFor(this.data.subView, this.data.hasLinkedPeers);
      const next = pageFor(changes.subView ?? this.data.subView,
        changes.hasLinkedPeers ?? this.data.hasLinkedPeers);
      if (previous !== next) this.resetActionFeedback();
      if (next === 'devices' && previous !== 'devices' && this.data.departingPage !== 'devices') {
        getModalRuntime(this).deviceListScrolled = false;
      }
      if (!this.data.visible || previous === next) {
        this.setData(changes, done);
        return;
      }

      const rt = getModalRuntime(this);
      if (rt.pageTransitionTimer !== undefined) clearTimeout(rt.pageTransitionTimer);
      const token = {};
      rt.pageTransitionToken = token;
      // A newly mounted page needs one render at its starting offset.
      // During Back both pages already exist. Let the browser reverse the
      // running transitions from the current frame instead of restarting.
      const stage = next !== this.data.departingPage;
      this.setData({
        ...changes,
        pageDirection,
        pageStaging: stage,
        departingPage: previous,
        departingCodeCells: previous === 'code' ? this.data.codeCells : [],
        departingConnectLabel: previous === 'code'
          ? this.data.connectFeedback || (this.data.busy ? 'Connecting…' : 'Connect')
          : '',
        departingQr: previous === 'qr'
          ? { ready: this.data.qrReady, code: this.data.displayCode, countdown: this.data.countdownText }
          : { ready: false, code: '', countdown: '' },
      }, () => {
        if (rt.pageTransitionToken !== token) return;
        const finishRender = () => {
          if (rt.pageTransitionToken !== token) return;
          rt.pageTransitionTimer = setTimeout(() => this.resetPageMotion(), PAGE_TRANSITION_MS);
        };
        if (stage) this.setData({ pageStaging: false }, finishRender);
        else finishRender();
        done?.();
      });
    },

    resetPageMotion(): void {
      const rt = getModalRuntime(this);
      if (rt.pageTransitionTimer !== undefined) clearTimeout(rt.pageTransitionTimer);
      rt.pageTransitionTimer = undefined;
      rt.pageTransitionToken = undefined;
      if (this.data.departingPage) this.setData({
        departingPage: '',
        pageStaging: false,
        departingCodeCells: [],
        departingConnectLabel: '',
        departingQr: { ready: false, code: '', countdown: '' },
      });
    },

    stopShowcase(reset=false):void{
      const rt=getModalRuntime(this);
      rt.showcaseEpoch=(rt.showcaseEpoch??0)+1;
      if(rt.showcaseTimer!==undefined)clearTimeout(rt.showcaseTimer);
      rt.showcaseTimer=undefined;
      if(rt.showcaseStartedAt!==undefined)rt.showcaseElapsed=Math.max(0,Date.now()-rt.showcaseStartedAt)%C2_CYCLE_MS;
      rt.showcaseStartedAt=undefined;
      if(reset)rt.showcaseElapsed=0;
    },

    reconcileShowcase():void{
      const rt=getModalRuntime(this);
      const inIntro=this.data.visible&&this.data.subView==='home'&&!this.data.hasLinkedPeers;
      if(!inIntro||!this.data.showcaseForeground){this.stopShowcase(!inIntro);return;}
      if(rt.showcaseStartedAt!==undefined)return;
      if(!rt.showcasePlatforms){
        const info=typeof wx.getDeviceInfo==='function'?wx.getDeviceInfo():wx.getSystemInfoSync();
        rt.showcasePlatforms=showcasePlatformsFor(info.platform,Math.random()<0.5);
      }
      const platforms=rt.showcasePlatforms;
      const epoch=(rt.showcaseEpoch??0)+1;rt.showcaseEpoch=epoch;
      rt.showcaseStartedAt=Date.now()-(rt.showcaseElapsed??0);
      const tick=()=>{
        if(epoch!==rt.showcaseEpoch||rt.showcaseStartedAt===undefined||!this.data.visible||this.data.subView!=='home'||this.data.hasLinkedPeers||!this.data.showcaseForeground)return;
        const elapsed=Math.max(0,Date.now()-rt.showcaseStartedAt)%C2_CYCLE_MS;
        this.setData({showcaseFrame:showcaseFrameAt(elapsed,platforms)});
        rt.showcaseTimer=setTimeout(tick,nextShowcaseDelay(elapsed));
      };
      tick();
    },

    handleOpen(): void {
      const rt = getModalRuntime(this);
      rt.touchStartX = null;
      rt.touchStartY = null;
      rt.touchDeltaY = 0;
      rt.pairCelebrated=false;
      syncService.init();
      const snap = syncService.getSnapshot();
      // Do not replay the previous visit's error on the newly opened sheet.
      rt.lastError = snap.errorMessage || snap.errorCode;
      rt.unsubscribeSync?.();
      rt.unsubscribeSync = syncService.subscribe((snap) => {
        this.applySnapshot(snap);
      });

      const recovery = recoveryPage(snap);
      this.setData({
        subView: recovery ?? 'home',
        qrSettled: recovery === 'qr',
        qrVerifiedCode: '', qrRequestActive: false,
        claimRecovery: recovery === 'code',
        hasLinkedPeers: snap.hasLinkedPeers,
        pairFlowActive:false,pairFeedback:'none',pairCelebrate:false,
        codeInput: '',
        codeCells: buildCodeCells(''),
        codeReady: false,
        codeFocus: false,
        codeInvalid:false,codeClearing:false,connectFeedback:'',mergeConfirm:false,removingId:'',
        busy: false,
        manualFeedback: 'idle',
        ticketExpired: false,
        dragOffsetPx: 0,
        dragging: false,
      });

      this.setData({canScan:typeof wx.scanCode==='function'});
      this.applySnapshot(snap);
      this.resetCapsuleFlight();
      if (snap.linked) {
        void syncService.refreshDevices();
      }
    },

    handleCloseCleanup(): void {
      this.stopShowcase(true);
      this.resetActionFeedback();
      // Keep the drag distance through the close. handleOpen resets it.
      if (this.data.dragging) this.setData({ dragging: false });
      getModalRuntime(this).showcasePlatforms=undefined;
      this.resetCapsuleFlight();
      this.resetPageMotion();
      this.resetCopyFeedback();
      this.resetInputMorph();
      this.resetQrMorph();
      this.resetRowMotion();
      if(this.data.confirmRemovalId)this.setData({confirmRemovalId:''});
      const rt = getModalRuntime(this);
      rt.manualGeneration++;
      rt.pairFlowGeneration++;
      rt.scan=undefined;
      rt.mergeDecision?.(false);rt.mergeDecision=undefined;
      if(rt.codeNoticeTimer!==undefined)clearTimeout(rt.codeNoticeTimer);
      if(rt.codeClearTimer!==undefined)clearTimeout(rt.codeClearTimer);
      if(rt.removalTimer!==undefined)clearTimeout(rt.removalTimer);
      rt.codeNoticeTimer=undefined;rt.codeClearTimer=undefined;rt.removalTimer=undefined;
      rt.removalToken=undefined;
      if (rt.feedbackTimer !== undefined) clearTimeout(rt.feedbackTimer);
      rt.feedbackTimer = undefined;
      this.clearCountdownTimer();
      this.clearQrRetryTimer();
      rt.unsubscribeSync?.();
      rt.unsubscribeSync = undefined;
      rt.lastDrawnQrPayload = '';
      rt.touchStartX = null;
      rt.touchStartY = null;
      rt.touchDeltaY = 0;
    },

    computeStatusLabel(snap: SyncEngineSnapshot): string {
      const p = projectSyncPresentation(snap, typeof wx.scanCode === 'function');
      const label = formatSyncTime(p.lastSuccessfulSyncAtMs);
      return manualSyncStatusLabel(p.freshness, label, this.data.manualFeedback === 'running');
    },

    applySnapshot(snap: SyncEngineSnapshot, finishingRemoval = false): void {
      // Service events may precede the request result. Retain the row until
      // the result is known, then read the newest snapshot after folding.
      if(getModalRuntime(this).removalToken)return;
      const devices = toDeviceViewModels(projectSyncPresentation(snap,false).devices);
      const hasLinkedPeers = snap.hasLinkedPeers;
      let nextSubView: ModalSubView = this.data.subView;
      let acknowledgeCompletion=false;

      // Lost create and claim responses stay on the control that can retry
      // them. Explicit Back takes precedence over later polling snapshots.
      const recovery = recoveryPage(snap);
      if (nextSubView === 'result' && recovery) nextSubView = recovery;
      if (nextSubView === 'qr' && !recovery && snap.ticketStatus === 'consumed') nextSubView = 'result';
      const phase=projectPairFeedback(snap,this.data.pairFlowActive||Boolean(snap.pairingBusy));
      if(nextSubView==='result'&&!this.data.pairFlowActive&&snap.linked&&
          ['completed','alreadyConnected','pending'].includes(phase)){
        nextSubView='home';acknowledgeCompletion=true;
      }

      const remaining=snap.pairingRemainingMs??0;
      const ticketExpired = snap.ticketStatus==='expired'||(Boolean(snap.activeTicket)&&remaining<=0);
      const ticket=projectSyncPresentation(snap,false).actionableTicket;

      const patch: Record<string, unknown> & { subView: ModalSubView; hasLinkedPeers: boolean } = {
        subView: nextSubView,
        linked: snap.linked,
        hasLinkedPeers,
        status: snap.status,
        statusLabel: this.computeStatusLabel(snap),
        deviceName: snap.deviceName || 'WeChat Mini Program',
        deviceCount: devices.length,
        devices,
        ticketExpired,
        claimRecovery: recovery === 'code' || (this.data.claimRecovery && this.data.pairFlowActive),
      };
      if (recovery === 'qr' && nextSubView === 'qr' && !this.data.qrRequestActive) {
        patch.qrSettled = true;
        patch.qrVerifiedCode = '';
      }

      if(nextSubView==='result')Object.assign(patch,this.pairResultPatch(snap));
      const ready=nextSubView==='qr'&&!recovery&&this.data.qrSettled&&!this.data.qrRequestActive&&Boolean(ticket)&&snap.activeTicket?.code===this.data.qrVerifiedCode;
      patch.qrReady=ready;
      patch.displayCode=ready&&ticket?ticket.displayCode:'';
      patch.qrPayload=ready&&ticket?ticket.qrPayload:'';
      patch.countdownText=formatCountdown(remaining);
      if (ready) this.startCountdownTimer();
      else this.clearCountdownTimer();
      if(!ready)getModalRuntime(this).lastDrawnQrPayload='';

      if ((!hasLinkedPeers && this.data.manualFeedback !== 'idle') ||
          (this.data.manualFeedback === 'success' && projectSyncPresentation(snap,false).freshness !== 'upToDate')) {
        const rt = getModalRuntime(this);
        rt.manualGeneration++;
        if (rt.feedbackTimer !== undefined) clearTimeout(rt.feedbackTimer);
        rt.feedbackTimer = undefined;
        patch.manualFeedback = 'idle';
      }
      if (snap.activeTicket?.displayCode !== this.data.displayCode || ticketExpired || !snap.ticketVerified || snap.ticketStatus !== 'pending') this.resetCopyFeedback();
      if(this.data.confirmRemovalId&&!devices.some(d=>d.deviceId===this.data.confirmRemovalId))patch.confirmRemovalId='';
      const changed=devices.map(d=>d.deviceId).join('|')!==this.data.devices.map(d=>d.deviceId).join('|');
      if (finishingRemoval) Object.assign(patch, {confirmRemovalId:'', removingId:'', busy:false});
      if(!finishingRemoval&&changed&&hasLinkedPeers&&this.data.hasLinkedPeers&&this.data.subView==='home'&&nextSubView==='home')this.animateDeviceRows(patch,devices);
      else this.setPanelData(patch,()=>{if(acknowledgeCompletion)syncService.acknowledgePairOutcome();});

      if (this.data.visible && ready && ticket) this.scheduleDrawQr(ticket.qrPayload);

      // Snapshots repeat during polling. Keep action failures on their own
      // controls and announce a background failure just once per occurrence.
      const rt = getModalRuntime(this);
      const error = snap.errorMessage || snap.errorCode;
      const fresh = error && error !== rt.lastError;
      rt.lastError = error;
      if (!fresh || !this.data.visible || snap.revokedNotice || finishingRemoval ||
          this.data.pairFlowActive || this.data.manualFeedback === 'running' || nextSubView === 'code') return;
      if (nextSubView === 'qr' && !ready) {
        if (!this.data.qrRequestActive && !ticketExpired) this.showActionFeedback('qr', qrFailure(snap));
      } else if (nextSubView === 'result' && phase === 'pending') {
        this.showActionFeedback('result', syncFailure(snap));
      } else {
        wx.showToast({ title: syncFailure(snap), icon: 'none', duration: 2400, mask: false });
      }
    },

    resetCapsuleFlight():void{
      const rt=getModalRuntime(this);rt.capsuleGeneration++;
      if(rt.capsuleTimer!==undefined)clearTimeout(rt.capsuleTimer);
      rt.capsuleTimer=undefined;
      rt.capsuleReturn=undefined;rt.capsuleStartedAt=undefined;
      if(this.data.capsuleStage!=='idle')this.setData({capsuleStage:'idle',capsuleTransform:'none',capsuleLabelTransform:'none',capsuleDotVisible:false,capsuleDotTransform:'none'});
      this.triggerEvent('capsuleflight',{hidden:false});
    },

    startCapsuleOpening():void{
      const origin=this.data.capsuleOrigin as {surface:WechatMiniprogram.BoundingClientRectCallbackResult;label:WechatMiniprogram.BoundingClientRectCallbackResult;dot?:WechatMiniprogram.BoundingClientRectCallbackResult|null;dotStatus?:string;text:string;width:number;height:number}|null;
      const info=wx.getWindowInfo();
      if(!origin?.surface||!origin.label||origin.width!==info.windowWidth||origin.height!==info.windowHeight)return;
      const rt=getModalRuntime(this),generation=++rt.capsuleGeneration;
      this.setData({capsuleStage:'measure',capsuleTransform:'none'},()=>{
        this.measureCapsuleFlight(generation,false);
      });
    },

    measureCapsuleFlight(generation:number,closing:boolean):void{
      const rt=getModalRuntime(this);
      const origin=this.data.capsuleOrigin as {surface:WechatMiniprogram.BoundingClientRectCallbackResult;label:WechatMiniprogram.BoundingClientRectCallbackResult;dot?:WechatMiniprogram.BoundingClientRectCallbackResult|null;dotStatus?:string;text:string;width:number;height:number}|null;
      const info=wx.getWindowInfo();
      if(!origin||origin.width!==info.windowWidth||origin.height!==info.windowHeight){
        this.resetCapsuleFlight();if(closing)this.triggerEvent('close');return;
      }
      const query=this.createSelectorQuery();
      query.select('#sync-capsule-target').boundingClientRect();
      query.select('#sync-progress-target').boundingClientRect();
      query.select('#sync-status-target').boundingClientRect();
      query.exec(rects=>{
        if(generation!==rt.capsuleGeneration||!this.data.visible)return;
        const [target,label,dotTarget]=rects;
        if(!target?.width||!target.height){this.resetCapsuleFlight();if(closing)this.triggerEvent('close');return;}
        // Drag coordinates are measured from the painted current position.
        const baseTop=target.top-(this.data.dragging?this.data.dragOffsetPx:0);
        const transform=invertSurface(origin.surface,{...target,top:baseTop});
        if(!transform){this.resetCapsuleFlight();if(closing)this.triggerEvent('close');return;}
        const finalLabel=label?.width?label:origin.label;
        const labelTransform='translate('+(origin.label.left-finalLabel.left)+'px,'+(origin.label.top-finalLabel.top)+'px)';
        const sourceDot=origin.dot;
        const dotVisible=Boolean(sourceDot&&sourceDot.width&&sourceDot.height);
        const hasDotTarget=Boolean(dotTarget?.width&&dotTarget?.height);
        const finalDot=hasDotTarget?dotTarget:(sourceDot??origin.label);
        const dotTransform=dotVisible&&sourceDot?invertSurface(sourceDot,finalDot)??'none':'none';
        rt.capsuleReturn={surface:transform,label:labelTransform,dot:dotTransform};
        const patch={capsuleDotVisible:dotVisible,capsuleDotHasTarget:hasDotTarget,capsuleDotLeft:finalDot.left,
          capsuleDotTop:finalDot.top,capsuleDotWidth:finalDot.width,capsuleDotHeight:finalDot.height,
          capsuleDotStatus:origin.dotStatus??'unlinked',capsuleDotTransform:closing?'none':dotTransform,capsuleLabelLeft:finalLabel.left,capsuleLabelTop:finalLabel.top,
          capsuleLabelWidth:Math.max(origin.label.width,finalLabel.width),capsuleLabelHeight:finalLabel.height,
          capsuleLabelText:origin.text,capsuleLabelTransform:closing?'none':labelTransform,
          capsuleTransform:closing?(this.data.dragging?'translateY('+this.data.dragOffsetPx+'px)':'none'):transform,
          capsuleStage:'start',dragging:false,dragOffsetPx:0};
        this.setData(patch,()=>{
          if(generation!==rt.capsuleGeneration)return;
          this.triggerEvent('capsuleflight',{hidden:true});
          rt.capsuleTimer=setTimeout(()=>{
            if(generation!==rt.capsuleGeneration)return;
            rt.capsuleStartedAt=Date.now();
            this.setData({capsuleStage:closing?'closing':'opening',
              capsuleTransform:closing?transform:'none',capsuleLabelTransform:closing?labelTransform:'none',capsuleDotTransform:closing?dotTransform:'none'});
            rt.capsuleTimer=setTimeout(()=>this.finishCapsuleFlight(generation,closing),580);
          },20);
        });
      });
    },

    finishCapsuleFlight(generation:number,closing:boolean):void{
      const rt=getModalRuntime(this);
      if(generation!==rt.capsuleGeneration)return;
      if(rt.capsuleTimer!==undefined)clearTimeout(rt.capsuleTimer);
      rt.capsuleTimer=undefined;
      this.setData({capsuleStage:'idle',capsuleTransform:'none',capsuleLabelTransform:'none',capsuleDotVisible:false,capsuleDotTransform:'none'});
      if(closing){this.triggerEvent('capsuleflight',{hidden:false});this.triggerEvent('close');}
    },

    onCapsuleTransitionEnd(event:WechatMiniprogram.CustomEvent):void{
      if(event.target.id!=='sync-capsule-target')return;
      const rt=getModalRuntime(this),stage=this.data.capsuleStage;
      // A stale opening transitionend must not settle an interrupted close.
      // The generation-bound timer remains authoritative for short/reversed flights.
      if(rt.capsuleStartedAt===undefined||Date.now()-rt.capsuleStartedAt<145)return;
      const property=(event.detail as {propertyName?:string}|undefined)?.propertyName;
      if(property&&property!=='transform'&&property!=='opacity')return;
      if(stage==='opening'||stage==='closing')this.finishCapsuleFlight(rt.capsuleGeneration,stage==='closing');
    },

    onClose(): void {
      if(this.data.busy&&!this.data.qrRequestActive&&!this.data.pairFlowActive)return;
      const rt=getModalRuntime(this);
      rt.mergeDecision?.(false);rt.mergeDecision=undefined;
      rt.scan=undefined;
      this.resetCapsuleFlight();
      this.triggerEvent('close');
    },

    noop(): void {
      // 阻止点击事件穿透到底层列表
    },

    // -------------------------------------------------------------- 下滑关闭手势

    onDeviceListScroll(event: WechatMiniprogram.ScrollViewScroll): void {
      getModalRuntime(this).deviceListScrolled = event.detail.scrollTop > 0;
    },

    onSheetTouchStart(event: WechatMiniprogram.TouchEvent): void {
      if (this.data.busy&&!this.data.pairFlowActive&&!this.data.qrRequestActive) return;
      const touch = event.touches && event.touches.length === 1 && event.touches[0];
      if (!touch) return;
      const rt = getModalRuntime(this);
      // A pull that starts below the first row belongs to the list until
      // release, even if the list reaches its top before the finger lifts.
      if (event.mark?.devices && rt.deviceListScrolled) {
        this.onSheetTouchCancel();
        return;
      }
      rt.touchStartX = touch.clientX;
      rt.touchStartY = touch.clientY;
      rt.touchDeltaY = 0;
    },

    onSheetTouchMove(event: WechatMiniprogram.TouchEvent): void {
      const rt = getModalRuntime(this);
      if (rt.touchStartY === null || rt.touchStartX === null || (this.data.busy&&!this.data.pairFlowActive&&!this.data.qrRequestActive)) return;
      const touch = event.touches && event.touches[0];
      if (!touch) return;
      const deltaY = touch.clientY - rt.touchStartY;
      const deltaX = Math.abs(touch.clientX - rt.touchStartX);
      if (!this.data.dragging && (deltaY < -10 || deltaX > 18 && deltaX > deltaY)) {
        rt.touchStartX = null;
        rt.touchStartY = null;
        return;
      }
      const dy = Math.max(0, Math.round(deltaY));
      rt.touchDeltaY = dy;
      if (this.data.dragging || dy > 10 && dy > deltaX * 1.2) {
        this.setData({ dragging: true, dragOffsetPx: Math.min(dy, 360) });
      }
    },

    onSheetTouchEnd(): void {
      const rt = getModalRuntime(this);
      if (rt.touchStartY === null) return;
      const shouldClose = rt.touchDeltaY > 68;
      rt.touchStartX = null;
      rt.touchStartY = null;
      rt.touchDeltaY = 0;
      if (shouldClose) {
        this.onClose();
      } else if (this.data.dragging || this.data.dragOffsetPx > 0) {
        this.setData({ dragging: false, dragOffsetPx: 0 });
      }
    },

    onSheetTouchCancel(): void {
      const rt = getModalRuntime(this);
      rt.touchStartX = null;
      rt.touchStartY = null;
      rt.touchDeltaY = 0;
      if (this.data.dragging || this.data.dragOffsetPx > 0) {
        this.setData({ dragging: false, dragOffsetPx: 0 });
      }
    },

    resetActionFeedback(): void {
      const rt = getModalRuntime(this);
      if (rt.actionTimer !== undefined) clearTimeout(rt.actionTimer);
      rt.actionTimer = undefined;
      if (this.data.actionFeedback?.target) this.setData({ actionFeedback: {target: '', label: '', deviceId: ''} });
    },

    showActionFeedback(target: 'qr' | 'result' | 'device', label: string, deviceId = ''): void {
      const rt = getModalRuntime(this);
      this.resetActionFeedback();
      this.setData({ actionFeedback: {target, label, deviceId} });
      rt.actionTimer = setTimeout(() => this.resetActionFeedback(), 2400);
    },

    // -------------------------------------------------------------- 扫码/展码/输码

    onScanQr(): void {
      const rt = getModalRuntime(this);
      const source = this.data.subView;
      if (rt.scan || this.data.busy || this.data.codeClearing || this.data.claimRecovery || !this.data.visible ||
          !this.data.canScan || (source !== 'qr' && source !== 'code')) return;
      if (recoveryPage(syncService.getSnapshot()) === 'qr') {
        this.showActionFeedback('qr', 'Refresh first');
        return;
      }
      const scan = rt.scan = { source };
      const consume = () => {
        if (rt.scan !== scan) return false;
        rt.scan = undefined;
        return this.data.visible && this.data.subView === source &&
          this.data.capsuleStage !== 'closing' && !this.data.busy;
      };
      const feedback = (message: string, invalid = false) => {
        if (source === 'qr') this.onShowCodeInput();
        this.showCodeFeedback(message, invalid);
      };
      wx.scanCode({
        onlyFromCamera: false,
        scanType: ['qrCode'],
        success: (res) => {
          if (!consume()) return;
          const code = normalizePairingCode(res.result || '');
          if (!code) {
            feedback('Invalid pairing QR code', true);
            return;
          }
          // The common claim path fills the cells and locks input in one update.
          void this.performPlanAClaim(code);
        },
        fail: (err) => {
          if (!consume()) return;
          const message = err.errMsg || '';
          if (/cancel/i.test(message)) return;
          const denied = /auth(?:orize)?\s*den(?:y|ied)|authorize|permission denied|no permission/i.test(message);
          feedback(denied ? 'Camera access denied' : 'Camera unavailable');
        },
      });
    },

    resetQrMorph():void{
      const rt=getModalRuntime(this);rt.qrGeneration++;
      if(rt.qrMorphTimer!==undefined)clearTimeout(rt.qrMorphTimer);
      rt.qrMorphTimer=undefined;
      rt.lastDrawnQrPayload='';
      this.clearQrRetryTimer();
      if (this.data.qrRequestActive) this.setData({qrRequestActive:false, busy:false});
      if(this.data.qrMorph||this.data.qrSettled||this.data.qrReady||this.data.qrVerifiedCode)this.setData({qrMorph:false,qrTransform:'none',qrSettled:false,qrReady:false,qrVerifiedCode:''});
    },

    onGenerateCode(event?:WechatMiniprogram.TouchEvent): void {
      if (this.data.busy || this.data.qrRequestActive || !this.data.visible) return;
      if (recoveryPage(syncService.getSnapshot()) === 'code') {
        this.onShowCodeInput();
        return;
      }
      this.clearCountdownTimer();
      this.resetCopyFeedback();
      this.resetActionFeedback();
      const opening=this.data.subView!=='qr';
      const regenerate=!opening&&this.data.ticketExpired;
      this.resetQrMorph();
      const rt=getModalRuntime(this),generation=rt.qrGeneration;
      const open=(source?:WechatMiniprogram.BoundingClientRectCallbackResult)=>{
        if(generation!==rt.qrGeneration||!this.data.visible)return;
        this.setPanelData({subView:'qr',pageDirection:'forward',busy:true,qrRequestActive:true,qrSettled:!source,qrReady:false,
          qrMorph:Boolean(source),qrTransform:'none',displayCode:'',qrPayload:'',ticketExpired:false},()=>{
          if(!source)return;
          this.createSelectorQuery().select('#sync-qr-target').boundingClientRect(raw=>{
            if(generation!==rt.qrGeneration||this.data.subView!=='qr')return;
            const target=Array.isArray(raw)?raw[0]:raw;
            if(!target||!target.width||!target.height){this.setData({qrSettled:true,qrMorph:false},()=>this.applySnapshot(syncService.getSnapshot()));return;}
            const transform='translate('+(source.left-target.left)+'px,'+(source.top-target.top)+'px) scale('+(source.width/target.width)+','+(source.height/target.height)+')';
            this.setData({qrTransform:transform},()=>{
              if(generation!==rt.qrGeneration)return;
              rt.qrMorphTimer=setTimeout(()=>{
                if(generation!==rt.qrGeneration)return;
                this.setData({qrTransform:'none',qrMorph:false});
                rt.qrMorphTimer=setTimeout(()=>{
                  if(generation!==rt.qrGeneration)return;
                  rt.qrMorphTimer=undefined;
                  this.setData({qrSettled:true},()=>this.applySnapshot(syncService.getSnapshot()));
                },480);
              },20);
            });
          }).exec();
        });
        let verifiedCode='';
        void syncService.createPairingCode(regenerate).then(ticket => {
          verifiedCode = ticket?.code ?? '';
        }).catch(() => {
          // The engine records the specific transport error in the snapshot.
          verifiedCode = '';
        }).finally(() => {
          if (generation !== rt.qrGeneration || !this.data.visible || this.data.subView !== 'qr') return;
          this.setData({busy:false, qrRequestActive:false, qrVerifiedCode:verifiedCode});
          const snapshot = syncService.getSnapshot();
          this.applySnapshot(snapshot);
          if (!verifiedCode && this.data.subView === 'qr' && !this.data.ticketExpired) {
            this.showActionFeedback('qr', qrFailure(snapshot));
          }
        });
      };
      open();
    },

    onCancelSubView(): void {
      if(this.data.mergeConfirm){this.resolveMerge(false);return;}
      if(this.data.busy&&!this.data.qrRequestActive)return;
      const kind=this.data.subView;
      if(kind!=='qr'&&kind!=='code')return;
      this.clearCountdownTimer();
      syncService.clearError();
      this.setPanelData({subView:'home',pageDirection:'back',codeInput:'',codeCells:buildCodeCells(''),
        codeReady:false,codeFocus:false,connectFeedback:'',codeInvalid:false,codeClearing:false});
    },

    resetCopyFeedback(): void {
      const rt=getModalRuntime(this);
      rt.copyGeneration++;
      rt.copyPending = false;
      if(rt.copyTimer!==undefined) clearTimeout(rt.copyTimer);
      rt.copyTimer=undefined;
      if(this.data.copyFeedback!=='idle') this.setData({copyFeedback:'idle'});
    },

    onCopyCode(): void {
      const snapshot=syncService.getSnapshot();
      const code=copyablePairingCode(snapshot,this.data.displayCode);
      const rt = getModalRuntime(this);
      if (!this.data.visible || this.data.subView !== 'qr' || !this.data.qrReady || rt.copyPending ||
          this.data.ticketExpired || !code || this.data.capsuleStage === 'closing') return;
      const generation = ++rt.copyGeneration;
      rt.copyPending = true;
      const finish = (ok: boolean) => {
        if (generation !== rt.copyGeneration || !rt.copyPending) return;
        rt.copyPending = false;
        if (!this.data.visible || this.data.subView !== 'qr' || this.data.capsuleStage === 'closing') return;
        const current = copyablePairingCode(syncService.getSnapshot(), this.data.displayCode);
        if (current !== code) { this.resetCopyFeedback(); return; }
        if (rt.copyTimer !== undefined) clearTimeout(rt.copyTimer);
        if (ok) rt.lastCopiedCode = normalizePairingCode(code) || undefined;
        this.setData({ copyFeedback: ok ? 'copied' : 'failed' });
        rt.copyTimer = setTimeout(() => {
          rt.copyTimer = undefined;
          this.setData({ copyFeedback: 'idle' });
        }, CLIPBOARD_HOLD_MS);
      };
      wx.setClipboardData({
        data: code,
        success: () => { if(generation===rt.copyGeneration&&this.data.visible) wx.hideToast(); finish(true); },
        fail: () => finish(false),
      });
    },

    resetInputMorph():void{
      this.resetPasteFeedback();
      const rt=getModalRuntime(this);rt.inputGeneration++;
      if(rt.inputTimer!==undefined)clearTimeout(rt.inputTimer);
      if(rt.codeNoticeTimer!==undefined)clearTimeout(rt.codeNoticeTimer);
      if(rt.codeClearTimer!==undefined)clearTimeout(rt.codeClearTimer);
      rt.inputTimer=undefined;
      rt.codeNoticeTimer=undefined;
      rt.codeClearTimer=undefined;
      if(this.data.inputMorph)this.setData({inputMorph:false,inputTransform:'none'});
    },

    onShowCodeInput(): void {
      if(this.data.busy||!this.data.visible||this.data.subView==='code')return;
      const recovery = recoveryPage(syncService.getSnapshot());
      if (recovery === 'qr') {
        this.setPanelData({subView:'qr', qrSettled:true, qrRequestActive:false, qrReady:false, qrVerifiedCode:''});
        this.showActionFeedback('qr', 'Refresh first');
        return;
      }
      this.resetInputMorph();
      const rt=getModalRuntime(this),generation=rt.inputGeneration;
      const open=(source?:WechatMiniprogram.BoundingClientRectCallbackResult)=>{
        if(generation!==rt.inputGeneration||!this.data.visible)return;
        syncService.clearError();
        this.setPanelData({subView:'code',pageDirection:'forward',codeInput:'',codeCells:buildCodeCells(''),codeReady:false,
          codeInvalid:false,codeClearing:false,connectFeedback:'',mergeConfirm:false,
          claimRecovery:recovery === 'code', codeFocus:!source && !recovery,
          inputMorph:Boolean(source),inputTransform:'none'},()=>{
          if(!source)return;
          this.createSelectorQuery().select('#sync-input-target').boundingClientRect(raw=>{
            if(generation!==rt.inputGeneration||!this.data.visible||this.data.subView!=='code')return;
            const target=Array.isArray(raw)?raw[0]:raw;
            if(!target||!target.width||!target.height){this.setData({inputMorph:false,codeFocus:true});return;}
            const transform='translate('+(source.left-target.left)+'px,'+(source.top-target.top)+'px) scale('+(source.width/target.width)+','+(source.height/target.height)+')';
            this.setData({inputTransform:transform},()=>{
              if(generation!==rt.inputGeneration)return;
              rt.inputTimer=setTimeout(()=>{
                if(generation!==rt.inputGeneration)return;
                this.setData({inputTransform:'none',inputMorph:false});
                rt.inputTimer=setTimeout(()=>{
                  if(generation===rt.inputGeneration&&this.data.subView==='code')this.setData({codeFocus:true});
                  rt.inputTimer=undefined;
                },480);
              },20);
            });
          }).exec();
        });
      };
      open();
    },

    resetPasteFeedback(): void {
      const rt = getModalRuntime(this);
      rt.pasteRequest = undefined;
      if (rt.pasteTimer !== undefined) clearTimeout(rt.pasteTimer);
      rt.pasteTimer = undefined;
      if (this.data.pasteConfirmed) this.setData({ pasteConfirmed: false });
    },

    onPasteCode(): void {
      const rt = getModalRuntime(this);
      if (rt.pasteRequest || !this.data.visible || this.data.subView !== 'code' ||
          this.data.busy || this.data.codeClearing || this.data.claimRecovery) return;
      const request = rt.pasteRequest = {};
      const consume = () => {
        if (rt.pasteRequest !== request) return false;
        rt.pasteRequest = undefined;
        return this.data.visible && this.data.subView === 'code' && !this.data.busy &&
          !this.data.codeClearing && this.data.capsuleStage !== 'closing';
      };
      wx.getClipboardData({
        success: res => {
          if (!consume()) return;
          const code = normalizePairingCode(res.data);
          if (!code) {
            this.resetPasteFeedback();
            this.showCodeFeedback(res.data ? 'Invalid pairing code' : 'Clipboard is empty', Boolean(res.data));
            return;
          }
          wx.hideToast();
          this.setData({
            codeInput: formatCodeInput(code), codeCells: buildCodeCells(code), codeReady: true,
            codeInvalid: false, connectFeedback: '', pasteConfirmed: true,
          });
          if (this.isOwnPairingCode(code)) this.showCodeFeedback(OWN_CODE_NOTICE, false);
          if (rt.pasteTimer !== undefined) clearTimeout(rt.pasteTimer);
          rt.pasteTimer = setTimeout(() => {
            rt.pasteTimer = undefined;
            this.setData({ pasteConfirmed: false });
          }, CLIPBOARD_HOLD_MS);
        },
        fail: () => {
          if (!consume()) return;
          this.resetPasteFeedback();
          this.showCodeFeedback('Clipboard unavailable', false);
        },
      });
    },

    showCodeFeedback(message:string,invalid:boolean):void{
      const rt=getModalRuntime(this);
      if(rt.codeNoticeTimer!==undefined)clearTimeout(rt.codeNoticeTimer);
      this.setData({connectFeedback:message,codeInvalid:invalid});
      rt.codeNoticeTimer=setTimeout(()=>{
        if(this.data.visible&&this.data.subView==='code')this.setData({connectFeedback:''});
        rt.codeNoticeTimer=undefined;
      },2400);
    },

    isOwnPairingCode(code: string): boolean {
      return !!code && (syncService.getSnapshot().activeTicket?.code === code ||
        getModalRuntime(this).lastCopiedCode === code);
    },

    onFocusCodeInput(): void {
      if (this.data.claimRecovery || this.data.busy) return;
      this.setData({ codeFocus: true });
    },

    onCodeInput(event: WechatMiniprogram.Input): void {
      if (this.data.codeClearing || this.data.claimRecovery || this.data.busy) return;
      this.resetPasteFeedback();
      const raw=event.detail.value||'';
      const previous=this.data.codeInput.replace(/[^A-Z0-9]/g,'');
      const incoming=raw.toUpperCase().replace(/[^A-Z0-9]/g,'');
      if(this.data.codeInvalid&&incoming.length<previous.length){
        const rt=getModalRuntime(this);
        if(rt.codeClearTimer!==undefined)clearTimeout(rt.codeClearTimer);
        this.setData({codeClearing:true,codeReady:false,codeFocus:false,connectFeedback:''});
        rt.codeClearTimer=setTimeout(()=>{
          rt.codeClearTimer=undefined;
          if(this.data.visible&&this.data.subView==='code')this.setData({codeInput:'',codeCells:buildCodeCells(''),
            codeReady:false,codeInvalid:false,codeClearing:false,codeFocus:true});
        },400);
        return;
      }
      const invalid=[...raw.toUpperCase()].some(ch=>ch!=='-'&&ch.trim()!==''&&!PAIRING_ALPHABET.includes(ch));
      const formatted = formatCodeInput(raw);
      const clean = formatted.replace(/[^A-Z0-9]/g, '');
      this.setData({
        codeInput: formatted,
        codeCells: buildCodeCells(clean),
        codeReady: clean.length === 8,
        codeInvalid:invalid,connectFeedback:'',
      });
      if(invalid)this.showCodeFeedback('Invalid pairing code',true);
      else if (this.isOwnPairingCode(clean)) this.showCodeFeedback(OWN_CODE_NOTICE, false);
    },

    onSubmitCode(): void {
      if (this.data.busy || this.data.codeClearing || this.data.subView !== 'code') return;
      if (this.data.claimRecovery) {
        void this.performPlanAClaim('', true);
        return;
      }
      if (this.data.connectFeedback || !this.data.codeReady) return;
      const code = normalizePairingCode(this.data.codeInput);
      if (!code) {
        this.showCodeFeedback('Invalid pairing code',true);
        return;
      }
      void this.performPlanAClaim(code);
    },

    pairResultPatch(snap:SyncEngineSnapshot):Record<string,unknown>{
      const phase=projectPairFeedback(snap,this.data.pairFlowActive||Boolean(snap.pairingBusy));
      const rt=getModalRuntime(this);
      const celebrate=phase==='completed'&&(!rt.pairCelebrated||(this.data.pairFeedback==='completed'&&this.data.pairCelebrate));
      if(phase==='completed')rt.pairCelebrated=true;
      const titles:Record<PairFeedback,string>={none:'Connecting…',connecting:'Connecting…',syncing:'Syncing…',completed:"You're all set.",pending:'Device connected.',alreadyConnected:'Already connected.',unknown:'',disconnected:'Device disconnected.'};
      const descriptions:Record<PairFeedback,string>={none:'Checking the pairing request.',connecting:'Checking the pairing request.',syncing:'Your device is connected. Checking learning progress.',completed:'Your progress now syncs automatically.',pending:'Sync pending.',alreadyConnected:'This device is already in your sync group.',unknown:'',disconnected:'Your local progress is preserved.'};
      const visibleDevices=snap.linked&&phase!=='unknown'&&phase!=='connecting'&&phase!=='none'?projectSyncPresentation(snap,false).devices.slice(0,2):[];
      return {pairFeedback:phase,pairCelebrate:celebrate,pairResultTitle:titles[phase],pairResultDescription:descriptions[phase],
        pairCanDone:['completed','alreadyConnected','pending','disconnected'].includes(phase),
        pairCanRetry:phase==='pending',resultDevices:toDeviceViewModels(visibleDevices)};
    },

    async performPlanAClaim(normalizedCode: string, recover = false): Promise<void> {
      if(this.data.busy||!this.data.visible)return;
      if (!recover && this.isOwnPairingCode(normalizedCode)) {
        this.setPanelData({subView:'code', codeInput:formatCodeInput(normalizedCode),
          codeCells:buildCodeCells(normalizedCode), codeReady:true, codeFocus:false});
        this.showCodeFeedback(OWN_CODE_NOTICE, false);
        return;
      }
      const rt=getModalRuntime(this),generation=++rt.pairFlowGeneration;
      if (rt.codeNoticeTimer !== undefined) clearTimeout(rt.codeNoticeTimer);
      rt.pairCelebrated=false;
      let failed = false;
      this.setPanelData({busy:true,pairFlowActive:true,subView:'code',pageDirection:'forward',
        ...(!recover ? { codeInput:formatCodeInput(normalizedCode),
          codeCells:buildCodeCells(normalizedCode),codeReady:true } : {}),
        codeInvalid:false,codeClearing:false,connectFeedback:'',mergeConfirm:false,codeFocus:false});
      try{
        if (recover) await syncService.recoverPendingPairing();
        else await syncService.claimPairingCode(normalizedCode,()=>new Promise<boolean>(resolve=>{
          if(generation!==rt.pairFlowGeneration||!this.data.visible){resolve(false);return;}
          rt.mergeDecision=resolve;
          this.setData({mergeConfirm:true});
        }));
      }catch(_){
        // The engine retains its typed result and recovery journal.
        failed = true;
      }finally{
        if(generation===rt.pairFlowGeneration&&this.data.visible){
          const snap=syncService.getSnapshot();
          const phase=projectPairFeedback(snap);
          const connected=snap.linked&&['completed','alreadyConnected','pending'].includes(phase);
          const recovery = recoveryPage(snap);
          const next = recovery ?? (connected ? 'home' : 'code');
          this.setPanelData({busy:false,pairFlowActive:false,mergeConfirm:false,subView:next,pageDirection:'forward',
            claimRecovery: recovery === 'code',
            ...this.pairResultPatch(snap)},()=>{
              if(connected)syncService.acknowledgePairOutcome();
              else if(next==='code'&&(failed||snap.errorCode||snap.errorMessage)){
                this.showCodeFeedback(syncFailure(snap),
                  ['INVALID_CODE','CODE_NOT_FOUND','CODE_EXPIRED','CODE_USED'].includes(snap.errorCode));
              }
              if (next === 'qr') this.applySnapshot(snap);
            });
        }
      }
    },

    resolveMerge(confirmed:boolean):void{
      const rt=getModalRuntime(this),decision=rt.mergeDecision;
      if(!decision)return;
      rt.mergeDecision=undefined;
      this.setData({mergeConfirm:false});
      decision(confirmed);
    },
    onMergeConfirm():void{this.resolveMerge(true);},
    onMergeCancel():void{this.resolveMerge(false);},

    onPairDone():void{
      if(this.data.busy||!this.data.pairCanDone)return;
      this.setPanelData({subView:'home',codeInput:'',codeCells:buildCodeCells(''),codeReady:false,codeFocus:false});
      getModalRuntime(this).pairCelebrated=false;
      syncService.acknowledgePairOutcome();
    },

    async onPairRetry():Promise<void>{
      if(this.data.busy||!this.data.pairCanRetry)return;
      const rt=getModalRuntime(this),generation=++rt.pairFlowGeneration;
      this.resetActionFeedback();
      this.setData({busy:true,pairFlowActive:true});
      let failed = false;
      try{
        await syncService.syncNow();
      } catch {
        failed = true;
      } finally {
        if (generation === rt.pairFlowGeneration && this.data.visible) {
          this.setData({busy:false, pairFlowActive:false});
          const snapshot = syncService.getSnapshot();
          this.applySnapshot(snapshot);
          if (this.data.subView === 'result' && this.data.pairCanRetry &&
              (failed || snapshot.errorMessage || snapshot.errorCode)) {
            this.showActionFeedback('result', syncFailure(snapshot));
          }
        }
      }
    },

    // -------------------------------------------------------------- 已连接管理

    onSyncNow(): void {
      if (this.data.busy || !this.data.linked || this.data.manualFeedback === 'running') return;
      const rt = getModalRuntime(this);
      const generation = ++rt.manualGeneration;
      if (rt.feedbackTimer !== undefined) clearTimeout(rt.feedbackTimer);
      rt.feedbackTimer = undefined;
      this.setData({ manualFeedback: 'running', statusLabel: 'Checking…' });
      const visible = () => rt.manualGeneration === generation && this.data.visible &&
        this.data.subView === 'home' && this.data.hasLinkedPeers;
      void (async () => {
        let ok = false;
        try {
          const synced = await syncService.syncNow();
          if (synced) {
            // Refresh the device list independently of the learning-progress result.
            void syncService.refreshDevices().catch(() => []);
            ok = manualSyncSucceeded(synced, syncService.getSnapshot());
          }
        } catch {
          ok = false;
        }
        if (rt.manualGeneration !== generation) return;
        if (!visible()) {
          this.setData({ manualFeedback:'idle' });
          return;
        }
        const snapshot = syncService.getSnapshot();
        const statusLabel = manualSyncStatusLabel(projectSyncPresentation(snapshot,false).freshness, formatSyncTime(snapshot.lastSyncedAtMs));
        this.setData({ manualFeedback: ok ? 'success' : 'idle', statusLabel: ok ? statusLabel : syncFailure(snapshot) });
        if (ok) {
          rt.feedbackTimer = setTimeout(() => {
            if (visible()) this.setData({ manualFeedback:'idle' });
            rt.feedbackTimer = undefined;
          }, MOTION.feedbackSuccess + MOTION.feedbackHold);
        }
      })();
    },

    onDirectDeviceAction(event:WechatMiniprogram.TouchEvent):void{
      const id=String(event.currentTarget.dataset.id||'');
      const dev=this.data.devices.find(item=>item.deviceId===id);
      if(!dev||this.data.busy||!this.data.visible||this.data.subView!=='home'||!this.data.linked)return;
      this.resetActionFeedback();
      if(this.data.confirmRemovalId===id)void this.submitRemoveDevice(event);
      else if(dev.isCurrent)this.onLeaveGroup();
      else this.confirmRemoveDevice(dev.deviceId,dev.deviceName);
    },

    resetRowMotion():void{
      const rt=getModalRuntime(this);rt.rowGeneration++;
      if(rt.rowTimer!==undefined)clearTimeout(rt.rowTimer);
      rt.rowTimer=undefined;
      if(this.data.rowPositioning||Object.keys(this.data.rowTransforms).length)this.setData({rowPositioning:false,rowTransforms:{}});
    },

    animateDeviceRows(patch:Record<string,unknown>,next?:DeviceViewModel[]):void{
      const nextDevices=next??this.data.devices;
      const rt=getModalRuntime(this),generation=++rt.rowGeneration;
      if(rt.rowTimer!==undefined)clearTimeout(rt.rowTimer);
      const before=this.data.devices.map(d=>d.deviceId);
      this.createSelectorQuery().selectAll('.sync-device-row').boundingClientRect(raw=>{
        if(generation!==rt.rowGeneration)return;
        const old=Array.isArray(raw)?raw:[];
        this.setData({...patch,rowPositioning:true,rowTransforms:{}},()=>{
          if(generation!==rt.rowGeneration)return;
          this.createSelectorQuery().selectAll('.sync-device-row').boundingClientRect(nextRaw=>{
            if(generation!==rt.rowGeneration)return;
            const after=Array.isArray(nextRaw)?nextRaw:[];
            const transforms:Record<string,string>={};
            nextDevices.forEach((d,n)=>{
              const oldIndex=before.indexOf(d.deviceId),a=old[oldIndex],b=after[n];
              if(a&&b&&(a.top!==b.top||a.left!==b.left))transforms[d.deviceId]='translate('+(a.left-b.left)+'px,'+(a.top-b.top)+'px)';
            });
            this.setData({rowTransforms:transforms},()=>{
              if(generation!==rt.rowGeneration)return;
              rt.rowTimer=setTimeout(()=>{
                if(generation===rt.rowGeneration)this.setData({rowPositioning:false,rowTransforms:{}});
                rt.rowTimer=undefined;
              },20);
            });
          }).exec();
        });
      }).exec();
    },

    confirmRemoveDevice(deviceId:string, _deviceName:string): void {
      if(!deviceId||this.data.busy||!this.data.devices.some(d=>d.deviceId===deviceId&&!d.isCurrent))return;
      this.setData({confirmRemovalId:deviceId});
    },

    cancelRemoveDevice():void{
      if(this.data.busy)return;
      this.setData({confirmRemovalId:''});
    },

    async submitRemoveDevice(event:WechatMiniprogram.TouchEvent):Promise<void>{
      const id=String(event.currentTarget.dataset.id||'');
      const dev=this.data.devices.find(d=>d.deviceId===id);
      if(this.data.busy||id!==this.data.confirmRemovalId||!dev||
          !this.data.visible||this.data.subView!=='home'||!this.data.linked)return;
      const rt=getModalRuntime(this);
      const token={};
      rt.removalToken=token;
      this.resetRowMotion();
      this.setData({busy:true});
      const finish=(failed=false)=>{
        if(rt.removalToken!==token)return;
        const latest=syncService.getSnapshot();
        rt.removalToken=undefined;
        rt.removalTimer=undefined;
        if(!this.data.visible)return;
        // Replace the folded row and unlock the buttons in a single render.
        this.applySnapshot(latest,true);
        if(failed&&latest.linked){
          const label = latest.errorCode ? syncFailure(latest)
            : dev.isCurrent ? "Couldn't disconnect this device." : "Couldn't remove device.";
          if (this.data.hasLinkedPeers && this.data.devices.some(item => item.deviceId === id)) {
            this.showActionFeedback('device', label, id);
          } else {
            wx.showToast({title: label, icon: 'none', duration: 2400, mask: false});
          }
        }
      };
      let ok: boolean;
      try {
        if(dev.isCurrent){
          syncService.clearError();
          await syncService.leaveGroup();
          ok=true;
        }else{
          ok=await syncService.removeDevice(id);
        }
      }catch{
        finish(true);
        return;
      }
      if(rt.removalToken!==token)return;
      const snap=syncService.getSnapshot();
      const removed=dev.isCurrent ? !snap.linked : !snap.devices.some(device=>device.deviceId===id);
      if(!ok||!removed||dev.isCurrent||!snap.linked||this.data.subView!=='home'){
        finish(!ok||!removed);
        return;
      }
      this.setData({removingId:id},()=>{
        if(rt.removalToken===token)rt.removalTimer=setTimeout(()=>finish(),DEVICE_FOLD_MS);
      });
    },

    onLeaveGroup(): void {
      if (this.data.busy || !this.data.linked) return;
      const self=this.data.devices.find(d=>d.isCurrent);
      if(self)this.setData({confirmRemovalId:self.deviceId});
    },

    // -------------------------------------------------------------- 二维码绘制与倒计时

    scheduleDrawQr(payload: string): void {
      const rt = getModalRuntime(this);
      if (!this.data.qrReady||!payload||payload!==this.data.qrPayload||payload === rt.lastDrawnQrPayload) return;
      this.clearQrRetryTimer();
      wx.nextTick(() => {
        this.drawQrCanvas(payload, 0);
      });
    },

    markQrUnavailable(): void {
      this.resetCopyFeedback();
      this.clearCountdownTimer();
      this.clearQrRetryTimer();
      getModalRuntime(this).lastDrawnQrPayload = '';
      this.setData({qrReady:false, qrSettled:true, qrVerifiedCode:'', qrPayload:'', displayCode:''});
      this.showActionFeedback('qr', 'Unavailable');
    },

    drawQrCanvas(payload: string, attempt: number): void {
      if (!this.data.visible||this.data.subView!=='qr'||!this.data.qrReady||payload!==this.data.qrPayload) return;
      const rt = getModalRuntime(this);
      const generation=rt.qrGeneration;
      let qr;
      try {
        qr = generateQrMatrix(payload);
      } catch {
        this.markQrUnavailable();
        return;
      }
      const query = this.createSelectorQuery();
      query
        .select('#syncQrCanvas')
        .fields({ node: true, size: true })
        .exec((res) => {
          if(generation!==rt.qrGeneration||!this.data.qrReady||payload!==this.data.qrPayload)return;
          const target = res && res[0] ? res[0] : null;
          if (!target || !target.node) {
            if (attempt < 3) {
              rt.qrRetryTimer = setTimeout(() => {
                rt.qrRetryTimer = undefined;
                this.drawQrCanvas(payload, attempt + 1);
              }, 60);
            } else this.markQrUnavailable();
            return;
          }

          const canvas = target.node as WechatMiniprogram.Canvas;
          const ctx = canvas.getContext('2d');
          if (!ctx) { this.markQrUnavailable(); return; }

          const width = target.width || this.data.qrSizePx;
          const height = target.height || this.data.qrSizePx;
          let dpr = 2;
          try {
            dpr = wx.getWindowInfo().pixelRatio || 2;
          } catch {
            dpr = 2;
          }

          canvas.width = Math.round(width * dpr);
          canvas.height = Math.round(height * dpr);
          ctx.scale(dpr, dpr);

          ctx.fillStyle = '#FAF8F5';
          ctx.fillRect(0, 0, width, height);

          const quietModules = 3;
          const totalModules = qr.size + quietModules * 2;
          const cell = Math.floor(Math.min(width, height) / totalModules);
          const gridSize = cell * qr.size;
          const offsetX = Math.floor((width - gridSize) / 2);
          const offsetY = Math.floor((height - gridSize) / 2);

          ctx.fillStyle = '#141413';
          for (let r = 0; r < qr.size; r += 1) {
            for (let c = 0; c < qr.size; c += 1) {
              if (qr.modules[r][c]) {
                ctx.fillRect(offsetX + c * cell, offsetY + r * cell, cell, cell);
              }
            }
          }

          rt.lastDrawnQrPayload = payload;
        });
    },

    startCountdownTimer():void {
      const rt=getModalRuntime(this);
      if(rt.countdownTimer!==undefined)return;
      rt.countdownTimer=setInterval(()=>{
        const snap=syncService.getSnapshot(),remaining=snap.pairingRemainingMs??0;
        if(!projectSyncPresentation(snap,false).actionableTicket){
          this.resetCopyFeedback();
          rt.lastDrawnQrPayload='';
          this.setData({countdownText:formatCountdown(remaining),ticketExpired:remaining<=0||snap.ticketStatus==='expired',qrReady:false,displayCode:'',qrPayload:''});
          this.clearCountdownTimer();
        }else this.setData({countdownText:formatCountdown(remaining)});
      },1000);
    },

    clearCountdownTimer(): void {
      const rt = getModalRuntime(this);
      if (rt.countdownTimer) {
        clearInterval(rt.countdownTimer);
        rt.countdownTimer = undefined;
      }
    },

    clearQrRetryTimer(): void {
      const rt = getModalRuntime(this);
      if (rt.qrRetryTimer) {
        clearTimeout(rt.qrRetryTimer);
        rt.qrRetryTimer = undefined;
      }
    },
  },
});

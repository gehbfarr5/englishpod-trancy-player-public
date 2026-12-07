import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../services/sync/sync_engine.dart';
import '../../services/sync/sync_models.dart';
import '../../services/sync/sync_platform.dart';
import '../../services/sync/sync_presentation.dart';
import '../motion/inline_action_feedback.dart';
import '../motion/inline_copy_feedback.dart';
import '../motion/device_disclosure.dart';
import '../motion/pairing_surface_morph.dart';
import '../motion/device_row_motion.dart';
import '../motion/progress_capsule_morph.dart';
import '../motion/motion_tokens.dart';
import 'package:flutter/physics.dart';
import 'sync_qr_code.dart';
import 'sync_showcase.dart';
import 'sync_theme.dart';

typedef QrScannerCallback = Future<String?> Function(BuildContext context);

enum _ModalViewMode { home, showCode, enterCode, result }

Future<void> showProgressSyncModal({
  required BuildContext context,
  required SyncEngine engine,
  required SyncPaletteTokens tokens,
  required int completedCount,
  required int totalCount,
  QrScannerCallback? onScanQr,
  ProgressCapsuleOrigin? origin,
}) async {
  final isMobileSheet=!syncIsWeb&&engine.platform!='web';
  final reduced=MediaQuery.disableAnimationsOf(context);
  final desktop=!isMobileSheet&&MediaQuery.sizeOf(context).width>=600;
  final navigator=Navigator.of(context,rootNavigator:true);
  // RawDialogRoute is the route used by showGeneralDialog. Waiting for completed
  // restores the original capsule only after the reverse paint has finished.
  final route=RawDialogRoute<void>(
    barrierDismissible:true,barrierLabel:'Close progress sync modal',barrierColor:tokens.scrimColor,
    transitionDuration:Duration(milliseconds:reduced||origin==null?150:desktop?365:550),
    pageBuilder:(dialogCtx,animation,_)=>_ProgressSyncDialog(
      engine:engine,tokens:tokens,completedCount:completedCount,totalCount:totalCount,
      isMobileSheet:isMobileSheet,onScanQr:onScanQr,origin:reduced?null:origin,routeAnimation:animation),
    transitionBuilder:(ctx,animation,_,child)=>reduced||origin==null
        ?FadeTransition(opacity:animation,child:child):child,
  );
  await navigator.push(route);
  await route.completed;
}

class _ProgressSyncDialog extends StatefulWidget {
  final SyncEngine engine;
  final SyncPaletteTokens tokens;
  final int completedCount;
  final int totalCount;
  final bool isMobileSheet;
  final QrScannerCallback? onScanQr;
  final ProgressCapsuleOrigin? origin;
  final Animation<double> routeAnimation;

  const _ProgressSyncDialog({
    required this.engine,
    required this.tokens,
    required this.completedCount,
    required this.totalCount,
    required this.isMobileSheet,
    this.onScanQr,this.origin,required this.routeAnimation,
  });

  @override
  State<_ProgressSyncDialog> createState() => _ProgressSyncDialogState();
}

class _ProgressSyncDialogState extends State<_ProgressSyncDialog> with SingleTickerProviderStateMixin {
  _ModalViewMode _mode = _ModalViewMode.home;
  bool _busy = false;
  bool _ticketExpired = false;
  String? _localError;
  String? _bannerNotice;
  final TextEditingController _codeInputController = TextEditingController();
  final FocusNode _codeFocusNode = FocusNode();
  final _inputMorphKey = GlobalKey<PairingSurfaceMorphState>();
  final _qrMorphKey = GlobalKey<PairingSurfaceMorphState>();
  bool _qrSettled = false;
  bool _qrRequestActive = false;
  bool _pairFlowActive=false;
  int _pairFlowEpoch=0;
  String? _qrVerifiedCode;
  String? _confirmRemovalId;
  int _deviceRowRevision=0;
  final _deviceRowKeys=<String,GlobalKey<DeviceRowMotionState>>{};
  List<String> _renderedDeviceIds=const [];
  int _pasteEpoch=0;
  final ValueNotifier<double> _dragOffset = ValueNotifier<double>(0.0);
  final _progressLabelKey=GlobalKey(),_progressDotKey=GlobalKey();
  late final AnimationController _dragSpring=AnimationController.unbounded(vsync:this)..addListener(()=>_dragOffset.value=_dragSpring.value.clamp(0.0,420.0).toDouble());
  bool get _canMorph=>widget.origin!=null&&widget.origin!.viewport==MediaQuery.sizeOf(context)&&!MediaQuery.disableAnimationsOf(context);
  TextStyle get _progressStyle=>TextStyle(color:widget.tokens.textSecondary,fontSize:12,fontWeight:FontWeight.w700,fontFeatures:const [FontFeature.tabularFigures()]);
  Widget _sharedProgressLabel()=>AnimatedBuilder(animation:widget.routeAnimation,builder:(ctx,_)=>Opacity(
    opacity:_canMorph&&widget.routeAnimation.value<1?0:1,
    child:Text('${widget.completedCount} / ${widget.totalCount} Done',key:_progressLabelKey,maxLines:1,overflow:TextOverflow.ellipsis,style:_progressStyle)));
  Widget _sharedStatusDot(Color color)=>AnimatedBuilder(animation:widget.routeAnimation,builder:(ctx,_)=>Opacity(
    opacity:_canMorph&&widget.origin?.dot!=null&&widget.routeAnimation.value<1?0:1,
    child:Container(key:_progressDotKey,width:6,height:6,decoration:BoxDecoration(shape:BoxShape.circle,color:color))));

  bool get _canScan =>
      !syncIsWeb &&
      widget.engine.platform != 'web' &&
      widget.onScanQr != null;

  @override
  void initState() {
    super.initState();
    if(widget.engine.pairOutcome==SyncPairOutcome.unknownOutcome)_mode=_ModalViewMode.result;
    widget.engine.addListener(_onEngineChanged);
    if (widget.engine.isLinked && widget.engine.isConfigured) {
      unawaited(widget.engine.refreshDevices().catchError((_) {}));
    }
  }

  @override
  void dispose() {
    _pairFlowEpoch++;
    widget.engine.removeListener(_onEngineChanged);
    _codeInputController.dispose();
    _codeFocusNode.dispose();
    _dragSpring.dispose();
    _dragOffset.dispose();
    super.dispose();
  }

  void _onEngineChanged() {
    if (!mounted) return;
    final ids=widget.engine.devices.map((d)=>d.deviceId).toList();
    if(_mode==_ModalViewMode.home&&!listEquals(ids,_renderedDeviceIds)) {
      _captureDeviceRows();
      if(!ids.contains(_confirmRemovalId))_confirmRemovalId=null;
      _deviceRowKeys.removeWhere((id,key)=>!ids.contains(id));
    }
    final st = widget.engine.lastPairingStatus;
    if (_mode == _ModalViewMode.showCode && st?.status == 'consumed') {
      setState(() {
        _mode = _ModalViewMode.result;
        _ticketExpired=false;
        _qrVerifiedCode=null;
        _bannerNotice=null;
      });
      return;
    }
    if(_mode==_ModalViewMode.showCode&&widget.engine.pairOutcome==SyncPairOutcome.unknownOutcome){
      setState(()=>_mode=_ModalViewMode.result);return;
    }
    if (_mode == _ModalViewMode.showCode && st?.status == 'expired') {
      if (!_ticketExpired) {
        setState(() => _ticketExpired = true);
      }
      return;
    }
    setState(() {});
  }

  Future<void> _handleGenerateCode() async {
    if (_busy || _qrRequestActive) return;
    final regenerate = _mode == _ModalViewMode.showCode && _ticketExpired;
    final opening = _mode != _ModalViewMode.showCode;
    if (opening) _qrMorphKey.currentState?.capture();
    setState(() {
      _qrRequestActive = true;
      _qrVerifiedCode = null;
      _qrSettled = !opening || MediaQuery.disableAnimationsOf(context);
      _mode = _ModalViewMode.showCode;
      _busy = true;
      _ticketExpired = false;
      _localError = null;
      _bannerNotice = null;
    });
    try {
      final generated = await widget.engine.generatePairingCode(regenerate: regenerate);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _qrRequestActive = false;
        _qrVerifiedCode = _mode == _ModalViewMode.showCode ? generated.code : null;
        _ticketExpired = widget.engine.pairingRemainingMs <= 0;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _qrRequestActive = false;
        if (_mode == _ModalViewMode.showCode) {
          _ticketExpired = widget.engine.pairingRemainingMs <= 0;
          _localError = widget.engine.errorMessage ?? e.toString();
        }
      });
    }
  }

  Future<void> _handleScanQr() async {
    final scanner = widget.onScanQr;
    if (scanner == null) {
      _enterManualCodeMode();
      return;
    }
    setState(() {
      _localError = null;
      _bannerNotice = null;
    });
    final scanned = await scanner(context);
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    await _submitPairingInput(scanned);
  }

  void _enterManualCodeMode() {
    if(_busy||_mode==_ModalViewMode.enterCode)return;
    _inputMorphKey.currentState?.capture();
    _pasteEpoch++;
    _codeInputController.clear();
    setState(() {
      _localError = null;
      _bannerNotice = null;
      _mode = _ModalViewMode.enterCode;
    });
  }

  void _focusPairingInput(){
    if(mounted&&_mode==_ModalViewMode.enterCode&&!_busy)_codeFocusNode.requestFocus();
  }

  Widget _inputSurface(Widget child,{required bool target}){
    final t=widget.tokens;
    return PairingSurfaceMorph(key:_inputMorphKey,stage:target?'input':'entry',child:child,
      surface:t.surfaceInset,border:t.border,
      desktop:!widget.isMobileSheet&&MediaQuery.sizeOf(context).width>=600,
      onSettled:target?_focusPairingInput:null,
    );
  }

  Future<void> _pastePairingCode()async{
    if(_busy||_mode!=_ModalViewMode.enterCode)return;
    final epoch=++_pasteEpoch;
    String? raw;
    try{raw=(await Clipboard.getData(Clipboard.kTextPlain))?.text;}catch(_){}
    if(!mounted||epoch!=_pasteEpoch||_mode!=_ModalViewMode.enterCode||_busy)return;
    final code=raw==null?null:normalizePairingCode(raw);
    if(code==null){setState(()=>_localError='No valid pairing code on clipboard.');return;}
    _onCodeInputChanged(formatDisplayPairingCode(code));
    setState(()=>_localError=null);
  }

  PairFeedback get _feedback=>projectPairFeedback(widget.engine.pairOutcome,
    linked:widget.engine.isLinked,
    verified:widget.engine.remoteChecked&&widget.engine.pendingCount==0&&widget.engine.status==SyncStatus.synced,
    active:_pairFlowActive||widget.engine.pairCommandActive||widget.engine.manualSyncActive,
    revoked:widget.engine.status==SyncStatus.revoked);

  Future<bool> _confirmMerge() async{
    if(!mounted)return false;
    return await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Merge devices?'),
      content:const Text("All connected devices will share their learning progress. This can't be undone automatically."),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
        TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Merge')),
      ],
    ))??false;
  }

  Future<void> _submitPairingInput(String raw) async {
    if(_busy)return;
    final previous=_mode;
    final epoch=++_pairFlowEpoch;
    _pasteEpoch++;
    _codeFocusNode.unfocus();
    setState((){
      _busy=true;_pairFlowActive=true;_mode=_ModalViewMode.result;
      _localError=null;_bannerNotice=null;
    });
    try{
      await widget.engine.claimPairingCode(raw,confirmMerge:_confirmMerge);
      if(!mounted||epoch!=_pairFlowEpoch)return;
      setState((){_busy=false;_pairFlowActive=false;_codeInputController.clear();});
      if(_feedback==PairFeedback.none)setState(()=>_mode=previous);
    }catch(_){
      if(!mounted||epoch!=_pairFlowEpoch)return;
      setState((){
        _busy=false;_pairFlowActive=false;
        if(_feedback==PairFeedback.none)_mode=previous;
        _localError=widget.engine.errorMessage;
      });
    }
  }

  void _finishPairResult(){
    final phase=_feedback;
    if(_busy||phase==PairFeedback.connecting||phase==PairFeedback.syncing||phase==PairFeedback.unknown)return;
    setState((){_mode=_ModalViewMode.home;_localError=null;_bannerNotice=null;_codeInputController.clear();});
    widget.engine.acknowledgePairOutcome();
  }

  Future<void> _retryPairResult()async{
    if(_busy)return;
    final recover=_feedback==PairFeedback.unknown;
    final epoch=++_pairFlowEpoch;
    setState((){_busy=true;_pairFlowActive=true;_localError=null;});
    try{
      if(recover){
        await widget.engine.recoverPendingPairing();
        if(!mounted||epoch!=_pairFlowEpoch)return;
        if(widget.engine.pairOutcome==SyncPairOutcome.none){
          final ticket=widget.engine.activeTicket;
          final verified=widget.engine.ticketVerified&&widget.engine.pairingRemainingMs>0;
          setState((){
            if(ticket!=null&&verified){_mode=_ModalViewMode.showCode;_qrSettled=true;_ticketExpired=false;_qrVerifiedCode=ticket.code;}
            else{_mode=_ModalViewMode.home;}
          });
        }
      }else{
        await widget.engine.manualSyncNow();
      }
    }catch(_){
      if(mounted&&epoch==_pairFlowEpoch)setState(()=>_localError=widget.engine.errorMessage??'Try again.');
    }finally{
      if(mounted&&epoch==_pairFlowEpoch)setState((){_busy=false;_pairFlowActive=false;});
    }
  }

  Widget _buildPairResult(SyncPaletteTokens t){
    final phase=_feedback;
    final title=switch(phase){
      PairFeedback.completed=>"You're all set.",
      PairFeedback.alreadyConnected=>'Already connected.',
      PairFeedback.pending=>'Device connected.',
      PairFeedback.unknown=>'Connection not confirmed.',
      PairFeedback.disconnected=>'Device disconnected.',
      PairFeedback.syncing=>'Syncing your progress…',
      _=>'Connecting…',
    };
    final description=switch(phase){
      PairFeedback.completed=>'Your progress now syncs automatically.',
      PairFeedback.alreadyConnected=>'This device is already in your sync group.',
      PairFeedback.pending=>'Progress sync is pending. You can try again.',
      PairFeedback.unknown=>'Recover the original request before pairing again.',
      PairFeedback.disconnected=>'Your local progress is preserved.',
      PairFeedback.syncing=>'Your device is connected. Checking learning progress.',
      _=>'Checking the pairing request.',
    };
    final canDone=phase==PairFeedback.completed||phase==PairFeedback.alreadyConnected||phase==PairFeedback.pending||phase==PairFeedback.disconnected;
    final retry=phase==PairFeedback.pending||phase==PairFeedback.unknown;
    final devices=SyncPresentation.fromEngine(widget.engine,canScanQr:_canScan).devices;
    return Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Row(children:[
        Expanded(child:Text('Progress Sync',style:TextStyle(color:t.textPrimary,fontSize:16.5,fontWeight:FontWeight.w800))),
        _buildWebCloseButton(t),
      ]),
      const SizedBox(height:12),
      Center(child:PairCompletionMark(phase:phase,tokens:t)),
      const SizedBox(height:10),
      Semantics(liveRegion:true,child:Text(title,key:const ValueKey('sync_pair_result_title'),textAlign:TextAlign.center,
        style:TextStyle(fontSize:17,fontWeight:FontWeight.w800,color:t.textPrimary))),
      const SizedBox(height:4),
      Text(description,textAlign:TextAlign.center,style:TextStyle(fontSize:12,color:t.textSecondary)),
      if(widget.engine.isLinked&&phase!=PairFeedback.unknown&&phase!=PairFeedback.connecting&&devices.isNotEmpty)...[
        const SizedBox(height:12),
        for(final dev in devices.take(2))Padding(padding:const EdgeInsets.only(bottom:5),child:Row(children:[
          SyncPlatformMark(dev.platform,color:t.accent),const SizedBox(width:8),
          Expanded(child:Text(dev.deviceName,maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:t.textPrimary,fontSize:12))),
          if(dev.isCurrent)Text('This device',style:TextStyle(color:t.textMuted,fontSize:10)),
        ])),
        if(devices.length>2)Text('${devices.length} connected devices',textAlign:TextAlign.center,style:TextStyle(color:t.textSecondary,fontSize:11)),
      ],
      if(_localError!=null)...[const SizedBox(height:8),_buildBanners(t)],
      const SizedBox(height:12),
      if(retry)_PrimaryButton(key:const ValueKey('sync_pair_retry_btn'),label:'Try again',icon:Icons.refresh_rounded,
        tokens:t,loading:_busy,onPressed:_busy?null:_retryPairResult),
      if(canDone)_PrimaryButton(key:const ValueKey('sync_pair_done_btn'),label:'Done',icon:Icons.check_rounded,
        tokens:t,onPressed:_busy?null:_finishPairResult),
      if(!canDone)TextButton(onPressed:()=>Navigator.of(context).pop(),child:const Text('Close')),
    ]);
  }

  Future<bool> _handleSyncNow() async {
    if (_busy) return false;
    // Device-list refresh is best effort, not the success criterion for
    // learning-progress synchronization.
    final result = await widget.engine.manualSyncNow();
    if (result == ManualSyncResult.success) {
      unawaited(widget.engine.refreshDevices().catchError((_) {}));
      return widget.engine.isLinked && widget.engine.hasLinkedPeers &&
          widget.engine.status == SyncStatus.synced && widget.engine.remoteChecked &&
          widget.engine.pendingCount == 0;
    }
    return false;
  }

  Widget _deviceDisclosure(SyncDeviceSummary dev, SyncPaletteTokens t) {
    return DeviceDisclosure(
      key:dev.isCurrent?const ValueKey('sync_self_more_btn'):ValueKey('sync_revoke_${dev.deviceId}'),
      title:dev.deviceName,enabled:!_busy,
      desktop:!widget.isMobileSheet && MediaQuery.sizeOf(context).width>=600,
      surface:t.dialogBg,sourceSurface:t.cardFill,border:t.dialogBorder,text:t.textPrimary,muted:t.textSecondary,warning:t.warning,
      actions:dev.isCurrent?const [
        DisclosureAction('rename','Rename',ValueKey('sync_rename_self_btn')),
        DisclosureAction('leave','Disconnect',ValueKey('sync_leave_group_btn'),destructive:true),
      ]:[
        DisclosureAction('remove','Remove device',ValueKey('sync_peer_remove_action_${dev.deviceId}'),destructive:true),
      ],
      onSelected:(action) async {
        if(!mounted||_busy||!widget.engine.devices.any((d)=>d.deviceId==dev.deviceId&&d.isCurrent==dev.isCurrent))return;
        if(action=='rename')await _showRenameDialog();
        if(action=='leave')await _confirmAndLeave();
        if(action=='remove')await _confirmAndRevokePeer(dev);
      },
    );
  }

  void _captureDeviceRows(){
    for(final key in _deviceRowKeys.values){key.currentState?.capture();}
    _deviceRowRevision++;
  }

  Future<void> _confirmAndRevokePeer(SyncDeviceSummary dev) async {
    if(_busy||dev.isCurrent||!widget.engine.devices.any((d)=>d.deviceId==dev.deviceId&&!d.isCurrent))return;
    _captureDeviceRows();
    setState(()=>_confirmRemovalId=dev.deviceId);
  }

  void _cancelRemoval(){
    if(_busy)return;
    _captureDeviceRows();
    setState(()=>_confirmRemovalId=null);
  }

  Future<void> _submitRemoval(SyncDeviceSummary dev) async {
    if(_busy||_confirmRemovalId!=dev.deviceId||dev.isCurrent||
        !widget.engine.devices.any((d)=>d.deviceId==dev.deviceId&&!d.isCurrent))return;
    setState(()=>_busy=true);
    try{
      await widget.engine.revokeDevice(dev.deviceId);
      if(!mounted)return;
      final removed=widget.engine.isLinked&&!widget.engine.devices.any((d)=>d.deviceId==dev.deviceId);
      _captureDeviceRows();
      setState((){
        _busy=false;_confirmRemovalId=null;
        if(removed)_bannerNotice='Device removed.';
      });
    }catch(_){
      if(!mounted)return;
      setState(()=>_busy=false);
      setState(()=>_localError=widget.engine.errorMessage??"Couldn't remove device.");
    }
  }

  Widget _removalDetails(SyncDeviceSummary dev,SyncPaletteTokens t){
    return Padding(padding:const EdgeInsets.fromLTRB(12,0,12,10),child:Column(
      crossAxisAlignment:CrossAxisAlignment.stretch,mainAxisSize:MainAxisSize.min,children:[
        Text('Remove ${dev.deviceName}?',maxLines:2,overflow:TextOverflow.ellipsis,
          style:TextStyle(color:t.textPrimary,fontSize:13,fontWeight:FontWeight.w800)),
        const SizedBox(height:4),
        Text('Saved progress will stay on this device.',style:TextStyle(color:t.textSecondary,fontSize:12)),
        Align(alignment:Alignment.centerRight,child:Wrap(spacing:4,children:[
          TextButton(key:const ValueKey('sync_cancel_revoke_btn'),onPressed:_busy?null:_cancelRemoval,child:const Text('Cancel')),
          TextButton(key:const ValueKey('sync_confirm_revoke_btn'),onPressed:_busy?null:()=>_submitRemoval(dev),
            style:TextButton.styleFrom(foregroundColor:t.warning),child:Text(_busy?'Removing…':'Remove device')),
        ])),
      ],
    ));
  }

  Future<void> _confirmAndLeave() async {
    final t = widget.tokens;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.dialogBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: t.dialogBorder),
        ),
        title: Text(
          '退出同步组',
          style: TextStyle(
            color: t.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          '仅解除多端同步关系，本机已学进度不会丢失。确认退出？',
          style: TextStyle(color: t.textSecondary, fontSize: 13.5, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: t.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('确认退出', style: TextStyle(color: t.warning)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    await widget.engine.leaveGroup();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _mode = _ModalViewMode.home;
      _bannerNotice = widget.engine.statusMessage ?? '已退出同步组，本机进度完整保留';
    });
  }

  Future<void> _showRenameDialog() async {
    final t = widget.tokens;
    final ctrl = TextEditingController(text: widget.engine.deviceName);
    final updatedName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.dialogBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: t.dialogBorder),
        ),
        title: Text(
          '重命名本机',
          style: TextStyle(
            color: t.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: TextField(
          controller: ctrl,
          maxLength: 32,
          autofocus: true,
          style: TextStyle(color: t.textPrimary),
          decoration: InputDecoration(
            hintText: '例如：HUAWEI Pura X View',
            hintStyle: TextStyle(color: t.textMuted),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: t.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: t.accent),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('取消', style: TextStyle(color: t.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text('保存', style: TextStyle(color: t.accent)),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updatedName == null || updatedName.isEmpty || !mounted) return;
    await widget.engine.renameCurrentDevice(updatedName);
    if (!mounted) return;
    setState(() => _bannerNotice = '设备名称已更新为「$updatedName」');
  }

  void _onCodeInputChanged(String raw) {
    final filtered = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i].toUpperCase();
      if (kSyncPairingAlphabet.contains(ch)) {
        filtered.write(ch);
      }
      if (filtered.length >= 8) break;
    }
    final clean = filtered.toString();
    final formatted = clean.length > 4
        ? '${clean.substring(0, 4)}-${clean.substring(4)}'
        : clean;
    if (formatted != raw) {
      _codeInputController.value = TextEditingValue(
        text: formatted,
        selection: TextSelection.collapsed(offset: formatted.length),
      );
    }
    setState(() {});
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (!widget.isMobileSheet || (_busy&&!_pairFlowActive&&!_qrRequestActive)) return;
    _dragSpring.stop();
    final next = (_dragOffset.value + details.delta.dy).clamp(0.0, 420.0);
    _dragOffset.value = next;
  }

  void _handleDragEnd(DragEndDetails details) {
    if (!widget.isMobileSheet || (_busy&&!_pairFlowActive&&!_qrRequestActive)) return;
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dragOffset.value > 68.0 || velocity > 550.0) {
      Navigator.of(context).pop();
    } else {
      if(MediaQuery.disableAnimationsOf(context)){_dragOffset.value=0;return;}
      _dragSpring.animateWith(SpringSimulation(const SpringDescription(mass:1,stiffness:360,damping:34),_dragOffset.value,0,velocity));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final media = MediaQuery.of(context);
    final engine = widget.engine;
    final isMobile = widget.isMobileSheet;
    final bottomInset = media.viewInsets.bottom;
    final safeBottom = media.padding.bottom;

    final Widget body = switch (_mode) {
      _ModalViewMode.showCode => _buildShowCodeBody(t),
      _ModalViewMode.enterCode => _buildEnterCodeBody(t),
      _ModalViewMode.result => _buildPairResult(t),
      _ModalViewMode.home => engine.hasLinkedPeers
          ? _buildLinkedHomeBody(t)
          : _buildUnlinkedHomeBody(t),
    };

    final Widget rawSurface = RepaintBoundary(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: t.dialogBg,
            borderRadius: isMobile
                ? const BorderRadius.vertical(top: Radius.circular(24))
                : BorderRadius.circular(22),
            border: isMobile
                ? Border(top: BorderSide(color: t.dialogBorder))
                : Border.all(color: t.dialogBorder),
          ),
          padding: EdgeInsets.fromLTRB(
            18,
            isMobile ? 8 : 16,
            18,
            (isMobile ? (18 + safeBottom) : 18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isMobile)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 10),
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: t.textMuted,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ),
              body,
            ],
          ),
        ),
      ),
    );

    final Widget sheetSurface=_canMorph?ProgressCapsuleMorph(animation:widget.routeAnimation,origin:widget.origin!,
      labelKey:_progressLabelKey,dotKey:_progressDotKey,fill:t.dialogBg,sourceFill:t.surfaceInset,border:t.dialogBorder,
      targetRadius:isMobile?24:22,targetTextStyle:_progressStyle,child:rawSurface):rawSurface;

    if (isMobile) {
      return AnimatedPadding(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragUpdate: _handleDragUpdate,
              onVerticalDragEnd: _handleDragEnd,
              onVerticalDragCancel:(){if(MediaQuery.disableAnimationsOf(context)){_dragOffset.value=0;}else{_dragSpring.animateWith(SpringSimulation(const SpringDescription(mass:1,stiffness:360,damping:34),_dragOffset.value,0,0));}},
              child: ValueListenableBuilder<double>(
                valueListenable: _dragOffset,
                builder: (_, dy, child) => dy == 0.0
                    ? child!
                    : Transform.translate(offset: Offset(0, dy), child: child),
                child: sheetSurface,
              ),
            ),
          ),
        ),
      );
    }

    // Web / Tesla centered compact dialog (keeps top-right close button, zero heavy blur shadow)
    return AnimatedPadding(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottomInset),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: sheetSurface,
        ),
      ),
    );
  }

  Widget _buildWebCloseButton(SyncPaletteTokens t) {
    if (widget.isMobileSheet) return const SizedBox.shrink();
    return InkWell(
      key: const ValueKey('sync_modal_close_btn'),
      onTap: () => Navigator.of(context).pop(),
      borderRadius: BorderRadius.circular(15),
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: t.surfaceInset,
          border: Border.all(color: t.border),
        ),
        child: Icon(Icons.close_rounded, size: 16, color: t.textSecondary),
      ),
    );
  }

  Widget _buildBanners(SyncPaletteTokens t) {
    final engine = widget.engine;
    final items = <Widget>[];
    if (_bannerNotice != null && _bannerNotice!.isNotEmpty) {
      items.add(
        _NoticeBanner(
          text: _bannerNotice!,
          bgColor: t.accentSoft,
          borderColor: t.accent,
          textColor: t.textPrimary,
          onDismiss: () => setState(() => _bannerNotice = null),
        ),
      );
    }
    if (_localError != null && _localError!.isNotEmpty) {
      items.add(
        _NoticeBanner(
          text: _localError!,
          bgColor: t.warning.withValues(alpha: 0.14),
          borderColor: t.warning,
          textColor: t.textPrimary,
          onDismiss: () => setState(() => _localError = null),
        ),
      );
    } else if (engine.status == SyncStatus.revoked &&
        engine.statusMessage != null) {
      items.add(
        _NoticeBanner(
          text: engine.statusMessage!,
          bgColor: t.warning.withValues(alpha: 0.14),
          borderColor: t.warning,
          textColor: t.textPrimary,
        ),
      );
    }
    if (!engine.isConfigured) {
      items.add(
        _NoticeBanner(
          text: '当前构建未配置同步服务端地址，暂以单机离线模式运行。',
          bgColor: t.surfaceInset,
          borderColor: t.border,
          textColor: t.textSecondary,
        ),
      );
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: items,
    );
  }

  Widget _buildSubViewHeader(SyncPaletteTokens t, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          InkWell(
            key: const ValueKey('sync_modal_back_btn'),
            onTap: _busy && !_qrRequestActive
                ? null
                : () {
                    if (_mode == _ModalViewMode.showCode) { _qrMorphKey.currentState?.capture(); _qrSettled = false; }
                    if(_mode==_ModalViewMode.enterCode){_inputMorphKey.currentState?.capture();_pasteEpoch++;_codeFocusNode.unfocus();}
                    setState(() {
                      _mode = _ModalViewMode.home;
                      _localError = null;
                    });
                  },
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: t.surfaceInset,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: t.border),
              ),
              child: Text(
                '‹ 返回',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: t.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: t.textPrimary,
              ),
            ),
          ),
          if (!widget.isMobileSheet) ...[
            const SizedBox(width: 8),
            _buildWebCloseButton(t),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // View 1: Unlinked Home (also shown when solo 1-device ticket had no peer!)
  // ---------------------------------------------------------------------------
  Widget _buildUnlinkedHomeBody(SyncPaletteTokens t) {
    final configured = widget.engine.isConfigured;
    final canScan = _canScan;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '多端进度同步',
                    style: TextStyle(
                      fontSize: 17.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: t.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(children:[Flexible(child:_sharedProgressLabel()),const SizedBox(width:6),Flexible(child:Text('· 未连接其他设备',maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:12,color:t.textSecondary)))]),
                ],
              ),
            ),
            if (!widget.isMobileSheet) ...[
              const SizedBox(width: 8),
              _buildWebCloseButton(t),
            ],
          ],
        ),
        const SizedBox(height: 14),
        _buildBanners(t),
        SyncShowcase(tokens:t,completedCount:widget.completedCount,totalCount:widget.totalCount),
        const SizedBox(height:12),
        Row(
          children: [
            Expanded(
              child: _inputEntryTile(canScan, _DirectionTile(
                key: ValueKey(
                  canScan ? 'sync_scan_qr_btn' : 'sync_enter_code_btn',
                ),
                tokens: t,
                isPrimary: true,
                icon: canScan
                    ? Icons.qr_code_scanner_rounded
                    : Icons.keyboard_alt_outlined,
                title: canScan ? '扫码连接' : '输入配对码',
                subtitle: canScan ? '扫描另一台设备二维码' : '输入对方 8 位配对码',
                onTap: configured && !_busy
                    ? (canScan ? _handleScanQr : _enterManualCodeMode)
                    : null,
              )),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _qrSurface(_DirectionTile(
                key: const ValueKey('sync_generate_code_btn'),
                tokens: t,
                isPrimary: false,
                loading: _busy,
                icon: Icons.qr_code_2_rounded,
                title: '展示二维码',
                subtitle: '让另一台设备扫我',
                onTap: configured && !_busy ? _handleGenerateCode : null,
              ), target: false),
            ),
          ],
        ),
        if (canScan) ...[
          const SizedBox(height: 10),
          _inputSurface(Material(
            color: t.surfaceInset,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: const ValueKey('sync_enter_code_btn'),
              onTap: configured && !_busy ? _enterManualCodeMode : null,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 13),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: t.border),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '手动输入 8 位配对码',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: t.textPrimary,
                      ),
                    ),
                    Text(
                      '›',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: t.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),target:false),
        ],
      ],
    );
  }

  Widget _inputEntryTile(bool canScan,Widget child)=>canScan?child:_inputSurface(child,target:false);

  // ---------------------------------------------------------------------------
  // View 2: Show QR & 8-Char Code (cached QR + isolated countdown)
  // ---------------------------------------------------------------------------
  Widget _qrSurface(Widget child,{required bool target}) {
    final t=widget.tokens;
    return PairingSurfaceMorph(key:_qrMorphKey,stage:target?'qr':'entry',
      surface:t.cardFill,border:t.border,desktop:!widget.isMobileSheet&&MediaQuery.sizeOf(context).width>=600,
      onSettled:target?(){
        if(mounted&&_mode==_ModalViewMode.showCode)setState(()=>_qrSettled=true);
      }:null,child:child);
  }

  Widget _buildShowCodeBody(SyncPaletteTokens t) {
    final ticket = widget.engine.activeTicket;
    final actionable = SyncPresentation.fromEngine(widget.engine,canScanQr:_canScan).actionableTicket;
    final valid = !_qrRequestActive && _qrSettled && !_ticketExpired && actionable != null &&
        ticket != null && ticket.code == _qrVerifiedCode;
    final expired = !_qrRequestActive && (_ticketExpired || (ticket!=null && widget.engine.pairingRemainingMs<=0));
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubViewHeader(t, '本机配对二维码'),
        _buildBanners(t),
        _qrSurface(Container(
          padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
          decoration: BoxDecoration(color:t.cardFill,borderRadius:BorderRadius.circular(18),border:Border.all(color:t.border)),
          child: Column(mainAxisSize:MainAxisSize.min,children:[
            if(valid)
              SyncQrCodeWidget(key:const ValueKey('sync_pairing_qr_widget'),payload:actionable.qrPayload,tokens:t,size:152)
            else
              SizedBox(width:152,height:152,child:Center(child:Text(expired?'Code expired':_qrRequestActive||!_qrSettled?'Preparing code…':'Code unavailable',
                textAlign:TextAlign.center,style:TextStyle(color:t.textSecondary,fontSize:12)))),
            const SizedBox(height:12),
            if(valid)
              Row(mainAxisAlignment:MainAxisAlignment.center,children:[
                Text(actionable.displayCode,key:const ValueKey('sync_display_pairing_code'),
                  style:TextStyle(fontSize:22,fontWeight:FontWeight.w900,letterSpacing:2.5,color:t.textPrimary,
                    fontFeatures:const [FontFeature.tabularFigures()])),
                const SizedBox(width:8),
                InlineCopyFeedback(key:const ValueKey('sync_copy_code_btn'),payload:ticket.code,enabled:true,
                  desktop:!widget.isMobileSheet&&MediaQuery.sizeOf(context).width>=600,
                  surface:t.surfaceInset,border:t.border,accent:t.accent,
                  onCopy:()async{
                    final current=SyncPresentation.fromEngine(widget.engine,canScanQr:_canScan).actionableTicket;
                    if(current==null||current.displayCode!=ticket.displayCode)return false;
                    await Clipboard.setData(ClipboardData(text:current.displayCode));
                    return mounted&&_mode==_ModalViewMode.showCode&&widget.engine.activeTicket?.code==ticket.code&&
                      widget.engine.ticketVerified&&widget.engine.pairingRemainingMs>0;
                  }),
              ])
            else const SizedBox(height:26),
            const SizedBox(height:6),
            if(ticket!=null&&!_qrRequestActive&&ticket.code==_qrVerifiedCode)
              _PairingCountdownText(key:ValueKey('countdown_${ticket.code}'),remainingMs:()=>widget.engine.pairingRemainingMs,
                forceExpired:expired,tokens:t,onExpired:(){
                  if(mounted&&_mode==_ModalViewMode.showCode&&!_ticketExpired)setState(()=>_ticketExpired=true);
                })
            else const SizedBox(height:14),
            if(!_qrRequestActive&&_qrSettled&&(!valid||expired))...[
              const SizedBox(height:12),
              _PrimaryButton(key:const ValueKey('sync_regenerate_code_btn'),label:expired?'Get a new code':'Try again',
                icon:Icons.refresh_rounded,tokens:t,loading:_busy,onPressed:_busy?null:_handleGenerateCode),
            ],
          ]),
        ),target:true),
        if(_canScan)...[
          const SizedBox(height:6),
          TextButton(key:const ValueKey('sync_qr_to_scan_btn'),onPressed:_busy?null:_handleScanQr,
            child:Text('改为扫另一台设备的二维码',style:TextStyle(fontSize:12.5,fontWeight:FontWeight.w600,color:t.textSecondary))),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // View 3: Enter 8-Char Code (segmented boxes inspired by WeChat Input)
  // ---------------------------------------------------------------------------
  Widget _buildEnterCodeBody(SyncPaletteTokens t) {
    final linked = widget.engine.hasLinkedPeers;
    final cleanCode = _codeInputController.text.replaceAll('-', '');
    final codeReady = cleanCode.length == 8;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSubViewHeader(t, linked ? '输入配对码关联设备' : '输入配对码连接'),
        _buildBanners(t),
        Text(
          linked
              ? '请输入另一台设备显示的 8 位配对码（将与当前组智能合并）'
              : '请输入另一台设备显示的 8 位配对码',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: t.textSecondary),
        ),
        const SizedBox(height: 12),
        _inputSurface(GestureDetector(
          onTap: () => _codeFocusNode.requestFocus(),
          child: Stack(
            alignment: Alignment.center,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < 8; i++) ...[
                      if (i == 4)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Text(
                            '-',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: t.textMuted,
                            ),
                          ),
                        ),
                      _CodeBoxCell(
                        tokens: t,
                        char: i < cleanCode.length ? cleanCode[i] : '',
                        isActive: i == cleanCode.length.clamp(0, 7),
                      ),
                      if (i != 3 && i != 7) const SizedBox(width: 5),
                    ],
                  ],
                ),
              ),
              Positioned.fill(
                child: Opacity(
                  opacity: 0.0,
                  child: TextField(
                    key: const ValueKey('sync_code_text_field'),
                    controller: _codeInputController,
                    focusNode: _codeFocusNode,
                    onChanged: _onCodeInputChanged,
                    onSubmitted: (_) {
                      if (!_busy && codeReady) {
                        unawaited(_submitPairingInput(_codeInputController.text));
                      }
                    },
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(border: InputBorder.none),
                  ),
                ),
              ),
            ],
          ),
        ),target:true),
        Align(alignment:Alignment.centerRight,child:TextButton(
          key:const ValueKey('sync_paste_code_btn'),onPressed:_busy?null:_pastePairingCode,
          child:Text('Paste',style:TextStyle(color:t.accent,fontSize:12,fontWeight:FontWeight.w600)),
        )),
        const SizedBox(height: 14),
        _PrimaryButton(
          key: const ValueKey('sync_submit_claim_btn'),
          label: linked ? '确认关联并合并进度' : '确认连接',
          icon: Icons.link_rounded,
          tokens: t,
          loading: _busy,
          enabled: !_busy && codeReady,
          onPressed: !_busy && codeReady
              ? () => _submitPairingInput(_codeInputController.text)
              : null,
        ),
        if (_canScan) ...[
          const SizedBox(height: 6),
          TextButton(
            key: const ValueKey('sync_scan_qr_btn'),
            onPressed: _busy ? null : _handleScanQr,
            child: Text(
              '改为打开相机扫码',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: t.textSecondary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // View 4: Linked Status & Device Management (inspired by WeChat Input 342.jpg)
  // ---------------------------------------------------------------------------
  Widget _buildLinkedHomeBody(SyncPaletteTokens t) {
    final engine = widget.engine;
    final devices = engine.devices;
    _renderedDeviceIds=devices.map((d)=>d.deviceId).toList();
    final lastSyncedLabel = _formatRelativeTime(engine.lastSyncedAtMs);
    final presentation = SyncPresentation.fromEngine(engine, canScanQr: _canScan);
    final freshness = presentation.freshness;
    final isWarn = freshness == SyncFreshness.pending || freshness == SyncFreshness.offline || freshness == SyncFreshness.error;
    final syncLabel = manualSyncStatusLabel(freshness,
      manualActive: presentation.manualSyncActive, lastSyncedLabel: _formatSyncTime(presentation.lastSuccessfulSyncAtMs));

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '多端进度同步',
                    style: TextStyle(
                      fontSize: 17.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: t.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  _sharedProgressLabel(),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      _sharedStatusDot(isWarn?t.warning:t.accent),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          syncLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            InlineActionFeedback(
              key: const ValueKey('sync_now_btn'),
              onAction: _handleSyncNow,
              running: presentation.manualSyncActive,
              successValid: freshness == SyncFreshness.upToDate,
              enabled: !_busy && !presentation.pairingBusy,
              desktop: !widget.isMobileSheet && MediaQuery.sizeOf(context).width >= 600,
              surface: t.surfaceInset, border: t.border,
              muted: t.textSecondary, accent: t.accent,
            ),
            if (!widget.isMobileSheet) ...[
              const SizedBox(width: 8),
              _buildWebCloseButton(t),
            ],
          ],
        ),
        const SizedBox(height: 12),
        _buildBanners(t),
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 7),
          child: Text(
            '我的设备 (${devices.length})',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: t.textSecondary,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: t.cardFill,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: t.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 204),
            child: SingleChildScrollView(
              physics: devices.length > 3 || _confirmRemovalId!=null
                  ? const ClampingScrollPhysics()
                  : const NeverScrollableScrollPhysics(),
              child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
                for(var idx=0;idx<devices.length;idx++) ...[
                  if(idx>0) Divider(height:1,thickness:1,color:t.border),
                  _buildDeviceRow(devices[idx],idx,devices.length,t,lastSyncedLabel),
                ],
              ]),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _inputEntryTile(_canScan,_PrimaryButton(
          key: ValueKey(
            _canScan ? 'sync_linked_scan_btn' : 'sync_linked_enter_code_btn',
          ),
          label: _canScan ? '扫码关联新设备' : '输入配对码关联设备',
          icon: _canScan
              ? Icons.qr_code_scanner_rounded
              : Icons.keyboard_alt_outlined,
          tokens: t,
          loading: _busy,
          onPressed: !_busy
              ? (_canScan ? _handleScanQr : _enterManualCodeMode)
              : null,
        )),
        if (_canScan) ...[
          const SizedBox(height: 4),
          _inputSurface(TextButton(
            key: const ValueKey('sync_linked_enter_code_btn'),
            onPressed: _busy ? null : _enterManualCodeMode,
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(34),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '或手动输入 8 位配对码',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: t.textSecondary,
              ),
            ),
          ),target:false),
        ],
      ],
    );
  }

  Widget _buildDeviceRow(SyncDeviceSummary dev,int index,int count,SyncPaletteTokens t,String lastSyncedLabel){
    final expanded=_confirmRemovalId==dev.deviceId&&!dev.isCurrent;
    return DeviceRowMotion(
      key:_deviceRowKeys.putIfAbsent(dev.deviceId,()=>GlobalKey<DeviceRowMotionState>()),
      revision:_deviceRowRevision,expanded:expanded,
      desktop:!widget.isMobileSheet&&MediaQuery.sizeOf(context).width>=600,
      child:Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: t.surfaceInset,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: dev.isCurrent
                                ? t.accent.withValues(alpha: 0.45)
                                : t.border,
                          ),
                        ),
                        child: Icon(
                          _platformIcon(dev.platform),
                          size: 17,
                          color: dev.isCurrent ? t.accent : t.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    dev.deviceName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: t.textPrimary,
                                    ),
                                  ),
                                ),
                                if (dev.isCurrent) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: t.accentSoft,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '本机',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: t.accent,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 1.5),
                            Text(
                              '${_platformLabel(dev.platform)} · ${dev.isCurrent ? lastSyncedLabel : _formatRelativeTime(dev.lastSeenAtMs)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: t.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (dev.isCurrent) ...[
                        const SizedBox(width: 6),
                        _qrSurface(InkWell(
                          key: const ValueKey('sync_add_device_btn'),
                          onTap: _busy ? null : _handleGenerateCode,
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            height: 28,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: t.accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '查看二维码',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: t.accentFg,
                              ),
                            ),
                          ),
                        ), target: false),
                        const SizedBox(width: 2),
                        _deviceDisclosure(dev,t),
                      ] else ...[
                        const SizedBox(width: 2),
                        _deviceDisclosure(dev,t),
                      ],
                    ],
                  ),
                ),
      details:expanded?_removalDetails(dev,t):null,
    );
  }

  static String _platformLabel(String p) => p == 'web' ? '网页端' : '移动设备';

  static IconData _platformIcon(String p) =>
      p == 'web' ? Icons.laptop_mac_rounded : Icons.smartphone_rounded;

  static String _formatSyncTime(int tsMs) {
    if (tsMs <= 0) return 'Never';
    final seconds = ((DateTime.now().millisecondsSinceEpoch - tsMs) / 1000).floor();
    if (seconds < 60) return 'Just now';
    if (seconds < 3600) return '${seconds ~/ 60}m ago';
    if (seconds < 86400) return '${seconds ~/ 3600}h ago';
    return '${seconds ~/ 86400}d ago';
  }

  static String _formatRelativeTime(int tsMs) {
    if (tsMs <= 0) return '尚未同步';
    final diffSec =
        ((DateTime.now().millisecondsSinceEpoch - tsMs) / 1000).floor();
    if (diffSec < 60) return '刚刚';
    if (diffSec < 3600) return '${diffSec ~/ 60} 分钟前';
    if (diffSec < 86400) return '${diffSec ~/ 3600} 小时前';
    return '${diffSec ~/ 86400} 天前';
  }
}

/// Isolated 1-second countdown widget so ticking NEVER rebuilds the modal or QR code.
class _PairingCountdownText extends StatefulWidget {
  final int Function() remainingMs;
  final bool forceExpired;
  final SyncPaletteTokens tokens;
  final VoidCallback onExpired;

  const _PairingCountdownText({
    super.key,
    required this.remainingMs,
    required this.forceExpired,
    required this.tokens,
    required this.onExpired,
  });

  @override
  State<_PairingCountdownText> createState() => _PairingCountdownTextState();
}

class _PairingCountdownTextState extends State<_PairingCountdownText> {
  Timer? _timer;
  late int _remainingSec;

  @override
  void initState() {
    super.initState();
    _remainingSec = _computeRemainingSec();
    if (!widget.forceExpired && _remainingSec > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final next = _computeRemainingSec();
        if (next != _remainingSec) {
          setState(() => _remainingSec = next);
        }
        if (next <= 0) {
          _timer?.cancel();
          widget.onExpired();
        }
      });
    }
  }

  int _computeRemainingSec() {
    final remMs = widget.remainingMs();
    if (remMs <= 0) return 0;
    return (remMs / 1000).ceil().clamp(0, 300);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expired = widget.forceExpired || _remainingSec <= 0;
    final mm = (_remainingSec ~/ 60).toString().padLeft(2, '0');
    final ss = (_remainingSec % 60).toString().padLeft(2, '0');
    return Text(
      expired ? '配对码已过期，请重新生成' : '5 分钟有效 · 剩余 $mm:$ss',
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: expired ? widget.tokens.warning : widget.tokens.textSecondary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

class _DirectionTile extends StatelessWidget {
  final SyncPaletteTokens tokens;
  final bool isPrimary;
  final bool loading;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const _DirectionTile({
    super.key,
    required this.tokens,
    required this.isPrimary,
    this.loading = false,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    return Material(
      color: isPrimary ? t.accentSoft : t.cardFill,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 16, 10, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isPrimary
                  ? t.accent.withValues(alpha: 0.55)
                  : t.border,
              width: 1.2,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isPrimary ? t.accent : t.surfaceInset,
                  borderRadius: BorderRadius.circular(13),
                  border: isPrimary ? null : Border.all(color: t.border),
                ),
                child: loading
                    ? Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: isPrimary ? t.accentFg : t.accent,
                          ),
                        ),
                      )
                    : Icon(
                        icon,
                        size: 21,
                        color: isPrimary ? t.accentFg : t.accent,
                      ),
              ),
              const SizedBox(height: 9),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: t.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  color: t.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CodeBoxCell extends StatelessWidget {
  final SyncPaletteTokens tokens;
  final String char;
  final bool isActive;

  const _CodeBoxCell({
    required this.tokens,
    required this.char,
    required this.isActive,
  });

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final filled = char.isNotEmpty;
    return Container(
      width: 34,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isActive ? t.accentSoft : t.cardFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isActive
              ? t.accent
              : (filled ? t.accent.withValues(alpha: 0.45) : t.border),
          width: isActive ? 1.5 : 1.2,
        ),
      ),
      child: Text(
        char,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w800,
          color: t.textPrimary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  final String text;
  final Color bgColor;
  final Color borderColor;
  final Color textColor;
  final VoidCallback? onDismiss;

  const _NoticeBanner({
    required this.text,
    required this.bgColor,
    required this.borderColor,
    required this.textColor,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: borderColor.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.35,
                color: textColor,
              ),
            ),
          ),
          if (onDismiss != null)
            InkWell(
              onTap: onDismiss,
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(
                  Icons.close_rounded,
                  size: 15,
                  color: textColor.withValues(alpha: 0.65),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SheetMenuOption extends StatelessWidget {
  final String label;
  final Color textColor;
  final Color bgColor;
  final VoidCallback onTap;

  const _SheetMenuOption({
    super.key,
    required this.label,
    required this.textColor,
    required this.bgColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 44,
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final SyncPaletteTokens tokens;
  final bool loading;
  final bool enabled;
  final VoidCallback? onPressed;

  const _PrimaryButton({
    super.key,
    required this.label,
    required this.icon,
    required this.tokens,
    this.loading = false,
    this.enabled = true,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final active = enabled && onPressed != null;
    return ElevatedButton.icon(
      onPressed: active ? onPressed : null,
      style: ElevatedButton.styleFrom(
        backgroundColor: tokens.accent,
        foregroundColor: tokens.accentFg,
        disabledBackgroundColor: tokens.accent.withValues(alpha: 0.35),
        disabledForegroundColor: tokens.accentFg.withValues(alpha: 0.65),
        minimumSize: const Size.fromHeight(44),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
      ),
      icon: loading
          ? SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: tokens.accentFg,
              ),
            )
          : Icon(icon, size: 18),
      label: Text(
        label,
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
      ),
    );
  }
}

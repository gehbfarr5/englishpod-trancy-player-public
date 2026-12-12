import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter, PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../../services/sync/pairing_clipboard.dart';

import '../../services/sync/sync_engine.dart';
import '../../services/sync/sync_models.dart';
import '../../services/sync/sync_platform.dart';
import '../../services/sync/sync_presentation.dart';
import '../motion/inline_copy_feedback.dart';
import '../motion/clipboard_morph_icon.dart';
import '../motion/device_row_motion.dart';
import '../motion/panel_reveal.dart';
import '../motion/page_side_by_side.dart';
import '../optical_capsule.dart';
import '../player_transport_icons.dart';
import 'sync_qr_code.dart';
import 'sync_code_keypad.dart';
import 'sync_code_sound.dart';
import 'sync_skeleton.dart';
import 'sync_showcase.dart';
import 'sync_theme.dart';

typedef QrScannerCallback = Future<String?> Function(BuildContext context);

class SyncQrScanException implements Exception {
  const SyncQrScanException(this.message);
  final String message;
}

enum _ModalViewMode { home, showCode, enterCode, result }

// A scrim tap closes the sheet even when system back is reserved for the
// pairing subview. Flutter's default barrier calls maybePop for both actions.
mixin _SyncBarrier<T> on ModalRoute<T> {
  @override
  Widget buildModalBarrier() {
    final color = barrierColor ?? Colors.transparent;
    return AnimatedModalBarrier(
      color: animation!.drive(ColorTween(
        begin: color.withValues(alpha: 0), end: color,
      ).chain(CurveTween(curve: barrierCurve))),
      dismissible: true,
      semanticsLabel: barrierLabel,
      barrierSemanticsDismissible: semanticsDismissible,
      onDismiss: () { if (isCurrent) navigator?.pop(); },
    );
  }
}

class _SyncPanelRoute extends EpPanelRoute<void> with _SyncBarrier<void> {
  _SyncPanelRoute({
    required super.pageBuilder,
    required super.reducedMotion,
    required super.barrierLabel,
    super.barrierColor,
  });
}

Future<void> showProgressSyncModal({
  required BuildContext context,
  required SyncEngine engine,
  required SyncPaletteTokens tokens,
  required int completedCount,
  required int totalCount,
  QrScannerCallback? onScanQr,
}) async {
  final isMobileSheet = !syncIsWeb && engine.platform != 'web';
  final navigator = Navigator.of(context, rootNavigator: true);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final route = _SyncPanelRoute(
    reducedMotion: MediaQuery.disableAnimationsOf(context),
    barrierLabel: 'Close progress sync modal',
    barrierColor: tokens.scrimColor,
    pageBuilder: (context, animation, secondaryAnimation) {
      final content = _ProgressSyncDialog(
        engine: engine,
        tokens: tokens,
        completedCount: completedCount,
        totalCount: totalCount,
        isMobileSheet: isMobileSheet,
        onScanQr: onScanQr,
      );
      return themes.wrap(isMobileSheet
          ? Align(
              alignment: Alignment.bottomCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: content,
              ),
            )
          : content);
    },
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

  const _ProgressSyncDialog({
    required this.engine,
    required this.tokens,
    required this.completedCount,
    required this.totalCount,
    required this.isMobileSheet,
    this.onScanQr,
  });

  @override
  State<_ProgressSyncDialog> createState() => _ProgressSyncDialogState();
}

class _ProgressSyncDialogState extends State<_ProgressSyncDialog> {
  _ModalViewMode _mode = _ModalViewMode.home;
  bool _busy = false;
  bool _ticketExpired = false;
  String? _localError;
  String? _transientNotice;
  Timer? _transientNoticeTimer;
  bool _codeInputInvalid = false;
  int _codeErrorRevision = 0;
  bool _dissolvingCode = false;
  Timer? _clearDissolveTimer;
  final _deviceScroll = ScrollController(keepScrollOffset: false);
  int? _scrollPointer;
  int? _sheetPointer;
  Offset? _sheetPointerStart;
  double _sheetDragOffset = 0;
  bool _sheetDragging = false;
  final TextEditingController _codeInputController = TextEditingController();
  final FocusNode _codeFocusNode = FocusNode();
  final _resultFocus=FocusNode(debugLabel:'Pairing result');
  final _entryFocus=FocusNode(debugLabel:'Pairing entry');
  final _qrEntryFocus=FocusNode(debugLabel:'Show pairing code');
  final _qrTitleFocus=FocusNode(debugLabel:'Pairing code');
  int _scanEpoch=0;
  bool _scanActive=false;
  void _focusAfterFrame(FocusNode node,_ModalViewMode mode){
    WidgetsBinding.instance.addPostFrameCallback((_){if(mounted&&_mode==mode&&node.context!=null)node.requestFocus();});
  }
  bool _qrSettled = false;
  bool _qrRequestActive = false;
  bool _pairFlowActive=false;
  bool _recoveringPair=false;
  bool _retryingSync=false;
  Completer<bool>? _mergeDecision;
  int _pairFlowEpoch=0;
  String? _qrVerifiedCode;
  SyncPairingTicket? _lastVisibleTicket;
  String? _confirmRemovalId;
  SyncDeviceSummary? _departingDevice;
  int _departingIndex=0;
  bool _departureStarted=false;
  int _pasteEpoch=0;
  final _pasteAnchor = GlobalKey();
  bool _nativePasteEnabled = false;
  bool _pasteConfirmed = false;
  Timer? _pasteFeedbackTimer;
  Timer? _pasteFillTimer;
  int _pageDirection = 1;
  TextStyle get _progressStyle => TextStyle(
        color: widget.tokens.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  Widget _sharedProgressLabel() => Text(
        '${widget.completedCount} / ${widget.totalCount} Done',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _progressStyle,
      );

  Widget _sharedStatusDot(Color color) => Container(
        width: 6,
        height: 6,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      );

  bool get _canScan =>
      !syncIsWeb &&
      widget.engine.platform != 'web' &&
      widget.onScanQr != null;

  @override
  void initState() {
    super.initState();
    if(widget.engine.pairOutcome==SyncPairOutcome.unknownOutcome)_mode=_ModalViewMode.result;
    widget.engine.addListener(_onEngineChanged);
    if (PairingClipboard.host != null) {
      WidgetsBinding.instance.addPostFrameCallback(_positionNativePaste);
    }
    if (widget.engine.isLinked && widget.engine.isConfigured) {
      unawaited(widget.engine.refreshDevices().catchError((_) {}));
    }
  }

  @override
  void dispose() {
    PairingClipboard.host?.hidePaste();
    _pairFlowEpoch++;
    final decision = _mergeDecision;
    _mergeDecision = null;
    if (decision != null && !decision.isCompleted) decision.complete(false);
    widget.engine.removeListener(_onEngineChanged);
    _deviceScroll.dispose();
    _codeInputController.dispose();
    _codeFocusNode.dispose();
    _resultFocus.dispose();
    _entryFocus.dispose();
    _qrEntryFocus.dispose();
    _qrTitleFocus.dispose();
    _pasteFeedbackTimer?.cancel();
    _pasteFillTimer?.cancel();
    _transientNoticeTimer?.cancel();
    _clearDissolveTimer?.cancel();
    _scanEpoch++;
    super.dispose();
  }

  void _onEngineChanged() {
    if (!mounted) return;
    if (_mode == _ModalViewMode.result && !_pairFlowActive && widget.engine.isLinked &&
        (_feedback == PairFeedback.completed || _feedback == PairFeedback.alreadyConnected || _feedback == PairFeedback.pending)) {
      setState(() { _mode = _ModalViewMode.home; _pageDirection = 1; });
      widget.engine.acknowledgePairOutcome();
      _focusAfterFrame(_entryFocus, _ModalViewMode.home);
      return;
    }
    if (_departureStarted && !widget.engine.isLinked) {
      _finishRemoval();
      return;
    }
    final confirming = _confirmRemovalId;
    if (!_busy && confirming != null &&
        !widget.engine.devices.any((device) => device.deviceId == confirming)) {
      _confirmRemovalId = null;
    }
    final st = widget.engine.lastPairingStatus;
    if (_mode == _ModalViewMode.showCode && st?.status == 'consumed') {
      setState(() {
        _mode = _ModalViewMode.result;
        _ticketExpired=false;
        _qrVerifiedCode=null;
      });
      _focusAfterFrame(_resultFocus,_ModalViewMode.result);
      return;
    }
    if(_mode==_ModalViewMode.showCode&&widget.engine.pairOutcome==SyncPairOutcome.unknownOutcome){
      setState(()=>_mode=_ModalViewMode.result);_focusAfterFrame(_resultFocus,_ModalViewMode.result);return;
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
    if (opening) widget.engine.prepareForNewPairing();
    setState(() {
      _qrRequestActive = true;
      _confirmRemovalId = null;
      if (opening) _lastVisibleTicket = null;
      _qrVerifiedCode = null;
      _qrSettled = true;
      if (opening) _pageDirection = 1;
      _mode = _ModalViewMode.showCode;
      _busy = true;
      _ticketExpired = false;
      _localError = null;
    });
    if (opening) _focusAfterFrame(_qrTitleFocus, _ModalViewMode.showCode);
    try {
      final generated = await widget.engine.generatePairingCode(regenerate: regenerate);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _qrRequestActive = false;
        _qrVerifiedCode = _mode == _ModalViewMode.showCode ? generated.code : null;
        if (_mode == _ModalViewMode.showCode) _lastVisibleTicket = generated;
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
    if(_busy||_scanActive)return;
    final scanner=widget.onScanQr;
    if(scanner==null){_enterManualCodeMode();return;}
    final epoch=++_scanEpoch,source=_mode;
    bool isCurrentScan() => mounted && epoch == _scanEpoch && _mode == source &&
        !_busy && ModalRoute.of(context)?.isCurrent == true;
    setState(() {
      _scanActive = true;
      _localError = null;
    });
    try{
      final scanned=await scanner(context);
      if (!isCurrentScan()) return;
      if(scanned==null||scanned.trim().isEmpty)return;
      final code = normalizePairingCode(scanned);
      if(code==null){_showScanFailure('Invalid pairing QR code');return;}
      _enterManualCodeMode();
      _codeInputController.text = code;
      await _submitPairingInput(code);
    } on SyncQrScanException catch (error) {
      if (isCurrentScan()) _showScanFailure(error.message);
    }catch(_){
      if (isCurrentScan()) _showScanFailure('Camera unavailable');
    }finally{
      // A cancellation otherwise has no frame to restore the native Paste slot.
      if (mounted && epoch == _scanEpoch) setState(() => _scanActive = false);
    }
  }

  void _showScanFailure(String message) {
    if (_mode != _ModalViewMode.enterCode) _enterManualCodeMode();
    _showTransientNotice(message);
  }

  void _enterManualCodeMode() {
    if(_busy||_mode==_ModalViewMode.enterCode)return;
    widget.engine.prepareForNewPairing();
    _scanEpoch++;_scanActive=false;
    _pasteEpoch++;
    _pasteFeedbackTimer?.cancel();
    _pasteFillTimer?.cancel();
    _codeInputController.clear();
    setState(() {
      _localError = null;
      _confirmRemovalId = null;
      _pasteConfirmed = false;
      _codeInputInvalid = false;
      _pageDirection = 1;
      _mode = _ModalViewMode.enterCode;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusPairingInput());
  }

  void _returnToSyncHome() {
    if (_mergeDecision != null) { _resolveMerge(false); return; }
    if (_busy && !_qrRequestActive) return;
    final wasQr = _mode == _ModalViewMode.showCode;
    _scanEpoch++;
    _scanActive = false;
    if (wasQr) _qrSettled = false;
    if (_mode == _ModalViewMode.enterCode) {
      _pasteEpoch++;
      _pasteFeedbackTimer?.cancel();
      _pasteFillTimer?.cancel();
      _codeFocusNode.unfocus();
    }
    _transientNoticeTimer?.cancel();
    setState(() {
      _mode = _ModalViewMode.home;
      _pageDirection = -1;
      _localError = null;
      _transientNotice = null;
    });
    _focusAfterFrame(wasQr ? _qrEntryFocus : _entryFocus, _ModalViewMode.home);
  }

  void _showTransientNotice(String message) {
    playSyncCodeSound('error');
    _transientNoticeTimer?.cancel();
    setState(() { _localError = null; _transientNotice = message; });
    _transientNoticeTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _transientNotice = null);
    });
  }

  void _onSheetPointerDown(PointerDownEvent event) {
    // A drag that started below the top belongs to the list all the way
    // through lift-off, even if that same gesture reaches the first row.
    if (_scrollPointer == event.pointer) {
      _scrollPointer = null;
      return;
    }
    if (_sheetPointer != null || event.kind == PointerDeviceKind.mouse) return;
    _sheetPointer = event.pointer;
    _sheetPointerStart = event.position;
  }

  void _onSheetPointerMove(PointerMoveEvent event) {
    if (event.pointer != _sheetPointer || _sheetPointerStart == null) return;
    final delta = event.position - _sheetPointerStart!;
    if (!_sheetDragging) {
      if (delta.dy > 10 && delta.dy > delta.dx.abs() * 1.2) {
        _sheetDragging = true;
      } else if (delta.dy < -10 || delta.dx.abs() > 18) {
        _sheetPointer = null;
        _sheetPointerStart = null;
        return;
      }
    }
    if (_sheetDragging) setState(() => _sheetDragOffset = math.max(0, delta.dy));
  }

  void _onSheetPointerEnd(PointerEvent event, {bool cancelled = false}) {
    if (event.pointer != _sheetPointer) return;
    final close = !cancelled && _sheetDragging && _sheetDragOffset > 68;
    _sheetPointer = null;
    _sheetPointerStart = null;
    if (close) {
      Navigator.of(context).pop();
    } else if (_sheetDragging || _sheetDragOffset != 0) {
      setState(() { _sheetDragging = false; _sheetDragOffset = 0; });
    }
  }

  void _focusPairingInput(){
    if(mounted&&_mode==_ModalViewMode.enterCode&&!_busy)_codeFocusNode.requestFocus();
  }

  Future<void> _pastePairingCode()async{
    if(_busy||_mode!=_ModalViewMode.enterCode)return;
    final epoch=++_pasteEpoch;
    _pasteFillTimer?.cancel();
    String? raw;
    try {
      raw = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      if (mounted && epoch == _pasteEpoch && _mode == _ModalViewMode.enterCode && !_busy) {
        _showTransientNotice('Clipboard unavailable.');
      }
      return;
    }
    if(!mounted||epoch!=_pasteEpoch||_mode!=_ModalViewMode.enterCode||_busy)return;
    _fillPaste(raw, epoch);
  }

  // Observe frames produced by scrolling and sheet motion without scheduling
  // extra frames. The system control must never float over a different page.
  void _positionNativePaste(Duration _) {
    if (!mounted) return;
    final bridge = PairingClipboard.host!;
    WidgetsBinding.instance.addPostFrameCallback(_positionNativePaste);
    final anchor = _pasteAnchor.currentContext;
    final box = anchor?.findRenderObject();
    final route = ModalRoute.of(context);
    if (_mode != _ModalViewMode.enterCode || !_nativePasteEnabled ||
        _busy || _sheetDragging || _scanActive || _pasteConfirmed ||
        route?.isCurrent != true || route?.animation?.isCompleted != true ||
        box is! RenderBox || !box.attached || !box.hasSize) {
      bridge.hidePaste();
      return;
    }
    final view = View.of(context);
    final screen = view.physicalSize / view.devicePixelRatio;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    Rect visible = Offset.zero & screen;
    final RenderObject? viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport is RenderBox && viewport.hasSize) {
      visible = visible.intersect(viewport.localToGlobal(Offset.zero) & viewport.size);
    }
    if (!rect.isFinite || rect.isEmpty || !visible.contains(rect.topLeft) ||
        !visible.contains(rect.bottomRight)) {
      bridge.hidePaste();
      return;
    }
    bridge.showPaste(Rect.fromLTWH(rect.left / screen.width, rect.top / screen.height,
        rect.width / screen.width, rect.height / screen.height), widget.tokens.isDark,
        _onNativePaste);
  }

  void _onNativePaste(String status, String payload) {
    if (!mounted || _mode != _ModalViewMode.enterCode || !_nativePasteEnabled ||
        _busy || _scanActive || ModalRoute.of(context)?.isCurrent != true) { return; }
    final epoch = ++_pasteEpoch;
    _pasteFillTimer?.cancel();
    if (status == 'pasted') {
      _fillPaste(payload, epoch);
    } else if (status == 'invalid') {
      setState(() { _codeInputInvalid = true; _codeErrorRevision++; });
      _showTransientNotice('Invalid pairing code');
    } else {
      _showTransientNotice(switch (status) {
        'empty' => 'Clipboard is empty',
        'denied' => 'Clipboard access denied',
        _ => 'Clipboard unavailable.',
      });
    }
  }

  void _fillPaste(String? raw, int epoch) {
    final code=raw==null?null:normalizePairingCode(raw);
    if(code==null){
      if(raw != null && raw.trim().isNotEmpty) {
        setState(() { _codeInputInvalid = true; _codeErrorRevision++; });
        _showTransientNotice('Invalid pairing code');
      } else {
        _showTransientNotice('Clipboard is empty');
      }
      return;
    }
    void fill(int count) {
      final partial = code.substring(0, count);
      final formatted = partial.length > 4 ? '${partial.substring(0, 4)}-${partial.substring(4)}' : partial;
      _codeInputController.value = TextEditingValue(
        text: formatted, selection: TextSelection.collapsed(offset: formatted.length));
      setState(() {});
    }
    _pasteFeedbackTimer?.cancel();
    _transientNoticeTimer?.cancel();
    setState(() { _localError=null; _transientNotice=null; _pasteConfirmed=true; _codeInputInvalid=false; });
    if (MediaQuery.disableAnimationsOf(context)) {
      fill(code.length);
      playSyncCodeSound('success');
    } else {
      fill(1);
      playSyncCodeSound('key');
      var count = 1;
      _pasteFillTimer = Timer.periodic(const Duration(milliseconds: 55), (timer) {
        if (!mounted || epoch != _pasteEpoch || _mode != _ModalViewMode.enterCode || _busy) {
          timer.cancel();
          return;
        }
        count++;
        fill(count);
        playSyncCodeSound('key', index: count - 1);
        if (count == code.length) timer.cancel();
      });
    }
    _pasteFeedbackTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted && _mode == _ModalViewMode.enterCode) {
        setState(() => _pasteConfirmed = false);
      }
    });
  }

  PairFeedback get _feedback=>projectPairFeedback(widget.engine.pairOutcome,
    linked:widget.engine.isLinked,
    verified:widget.engine.remoteChecked&&widget.engine.pendingCount==0&&widget.engine.status==SyncStatus.synced,
    active:_pairFlowActive||widget.engine.pairCommandActive||widget.engine.manualSyncActive,
    revoked:widget.engine.status==SyncStatus.revoked);

  Future<bool> _confirmMerge() async {
    if (!mounted || _mergeDecision != null) return false;
    final decision = Completer<bool>();
    setState(() => _mergeDecision = decision);
    return decision.future;
  }

  void _resolveMerge(bool confirmed) {
    final decision = _mergeDecision;
    if (decision == null || decision.isCompleted) return;
    setState(() => _mergeDecision = null);
    decision.complete(confirmed);
  }

  String _pairErrorLabel() => switch (widget.engine.errorCode) {
    'INVALID_CODE' || 'CODE_NOT_FOUND' => 'Invalid pairing code',
    'CODE_USED' => 'Code already used',
    'CODE_EXPIRED' => 'Pairing code expired',
    'PAIRING_UNAVAILABLE' => 'Pairing temporarily unavailable',
    'HTTP_404' => 'Sync request failed (404)',
    'NETWORK_ERROR' => 'No network connection',
    'RATE_LIMITED' => 'Too many tries. Try later',
    'GROUP_FULL' => 'Device limit reached',
    'SYNC_NOT_CONFIGURED' => 'Sync unavailable',
    'DEVICE_REVOKED' || 'UNAUTHORIZED' => 'Device disconnected',
    'PAIR_ATTEMPT_CHANGED' => 'Devices changed. Try again',
    _ => widget.engine.errorMessage ?? 'Sync request failed',
  };

  Future<void> _submitPairingInput(String raw, {bool keepOnEntry = true}) async {
    if(_busy)return;
    final previous=_mode;
    final inline=keepOnEntry&&previous==_ModalViewMode.enterCode;
    final epoch=++_pairFlowEpoch;
    _pasteEpoch++;
    _transientNoticeTimer?.cancel();
    _codeFocusNode.unfocus();
    setState((){
      _busy=true;_pairFlowActive=true;
      if(!inline)_mode=_ModalViewMode.result;
      _transientNotice = null;
      _codeInputInvalid = false;
      _localError=null;
    });
    if(!inline)_focusAfterFrame(_resultFocus,_ModalViewMode.result);
    try{
      await widget.engine.claimPairingCode(raw,confirmMerge:_confirmMerge);
      if(!mounted||epoch!=_pairFlowEpoch)return;
      var connected = false;
      setState(() {
        _busy=false;_pairFlowActive=false;
        final phase=_feedback;
        connected=widget.engine.isLinked && (phase==PairFeedback.completed ||
          phase==PairFeedback.alreadyConnected || phase==PairFeedback.pending);
        if(connected){
          _mode=_ModalViewMode.home;_pageDirection=1;
          _codeInputController.clear();
        }else if(inline){
          _mode=_ModalViewMode.enterCode;
        }else{
          _codeInputController.clear();
          _mode=phase==PairFeedback.none?previous:_ModalViewMode.result;
        }
      });
      if(connected){widget.engine.acknowledgePairOutcome();_focusAfterFrame(_entryFocus,_ModalViewMode.home);}
      if(_mode==_ModalViewMode.result)_focusAfterFrame(_resultFocus,_ModalViewMode.result);
    }catch(_){
      if(!mounted||epoch!=_pairFlowEpoch)return;
      final cancelled = widget.engine.errorCode == 'PAIR_CANCELLED';
      final invalidCode = previous == _ModalViewMode.enterCode &&
          const {'INVALID_CODE', 'CODE_NOT_FOUND', 'CODE_USED', 'CODE_EXPIRED'}.contains(widget.engine.errorCode);
      setState((){
        _busy=false;_pairFlowActive=false;
        _mode=inline?previous:(_feedback==PairFeedback.none?previous:_ModalViewMode.result);
        if (invalidCode && _feedback == PairFeedback.none) {
          _codeInputInvalid=true;
          _codeErrorRevision++;
          _localError=null;
        } else if (inline) {
          _localError=null;
        } else {
          _localError=widget.engine.errorMessage;
        }
      });
      if (inline && !cancelled && _feedback == PairFeedback.none) {
        _showTransientNotice(_pairErrorLabel());
        if (invalidCode) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _focusPairingInput());
        }
      }
      if(_mode==_ModalViewMode.result)_focusAfterFrame(_resultFocus,_ModalViewMode.result);
    }
  }

  void _finishPairResult(){
    final phase=_feedback;
    if(_busy||phase==PairFeedback.connecting||phase==PairFeedback.syncing||phase==PairFeedback.unknown)return;
    setState((){_mode=_ModalViewMode.home;_localError=null;_codeInputController.clear();});
    widget.engine.acknowledgePairOutcome();
    _focusAfterFrame(_entryFocus,_ModalViewMode.home);
  }

  Future<void> _retryPairResult()async{
    if(_busy)return;
    final recover=_feedback==PairFeedback.unknown;
    final epoch=++_pairFlowEpoch;
    setState((){_busy=true;_pairFlowActive=true;_recoveringPair=recover;_retryingSync=!recover;_localError=null;});
    try{
      if(recover){
        await widget.engine.recoverPendingPairing();
        if(!mounted||epoch!=_pairFlowEpoch)return;
        if(widget.engine.pairOutcome==SyncPairOutcome.none && _mode!=_ModalViewMode.enterCode){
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
      if(mounted&&epoch==_pairFlowEpoch){
        if (_mode==_ModalViewMode.enterCode) { _showTransientNotice(_pairErrorLabel()); }
        else { setState(()=>_localError=widget.engine.errorMessage??'Try again.'); }
      }
    }finally{
      if(mounted&&epoch==_pairFlowEpoch) {
        var connected=false;
        setState((){
          _busy=false;_pairFlowActive=false;_recoveringPair=false;_retryingSync=false;
          if (widget.engine.isLinked && (_feedback==PairFeedback.completed ||
              _feedback==PairFeedback.alreadyConnected || _feedback==PairFeedback.pending)) {
            connected=true;_mode=_ModalViewMode.home;_pageDirection=1;
            _codeInputController.clear();
          }
        });
        if(connected){widget.engine.acknowledgePairOutcome();_focusAfterFrame(_entryFocus,_ModalViewMode.home);}
      }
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
      Focus(focusNode:_resultFocus,child:Semantics(header:true,liveRegion:true,child:Text(title,key:const ValueKey('sync_pair_result_title'),textAlign:TextAlign.center,
        style:TextStyle(fontSize:17,fontWeight:FontWeight.w800,color:t.textPrimary)))),
      const SizedBox(height:4),
      Text(description,textAlign:TextAlign.center,style:TextStyle(fontSize:12,color:t.textSecondary)),
      if(widget.engine.isLinked&&phase!=PairFeedback.unknown&&phase!=PairFeedback.connecting&&devices.isNotEmpty)...[
        const SizedBox(height:12),
        for(final dev in devices.take(2))Padding(padding:const EdgeInsets.only(bottom:5),child:Row(children:[
          SyncPlatformMark(_markPlatform(dev),color:t.accent),const SizedBox(width:8),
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

  Widget _deviceAction(
    SyncDeviceSummary device,
    SyncPaletteTokens tokens, {
    required double lidProgress,
    required double highlight,
  }) {
    final current = device.isCurrent;
    final open = _confirmRemovalId == device.deviceId;
    final actionName = current
        ? 'Disconnect this device'
        : 'Remove ${device.deviceName}';
    final confirmName = current ? 'Confirm disconnect' : 'Confirm removal';
    final danger = tokens.isDark
        ? const Color(0xFFFF978A)
        : const Color(0xFFAB4235);
    final tint = danger.withValues(alpha: .16 * highlight);
    return IconButton(
      key: open
          ? const ValueKey('sync_confirm_revoke_btn')
          : current
          ? const ValueKey('sync_leave_group_btn')
          : ValueKey('sync_revoke_${device.deviceId}'),
      style: IconButton.styleFrom(
        minimumSize: const Size.square(44),
        fixedSize: const Size.square(44),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        hoverColor: Colors.transparent,
        highlightColor: Colors.transparent,
      ),
      icon: Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, color: tint),
        child: DeviceTrashIcon(
          lidProgress: lidProgress,
          color: Color.lerp(tokens.textSecondary, danger, highlight)!,
          semanticLabel: open ? confirmName : actionName,
        ),
      ),
      onPressed: _busy
          ? null
          : open
          ? () => _disconnectDevice(device)
          : () => setState(() => _confirmRemovalId = device.deviceId),
    );
  }

  Widget _deviceConfirmationDetails(
    SyncDeviceSummary device,
    SyncPaletteTokens tokens,
    bool open,
  ) {
    final question = device.isCurrent
        ? 'Disconnect this device?'
        : 'Remove ${device.deviceName}?';
    return Row(
      children: [
        Expanded(
          child: Text(
            question,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: tokens.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 6),
        TextButton(
          key: open ? const ValueKey('sync_cancel_revoke_btn') : null,
          onPressed: _busy || !open
              ? null
              : () => setState(() => _confirmRemovalId = null),
          style: TextButton.styleFrom(
            foregroundColor: tokens.textPrimary,
            disabledForegroundColor: tokens.textPrimary,
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
            shape: const StadiumBorder(),
            overlayColor: Colors.transparent,
          ),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              color: tokens.dialogBg,
              shape: const StadiumBorder(),
            ),
            child: const Text(
              'CANCEL',
              semanticsLabel: 'Cancel',
              style: TextStyle(
                fontSize: 11,
                letterSpacing: .48,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _disconnectDevice(SyncDeviceSummary device) async {
    final engine = widget.engine;
    if (_busy ||
        !engine.isLinked ||
        _confirmRemovalId != device.deviceId ||
        !engine.devices.any((item) => item.deviceId == device.deviceId)) {
      return;
    }
    final devices = SyncPresentation.fromEngine(
      engine,
      canScanQr: _canScan,
    ).devices;
    setState(() {
      _busy = true;
      _localError = null;
      if (!device.isCurrent) {
        _departingDevice = device;
        _departingIndex = devices.indexWhere(
          (peer) => peer.deviceId == device.deviceId,
        );
      }
    });
    try {
      if (device.isCurrent) {
        await engine.leaveGroup();
        _finishRemoval();
        return;
      }
      await engine.revokeDevice(device.deviceId);
      if (!mounted) return;
      final removed =
          engine.isLinked &&
          !engine.devices.any((peer) => peer.deviceId == device.deviceId);
      if (removed && !MediaQuery.disableAnimationsOf(context)) {
        setState(() => _departureStarted = true);
      } else {
        _finishRemoval();
      }
    } catch (_) {
      final failure = device.isCurrent
          ? "Couldn't disconnect this device."
          : "Couldn't remove device.";
      _finishRemoval(error: engine.errorMessage ?? failure);
    }
  }

  void _finishRemoval({String? error}) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _confirmRemovalId = null;
      _departingDevice = null;
      _departureStarted = false;
      _localError = error;
    });
  }

  void _onCodeInputChanged(String raw) {
    _pasteEpoch++;
    _pasteFillTimer?.cancel();
    final filtered = StringBuffer();
    var invalidCharacter = false;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i].toUpperCase();
      if (kSyncPairingAlphabet.contains(ch)) {
        filtered.write(ch);
      } else if (ch != '-' && ch.trim().isNotEmpty) {
        invalidCharacter = true;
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
    _transientNoticeTimer?.cancel();
    setState(() {
      _codeInputInvalid = invalidCharacter;
      if (invalidCharacter) _codeErrorRevision++;
      _transientNotice = null;
    });
    if (invalidCharacter) {
      _showTransientNotice('Invalid pairing code');
    } else {
      playSyncCodeSound('key', index: math.max(0, clean.length - 1));
    }
  }

  void _editPairingCode({String? character, bool delete = false}) {
    if (_busy) return;
    if (delete && _codeInputInvalid) { _clearInvalidCode(); return; }
    var raw = _codeInputController.text.replaceAll('-', '');
    if (delete) {
      if (raw.isEmpty) return;
      raw = raw.substring(0, raw.length - 1);
    } else if (character != null && raw.length < 8) {
      raw += character;
    } else {
      return;
    }
    _codeInputController.value = TextEditingValue(
      text: raw, selection: TextSelection.collapsed(offset: raw.length),
    );
    _onCodeInputChanged(raw);
  }

  void _clearInvalidCode() {
    if (_busy || !_codeInputInvalid) return;
    _pasteEpoch++;
    _pasteFillTimer?.cancel();
    _transientNoticeTimer?.cancel();
    _clearDissolveTimer?.cancel();
    setState(() {
      _dissolvingCode = !MediaQuery.disableAnimationsOf(context);
      _codeInputInvalid = false;
      _transientNotice = null;
      _codeInputController.clear();
    });
    _focusPairingInput();
    playSyncCodeSound('key');
    _clearDissolveTimer = Timer(const Duration(milliseconds: 420), () {
      if (mounted) setState(() => _dissolvingCode = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final media = MediaQuery.of(context);
    final engine = widget.engine;
    final isMobile = widget.isMobileSheet;
    final bottomInset = media.viewInsets.bottom;
    final safeBottom = media.padding.bottom;
    final reservedTop = isMobile ? math.max(94.0, media.padding.top + 12) : media.padding.top + 24;
    final availableHeight = media.size.height - bottomInset - reservedTop;
    final sheetHeight = math.min(620.0, math.max(0.0, availableHeight));

    final linkedHome = _mode == _ModalViewMode.home &&
        (engine.hasLinkedPeers || _departingDevice != null);
    final Widget body = switch (_mode) {
      _ModalViewMode.showCode => _buildShowCodeBody(t, sheetHeight),
      _ModalViewMode.enterCode => _buildEnterCodeBody(t),
      _ModalViewMode.result => _buildPairResult(t),
      _ModalViewMode.home => linkedHome
          ? _buildLinkedHomeBody(t)
          : _buildUnlinkedHomeBody(t),
    };

    final Widget surfaceContents = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isMobile)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 10),
            child: Center(
              child: Container(
                key: const ValueKey('sync_sheet_drag_handle'),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: t.border,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ),
        Flexible(
          child: ClipRect(
            child: LayoutBuilder(builder: (context, constraints) {
              return EpPageSideBySide(
                page: _mode,
                forward: _pageDirection > 0,
                reducedMotion: media.disableAnimations,
                child: linkedHome
                    ? body
                    : SingleChildScrollView(
                        physics: const ClampingScrollPhysics(),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: constraints.maxHeight),
                          child: body,
                        ),
                      ),
              );
            }),
          ),
        ),
      ],
    );
    final Widget rawSurface = Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('sync_modal_surface'),
          width: double.infinity,
          constraints: BoxConstraints(maxHeight: sheetHeight),
          decoration: BoxDecoration(
            color: isMobile ? t.mobileSheetBg : t.dialogBg,
            borderRadius: isMobile
                ? const BorderRadius.vertical(top: Radius.circular(24))
                : BorderRadius.circular(22),
            border: isMobile ? null : Border.all(color: t.dialogBorder),
          ),
          padding: EdgeInsets.fromLTRB(
            18,
            isMobile ? 8 : 16,
            18,
            (isMobile ? (18 + safeBottom) : 18),
          ),
          child: media.disableAnimations
              ? surfaceContents
              : AnimatedSize(
                  alignment: Alignment.topCenter,
                  duration: const Duration(milliseconds: 250),
                  curve: epRevealCurve,
                  child: surfaceContents,
                ),
        ),
    );

    final draggableSurface = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onSheetPointerDown,
      onPointerMove: _onSheetPointerMove,
      onPointerUp: (event) => _onSheetPointerEnd(event),
      onPointerCancel: (event) => _onSheetPointerEnd(event, cancelled: true),
      child: AnimatedContainer(
        duration: _sheetDragging || media.disableAnimations
            ? Duration.zero : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, _sheetDragOffset, 0),
        child: rawSurface,
      ),
    );
    final revealedSurface = EpPanelReveal(child: draggableSurface);
    // Web / Tesla retains its centered dialog and close button.
    final Widget modal = isMobile ? revealedSurface : AnimatedPadding(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + bottomInset),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: revealedSurface,
        ),
      ),
    );
    final pairingSubview = _mode == _ModalViewMode.showCode || _mode == _ModalViewMode.enterCode;
    return PopScope<void>(
      canPop: !pairingSubview,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && pairingSubview) _returnToSyncHome();
      },
      child: modal,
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
    }
    if (!engine.isConfigured) {
      items.add(
        _NoticeBanner(
          text: 'Sync is unavailable in this build. Progress stays on this device.',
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
            onTap: _busy && !_qrRequestActive && _mergeDecision == null
                ? null
                : _returnToSyncHome,
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: t.surfaceInset,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: t.border),
              ),
              child: OpticalCapsuleContent(
                height: 28,
                fontSize: 11.5,
                leading: Icon(Icons.chevron_left_rounded, size: 13.5, color: t.accent),
                leadingKind: OpticalCapsuleAdornment.icon,
                leadingSize: 13.5,
                label: OpticalCapsuleLabel('Back', style: TextStyle(
                  fontSize: 11.5, fontWeight: FontWeight.w700, color: t.textPrimary,
                )),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Focus(focusNode:_mode==_ModalViewMode.showCode?_qrTitleFocus:null,child:Semantics(header:true,child:Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: t.textPrimary,
              ),
            ))),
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

    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Progress Sync',
                    style: TextStyle(
                      fontSize: 17.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: t.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(children:[Flexible(child:_sharedProgressLabel()),const SizedBox(width:6),Flexible(child:Text('· Not connected',maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:12,color:t.textSecondary)))]),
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
        ]),
        SyncShowcase(tokens:t,completedCount:widget.completedCount,totalCount:widget.totalCount,currentPlatform:widget.engine.platform),
        _pairingActions(t,linked:false,enabled:configured&&!_busy),
      ],
    );
  }

  Widget _pairingActions(SyncPaletteTokens t,{required bool linked,required bool enabled}){
    return Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Focus(focusNode:_qrEntryFocus,onKeyEvent:(node,event){
        if(enabled&&event is KeyDownEvent&&(event.logicalKey==LogicalKeyboardKey.enter||event.logicalKey==LogicalKeyboardKey.space)){
          unawaited(_handleGenerateCode());return KeyEventResult.handled;
        }return KeyEventResult.ignored;
      },child:_PrimaryButton(key:ValueKey(linked?'sync_add_device_btn':'sync_generate_code_btn'),
        label:'Show pairing code',icon:Icons.qr_code_2_rounded,tokens:t,onPressed:enabled?_handleGenerateCode:null)),
      const SizedBox(height:4),
      TextButton(focusNode:_entryFocus,key:ValueKey(linked?'sync_linked_enter_code_btn':'sync_enter_code_btn'),
        onPressed:enabled?_enterManualCodeMode:null,
        style:TextButton.styleFrom(minimumSize:const Size.fromHeight(36),foregroundColor:t.accent),
        child:Text(_canScan?'Enter code or scan':'Enter pairing code',
          style:const TextStyle(fontSize:13,fontWeight:FontWeight.w700))),
    ]);
  }

  // ---------------------------------------------------------------------------
  // View 2: Show QR & 8-Char Code (cached QR + isolated countdown)
  // ---------------------------------------------------------------------------
  Widget _buildShowCodeBody(SyncPaletteTokens t, double sheetHeight) {
    final ticket = widget.engine.activeTicket;
    final actionable = SyncPresentation.fromEngine(widget.engine,canScanQr:_canScan).actionableTicket;
    final valid = !_qrRequestActive && _qrSettled && !_ticketExpired && actionable != null &&
        ticket != null && ticket.code == _qrVerifiedCode;
    final expired = !_qrRequestActive && (_ticketExpired || (ticket!=null && widget.engine.pairingRemainingMs<=0));
    final display = _qrSettled ? _lastVisibleTicket : null;
    final loading = _qrRequestActive || !_qrSettled;
    final qrSize = math.min(((sheetHeight - 250) * .59).clamp(144.0, 216.0),
        math.max(0.0, MediaQuery.sizeOf(context).width - 90));
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _buildSubViewHeader(t, 'Pairing code'),
        _buildBanners(t),
        ]),
        Container(
          key: const ValueKey('sync_qr_outer'),
          padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
          child: Column(mainAxisSize:MainAxisSize.min,children:[
            if (loading)
              SyncQrSkeleton(key:const ValueKey('sync_qr_skeleton'),size:qrSize,color:t.surfaceInset,isDark:t.isDark)
            else ...[
            SizedBox(width:qrSize,height:qrSize,child:Stack(alignment:Alignment.center,children:[
              if(display!=null)
                ExcludeSemantics(excluding:!valid,child:ColorFiltered(
                  key: const ValueKey('sync_qr_expiry_filter'),
                  colorFilter: valid ? const ColorFilter.mode(Colors.transparent, BlendMode.dst)
                    : const ColorFilter.matrix(<double>[
                      .2126, .7152, .0722, 0, 0,
                      .2126, .7152, .0722, 0, 0,
                      .2126, .7152, .0722, 0, 0,
                      0, 0, 0, .38, 0,
                    ]),
                  child:SyncQrCodeWidget(key:const ValueKey('sync_pairing_qr_widget'),payload:display.qrPayload,tokens:t,size:qrSize,active:valid)))
              else
                Container(width:qrSize,height:qrSize,decoration:BoxDecoration(color:t.surfaceInset,borderRadius:BorderRadius.circular(14))),
              if(!valid)
                FilledButton.icon(
                  key:const ValueKey('sync_regenerate_code_btn'),
                  onPressed:_busy?null:_handleGenerateCode,
                  style:FilledButton.styleFrom(backgroundColor:t.accent,foregroundColor:t.accentFg,
                    shape:const StadiumBorder(),
                    padding:const EdgeInsets.symmetric(horizontal:12),visualDensity:VisualDensity.compact),
                  icon:const Icon(Icons.refresh_rounded,size:17),
                  label:Text(expired?'Refresh':'Try again'),
                ),
            ])),
            const SizedBox(height:8),
            SizedBox(height:18,child:Center(child:
              display!=null&&!loading&&ticket?.code==display.code
                ? _PairingCountdownText(key:ValueKey('countdown_${display.code}'),remainingMs:()=>widget.engine.pairingRemainingMs,
                    forceExpired:expired,tokens:t,onExpired:(){
                      if(mounted&&_mode==_ModalViewMode.showCode&&!_ticketExpired)setState(()=>_ticketExpired=true);
                    })
                : Text('Code unavailable',style:TextStyle(color:t.textSecondary,fontSize:11.5)),
            )),
            const SizedBox(height:6),
            SizedBox(height:30,child:Center(child:display!=null
              ? Opacity(opacity:valid?1:.45,child:Text(display.displayCode,key:const ValueKey('sync_display_pairing_code'),
                  style:TextStyle(fontSize:22,fontWeight:FontWeight.w900,letterSpacing:2.5,color:t.textPrimary,
                    fontFeatures:const [FontFeature.tabularFigures()])))
              : Text('— — — —',style:TextStyle(color:t.textMuted,fontSize:18)))),
            ],
            const SizedBox(height:8),
            SizedBox(height:32,child:Center(child:InlineCopyFeedback(
              key:const ValueKey('sync_copy_code_btn'),payload:display?.code??'',enabled:valid,
              desktop:!widget.isMobileSheet&&MediaQuery.sizeOf(context).width>=600,
              surface:t.surfaceInset,border:t.border,accent:t.accent,accentForeground:t.accentFg,
              onCopy:()async{
                final current=SyncPresentation.fromEngine(widget.engine,canScanQr:_canScan).actionableTicket;
                if(display==null||current==null||current.displayCode!=display.displayCode)return false;
                await PairingClipboard.copy(current.displayCode);
                return mounted&&_mode==_ModalViewMode.showCode&&widget.engine.activeTicket?.code==display.code&&
                  widget.engine.ticketVerified&&widget.engine.pairingRemainingMs>0;
              },
            ))),
          ]),
        ),
        if(_canScan)
          TextButton(key:const ValueKey('sync_qr_to_scan_btn'),onPressed:_busy?null:_handleScanQr,
            style: TextButton.styleFrom(overlayColor: Colors.transparent, splashFactory: NoSplash.splashFactory),
            child:Text('Scan QR code',style:TextStyle(fontSize:12.5,height:1.2,fontWeight:FontWeight.w600,color:t.accent)))
        else const SizedBox(height: 38),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Older Harmony installations may have a cached Web identity. Resolve only
  // the current row from the host, never infer peer platforms from their names.
  String _markPlatform(SyncDeviceSummary device) {
    final current = device.isCurrent || (device.deviceId.isNotEmpty &&
        device.deviceId == widget.engine.deviceId);
    if (current && (isHarmonyHost ||
        syncPlatformIcon(widget.engine.platform) == 'harmonyos')) { return 'harmonyos'; }
    return device.platform;
  }

  // View 3: Enter 8-Char Code (segmented boxes inspired by WeChat Input)
  // ---------------------------------------------------------------------------
  Widget _buildEnterCodeBody(SyncPaletteTokens t) {
    final cleanCode = _codeInputController.text.replaceAll('-', '');
    final codeReady = cleanCode.length == 8;
    final confirming = _mergeDecision != null;
    final phase = _feedback;
    final recovery = phase == PairFeedback.unknown;
    final pending = phase == PairFeedback.pending;
    final disconnected = phase == PairFeedback.disconnected;
    final inputLocked = _busy || recovery || pending || disconnected;
    final nativePaste = PairingClipboard.host != null;
    _nativePasteEnabled = nativePaste && !inputLocked;

    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _buildSubViewHeader(t, 'Enter pairing code'),
        ]),
        Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 360),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          'Find it on your other device.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: t.textSecondary),
        ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: inputLocked ? null : _codeFocusNode.requestFocus,
          child: Stack(
            alignment: Alignment.center,
            children: [
              TweenAnimationBuilder<double>(
                key: ValueKey('sync_code_shake_$_codeErrorRevision'),
                tween: Tween(begin: 0, end: 1),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 280),
                builder: (context, value, child) {
                  final offset = _codeInputInvalid
                      ? math.sin(value * math.pi * 4) * 5 * (1 - value)
                      : 0.0;
                  return Transform.translate(
                    offset: Offset(offset, 0),
                    child: child,
                  );
                },
                child: _OtpProcessing(
                  active: _busy && !confirming,
                  builder: (context, progress) => FittedBox(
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
                            invalid: _codeInputInvalid,
                            processingOpacity: progress(i),
                            dissolving: _dissolvingCode,
                            slotIndex: i,
                          ),
                          if (i != 3 && i != 7) const SizedBox(width: 5),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: Opacity(
                  opacity: 0.0,
                  // Keep the real input available to browser accessibility and
                  // text input, while the segmented cells provide the visuals.
                  alwaysIncludeSemantics: true,
                  child: Focus(
                    onKeyEvent: (_, event) {
                      if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.backspace &&
                          _codeInputInvalid && !inputLocked) {
                        _clearInvalidCode();
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: TextField(
                    key: const ValueKey('sync_code_text_field'),
                    controller: _codeInputController,
                    focusNode: _codeFocusNode,
                    // Disable focus while pairing without changing the
                    // configuration of a closing browser text connection.
                    enabled: !inputLocked,
                    keyboardType: widget.isMobileSheet ? TextInputType.none : TextInputType.text,
                    onChanged: _onCodeInputChanged,
                    onSubmitted: (_) {
                      if (!inputLocked && codeReady) {
                        unawaited(_submitPairingInput(_codeInputController.text));
                      }
                    },
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(border: InputBorder.none),
                  )),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: nativePaste ? 5 : 8),
        SizedBox(height: nativePaste ? 36 : 30, child: Center(child:
          nativePaste && !_pasteConfirmed
              ? SizedBox(key: _pasteAnchor, width: 116, height: 36)
              : InkWell(
          key: const ValueKey('sync_paste_code_btn'),
          borderRadius: BorderRadius.circular(999),
          onTap: inputLocked || nativePaste ? null : _pastePairingCode,
          child: Container(
            height: 30,
            width: 95,
            decoration: BoxDecoration(
              color: t.surfaceInset, borderRadius: BorderRadius.circular(999),
              border: Border.all(color: t.border),
            ),
            child: Center(child: TweenAnimationBuilder<double>(
              tween: Tween(end: _pasteConfirmed ? 1 : 0),
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
              builder: (context, progress, _) => capsuleLabelSize(
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
                child: OpticalCapsuleContent(
                  height: 30, fontSize: 11.5,
                  leadingKind: OpticalCapsuleAdornment.icon, leadingSize: 13.5,
                  leading: ClipboardMorphIcon(progress: progress, color: t.accent, paste: true, size: 13.5),
                  label: AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 250),
                    transitionBuilder: (child, animation) => FadeTransition(opacity: animation,
                      child: SlideTransition(position: Tween(begin: const Offset(0, .3), end: Offset.zero).animate(animation), child: child)),
                    child: Text(_pasteConfirmed ? 'Pasted' : 'Paste', key: ValueKey(_pasteConfirmed),
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: t.textPrimary)),
                  ),
                ),
              ),
            )),
          ),
        ))),
        SizedBox(height: nativePaste ? 9 : 12),
        SizedBox(height: 168, child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 280),
          child: confirming ? Center(key: const ValueKey('sync_merge_confirmation'), child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('DEVICE SYNC', style: TextStyle(color:t.accent,fontSize:9,fontWeight:FontWeight.w800,letterSpacing:1.05)),
              const SizedBox(height:9),
              Text('Merge device groups?',textAlign:TextAlign.center,style:TextStyle(color:t.textPrimary,fontSize:15,fontWeight:FontWeight.w800)),
              const SizedBox(height:8),
              Text("All devices in both groups will share progress.\nThis can't be undone automatically.",
                textAlign:TextAlign.center,style:TextStyle(color:t.textSecondary,fontSize:11.5,height:1.5,fontWeight:FontWeight.w500)),
            ],
          )) : SyncCodeKeypad(
            tokens: t,
            canAdd: !inputLocked && !codeReady,
            canDelete: !inputLocked && (cleanCode.isNotEmpty || _codeInputInvalid),
            clearsAll: _codeInputInvalid,
            onCharacter: (character) => _editPairingCode(character: character),
            onBackspace: () => _editPairingCode(delete: true),
          ),
        )),
        ]))),
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _PrimaryButton(
          key: const ValueKey('sync_submit_claim_btn'),
          label: confirming ? 'Merge & connect' : _busy ? (_recoveringPair ? 'Checking connection…'
              : _retryingSync || phase==PairFeedback.syncing ? 'Syncing…' : 'Connecting…')
              : recovery ? 'Connection unknown · Check' : pending ? 'Sync pending · Retry'
              : disconnected ? 'Device disconnected · Done' : 'Connect',
          icon: Icons.link_rounded,
          tokens: t,
          feedback: _transientNotice,
          feedbackCapable: true,
          loading: _busy && !confirming,
          harmonyLoading: widget.engine.platform == 'harmonyos',
          enabled: confirming || (!_busy && _transientNotice == null &&
              (recovery || pending || disconnected || (!inputLocked && codeReady))),
          onPressed: confirming ? () => _resolveMerge(true)
              : disconnected ? _finishPairResult
              : recovery || pending ? _retryPairResult
              : !_busy && codeReady && _transientNotice == null
                  ? () => _submitPairingInput(_codeInputController.text) : null,
        ),
        const SizedBox(height: 6),
        SizedBox(height: 40, child: confirming ? TextButton(
          key: const ValueKey('sync_merge_cancel_btn'),
          onPressed: () => _resolveMerge(false),
          child: Text('Cancel', style:TextStyle(color:t.accent,fontSize:12.5,fontWeight:FontWeight.w600)),
        ) : _canScan ? TextButton(
            key: const ValueKey('sync_scan_qr_btn'),
            onPressed: inputLocked ? null : _handleScanQr,
            style: TextButton.styleFrom(overlayColor: Colors.transparent, splashFactory: NoSplash.splashFactory),
            child: Text(
              'Scan QR code',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.2,
                color: t.accent,
              ),
            ),
          ) : const SizedBox.shrink()),
        ]),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // View 4: Linked Status & Device Management (inspired by WeChat Input 342.jpg)
  // ---------------------------------------------------------------------------
  Widget _buildLinkedHomeBody(SyncPaletteTokens t) {
    final engine = widget.engine;
    final presentation = SyncPresentation.fromEngine(engine, canScanQr: _canScan);
    final devices = presentation.devices.toList();
    final departing = _departingDevice;
    if (departing != null &&
        !devices.any((device) => device.deviceId == departing.deviceId)) {
      devices.insert(_departingIndex.clamp(0, devices.length), departing);
    }
    final freshness = presentation.freshness;
    final isWarn = freshness == SyncFreshness.pending || freshness == SyncFreshness.offline || freshness == SyncFreshness.error;
    final syncLabel = manualSyncStatusLabel(freshness,
      manualActive: presentation.manualSyncActive, lastSyncedLabel: _formatSyncTime(presentation.lastSuccessfulSyncAtMs));

    final header = Column(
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
                    'Progress Sync',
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
            if (!widget.isMobileSheet) ...[
              const SizedBox(width: 8),
              _buildWebCloseButton(t),
            ],
          ],
        ),
        const SizedBox(height: 12),
        _buildBanners(t),
        Padding(
          padding: const EdgeInsets.only(bottom: 7),
          child: Text(
            'Devices (${devices.length})',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: t.textSecondary,
            ),
          ),
        ),
      ],
    );
    final rows = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < devices.length; index++)
          _buildDeviceRow(devices[index], t, divider: index > 0),
      ],
    );
    final actions = _pairingActions(t,
        linked: true, enabled: engine.isConfigured && !_busy);

    Widget card(Widget child) => Container(
      key: const ValueKey('sync_device_card'),
      decoration: BoxDecoration(
        color: t.cardFill,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );

    return LayoutBuilder(builder: (context, constraints) {
      // A very short landscape viewport or large accessibility text can
      // leave less than one row between the fixed heading and actions.
      // In that case use one scroller for the entire page, never nested ones.
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      // Allow 220 logical pixels for the heading and both actions, plus
      // one 56px device row and the card borders. Banners can wrap freely.
      final minViewport = 280 * math.max(1.0, scale);
      final scrollPage = constraints.maxHeight < minViewport ||
          _localError != null ||
          !engine.isConfigured;
      final content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (scrollPage)
            card(rows)
          else
            Flexible(child: card(_scrollDevices(rows))),
          const SizedBox(height: 12),
          actions,
        ],
      );
      return scrollPage ? _scrollDevices(content) : content;
    });
  }

  Widget _scrollDevices(Widget child) {
    return Listener(
      onPointerDown: (event) {
        if (_deviceScroll.hasClients && _deviceScroll.position.extentBefore > 0) {
          _scrollPointer = event.pointer;
        }
      },
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: Scrollbar(
          controller: _deviceScroll,
          child: SingleChildScrollView(
            key: const ValueKey('sync_device_scroll'),
            controller: _deviceScroll,
            physics: const ClampingScrollPhysics(),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceRow(
    SyncDeviceSummary dev,
    SyncPaletteTokens t, {
    required bool divider,
  }) {
    final platform = _markPlatform(dev);
    final pending = _departingDevice?.deviceId == dev.deviceId;
    final folding = pending && _departureStarted;
    final open = _confirmRemovalId == dev.deviceId;
    final confirmationColor = Color.alphaBlend(
      t.isDark
          ? t.textPrimary.withValues(alpha: .105)
          : t.accent.withValues(alpha: .19),
      t.cardFill,
    );
    return DeviceRowMotion(
      key: ValueKey(dev.deviceId),
      onFolded: folding ? _finishRemoval : null,
      child: ExcludeSemantics(
        excluding: folding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (divider) Divider(height: 1, thickness: 1, color: t.border),
            DeviceRowConfirmation(
              open: open,
              committing: open && _busy,
              color: confirmationColor,
              details: _deviceConfirmationDetails(dev, t, open),
              actionBuilder: (lid, highlight) =>
                  _deviceAction(dev, t, lidProgress: lid, highlight: highlight),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 56, 8),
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
                        child: Center(
                          child: SyncPlatformMark(
                            platform,
                            key: ValueKey('sync_device_mark_${dev.deviceId}'),
                            size: syncPlatformIcon(platform) == 'harmonyos' ? 22 : 17,
                            color: dev.isCurrent ? t.accent : t.textSecondary,
                          ),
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
                                      'This device',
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
                              'Last seen ${_formatRelativeTime(dev.lastSeenAtMs)}',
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
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _formatSyncTime(int tsMs) {
    if (tsMs <= 0) return 'Never';
    final seconds = ((DateTime.now().millisecondsSinceEpoch - tsMs) / 1000).floor();
    if (seconds < 60) return 'Just now';
    if (seconds < 3600) return '${seconds ~/ 60}m ago';
    if (seconds < 86400) return '${seconds ~/ 3600}h ago';
    return '${seconds ~/ 86400}d ago';
  }

  static String _formatRelativeTime(int tsMs)=>_formatSyncTime(tsMs);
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
      expired ? 'Code expired' : 'Expires in $mm:$ss',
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

class _OtpProcessing extends StatefulWidget {
  const _OtpProcessing({required this.active, required this.builder});
  final bool active;
  final Widget Function(BuildContext, double Function(int)) builder;
  @override
  State<_OtpProcessing> createState() => _OtpProcessingState();
}

class _OtpProcessingState extends State<_OtpProcessing>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 1150));
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void _updateMotion() {
    // ignore: deprecated_member_use
    final enabled = widget.active && _foreground && TickerMode.of(context) &&
        !MediaQuery.disableAnimationsOf(context);
    if (enabled && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!enabled && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didChangeDependencies() { super.didChangeDependencies(); _updateMotion(); }

  @override
  void didUpdateWidget(covariant _OtpProcessing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _updateMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (mounted) _updateMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) => widget.builder(context, (index) {
      if (!widget.active || !_foreground || MediaQuery.disableAnimationsOf(context)) return 1;
      final phase = (_controller.value - index * .07 / 1.15) % 1.0;
      if (phase < .16) return 1 - .72 * phase / .16;
      if (phase < .4) return .28 + .72 * (phase - .16) / .24;
      return 1;
    }),
  );
}

class _CodeBoxCell extends StatelessWidget {
  final SyncPaletteTokens tokens;
  final String char;
  final bool isActive;
  final bool invalid;
  final double processingOpacity;
  final int slotIndex;
  final bool dissolving;

  const _CodeBoxCell({
    required this.tokens,
    required this.char,
    required this.isActive,
    this.invalid = false,
    this.processingOpacity = 1,
    required this.slotIndex,
    this.dissolving = false,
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
          color: invalid
              ? (t.isDark ? const Color(0xFFEF7777) : const Color(0xFF993F36))
              : isActive
              ? t.accent
              : (filled ? t.accent.withValues(alpha: 0.45) : t.border),
          width: isActive ? 1.5 : 1.2,
        ),
      ),
      child: Opacity(key: ValueKey('sync_code_opacity_$slotIndex'), opacity: processingOpacity, child: AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: dissolving ? 400 : 240),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(position: Tween(begin: const Offset(0, .25), end: Offset.zero).animate(animation),
            child: dissolving ? AnimatedBuilder(animation: animation, child: child, builder: (context, child) =>
              ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: 2 * (1-animation.value), sigmaY: 2 * (1-animation.value)), child: child)) : child),
        ),
        child: Text(char, key: ValueKey(char), style: TextStyle(
          fontSize: 18, fontWeight: FontWeight.w800, color: t.textPrimary,
          fontFeatures: const [FontFeature.tabularFigures()],
        )),
      )),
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
  final bool feedbackCapable;
  final String? feedback;
  final bool harmonyLoading;

  const _PrimaryButton({
    super.key,
    required this.label,
    required this.icon,
    required this.tokens,
    this.loading = false,
    this.enabled = true,
    this.feedbackCapable = false,
    this.feedback,
    this.harmonyLoading = false,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final active = enabled && onPressed != null;
    if (feedbackCapable) {
      final showingFeedback = feedback != null;
      final foreground = showingFeedback
          ? (tokens.isDark ? const Color(0xFFEF7777) : const Color(0xFF993F36))
          : tokens.accentFg;
      final background = showingFeedback
          ? tokens.surfaceInset
          : tokens.accent.withValues(alpha: active ? 1 : .35);
      final showLoading = loading && !showingFeedback;
      final displayLabel = feedback ?? label;
      final reduced = MediaQuery.disableAnimationsOf(context);
      final duration = reduced ? Duration.zero : const Duration(milliseconds: 380);
      return Semantics(
        liveRegion: showingFeedback,
        child: TweenAnimationBuilder<Decoration>(
          duration: duration,
          curve: epRevealCurve,
          tween: DecorationTween(
            end: ShapeDecoration(
              color: background,
              shape: StadiumBorder(
                side: BorderSide(
                  color: showingFeedback ? tokens.border : Colors.transparent,
                ),
              ),
            ),
          ),
          builder: (context, decoration, content) {
            final surface = decoration as ShapeDecoration;
            return ElevatedButton(
              onPressed: active ? onPressed : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: surface.color,
                disabledBackgroundColor: surface.color,
                foregroundColor: foreground,
                minimumSize: const Size.fromHeight(44),
                elevation: 0,
                shape: surface.shape as StadiumBorder,
                animationDuration: Duration.zero,
              ),
              child: content,
            );
          },
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: epRevealCurve,
            switchOutCurve: const FlippedCurve(epRevealCurve),
            layoutBuilder: _ConnectButtonContent.layout,
            transitionBuilder: _ConnectButtonContent.transition,
            child: _ConnectButtonContent(
              key: ValueKey((displayLabel, showingFeedback, showLoading)),
              label: displayLabel,
              reduced: reduced,
              foreground: foreground,
              leading: showLoading
                  ? harmonyLoading
                      ? EpHeroLoadingIcon(
                          color: foreground, size: 18, useHarmonyOverride: true)
                      : SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2, color: foreground),
                        )
                  : Icon(
                      showingFeedback ? Icons.info_outline_rounded : icon,
                      size: 18,
                      color: active || showingFeedback
                          ? foreground
                          : foreground.withValues(alpha: .65),
                    ),
            ),
          ),
        ),
      );
    }
    return ElevatedButton.icon(
      onPressed: active ? onPressed : null,
      style: ElevatedButton.styleFrom(
        backgroundColor: tokens.accent,
        foregroundColor: tokens.accentFg,
        disabledBackgroundColor: tokens.accent.withValues(alpha: 0.35),
        disabledForegroundColor: tokens.accentFg.withValues(alpha: 0.65),
        minimumSize: const Size.fromHeight(44),
        elevation: 0,
        shape: const StadiumBorder(),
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

class _ConnectButtonContent extends StatelessWidget {
  const _ConnectButtonContent({
    super.key,
    required this.label,
    required this.reduced,
    required this.foreground,
    required this.leading,
    this.visibility = kAlwaysCompleteAnimation,
  });

  final String label;
  final bool reduced;
  final Color foreground;
  final Widget leading;
  final Animation<double> visibility;

  static Widget layout(Widget? current, List<Widget> outgoing) => Stack(
        alignment: Alignment.center,
        children: [
          for (final child in outgoing)
            ExcludeSemantics(key: child.key, child: child),
          if (current != null)
            ExcludeSemantics(key: current.key, excluding: false, child: current),
        ],
      );

  static Widget transition(Widget child, Animation<double> visibility) {
    final content = child as _ConnectButtonContent;
    return FadeTransition(
      opacity: visibility,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, .3), end: Offset.zero)
            .animate(visibility),
        child: _ConnectButtonContent(
          key: content.key,
          label: content.label,
          reduced: content.reduced,
          foreground: content.foreground,
          leading: content.leading,
          visibility: visibility,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => OpticalCapsuleContent(
        height: 44,
        fontSize: 13.5,
        leadingKind: OpticalCapsuleAdornment.icon,
        leadingSize: 18,
        leading: leading,
        label: FittedBox(
          fit: BoxFit.scaleDown,
          child: StaggeredCapsuleLabel(
            label: label,
            reduced: reduced,
            visibility: visibility,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: foreground,
            ),
          ),
        ),
      );
}

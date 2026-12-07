import 'package:flutter/material.dart';

import '../../services/sync/sync_models.dart';
import '../optical_capsule.dart';
import '../motion/progress_capsule_morph.dart';
import 'sync_theme.dart';

/// Top-right library completion pill that also serves as the single restrained entry
/// point to the multi-device progress sync modal.
class SyncProgressPill extends StatefulWidget {
  final int completedCount;
  final int totalCount;
  final SyncStatus syncStatus;
  final SyncPaletteTokens tokens;
  final VoidCallback onTap;

  const SyncProgressPill({
    super.key,
    required this.completedCount,
    required this.totalCount,
    required this.syncStatus,
    required this.tokens,
    required this.onTap,
  });

  @override
  State<SyncProgressPill> createState() => SyncProgressPillState();
}

class SyncProgressPillState extends State<SyncProgressPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  bool _pressed = false;
  final _focus=FocusNode(debugLabel:'Progress sync');
  bool _showFocus=false;
  void restoreFocus(){if(mounted&&_focus.context!=null)_focus.requestFocus();}
  bool _morphActive=false;
  final _surfaceKey=GlobalKey(),_labelKey=GlobalKey(),_dotKey=GlobalKey();
  String get _label => '${widget.completedCount} / ${widget.totalCount} Done';
  TextStyle get _labelStyle=>TextStyle(fontSize:11.5,fontWeight:FontWeight.w700,color:widget.tokens.accent,
    fontFeatures:const [FontFeature.tabularFigures()],height:1);
  ProgressCapsuleOrigin? captureOrigin(){
    final surface=measuredCapsuleRect(_surfaceKey),label=measuredCapsuleRect(_labelKey);
    if(surface==null||label==null)return null;
    return ProgressCapsuleOrigin(surface:surface,label:label,viewport:MediaQuery.sizeOf(context),text:_label,
      textStyle:_labelStyle,dot:measuredCapsuleRect(_dotKey),dotColor:_dotColor(widget.tokens));
  }
  void setMorphActive(bool active){if(mounted&&active!=_morphActive)setState(()=>_morphActive=active);}

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      value: 1.0,
    );
  }

  @override
  void didChangeDependencies(){super.didChangeDependencies();_syncPulse();}

  @override
  void didUpdateWidget(covariant SyncProgressPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.syncStatus != widget.syncStatus) {
      _syncPulse();
    }
  }

  void _syncPulse() {
    if (widget.syncStatus == SyncStatus.syncing && !MediaQuery.disableAnimationsOf(context)) {
      _pulseCtrl.repeat(reverse: true);
    } else {
      _pulseCtrl.stop();
      _pulseCtrl.value = 1.0;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  Color? _dotColor(SyncPaletteTokens t) {
    switch (widget.syncStatus) {
      case SyncStatus.unlinked:
        return null;
      case SyncStatus.synced:
      case SyncStatus.syncing:
        return t.accent;
      case SyncStatus.pendingOffline:
        return t.textSecondary;
      case SyncStatus.error:
      case SyncStatus.revoked:
        return t.warning;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final dotColor = _dotColor(t);

    return Semantics(
      button: true,
      label:
          'Progress sync, ${widget.completedCount} of ${widget.totalCount} done',
      onTap:_morphActive?null:widget.onTap,
      child: FocusableActionDetector(
        focusNode:_focus,enabled:!_morphActive,
        onShowFocusHighlight:(value){if(mounted)setState(()=>_showFocus=value);},
        actions:<Type,Action<Intent>>{ActivateIntent:CallbackAction<ActivateIntent>(onInvoke:(_){widget.onTap();return null;})},
        child: GestureDetector(
        key: const ValueKey('top_right_progress_sync_pill'),
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: _morphActive?null:widget.onTap,
        excludeFromSemantics:true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 36),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: AnimatedScale(
              scale: _pressed && !MediaQuery.disableAnimationsOf(context) ? 0.96 : 1.0,
              duration: const Duration(milliseconds: 100),
              curve: Curves.easeOut,
              child: Opacity(opacity:_morphActive?0:1,child:Container(
                key:_surfaceKey,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: t.surfaceInset,
                  borderRadius: BorderRadius.circular(9999),
                  border: Border.all(color: _showFocus?t.accent:t.border),
                ),
                child: OpticalCapsuleContent(
                  height: 28,
                  fontSize: 11.5,
                  leading: dotColor == null
                      ? null
                      : FadeTransition(
                          opacity:
                              _pulseCtrl.drive(Tween(begin: 0.35, end: 1.0)),
                          child: Container(
                            key:_dotKey,
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: dotColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                  leadingKind: OpticalCapsuleAdornment.dot,
                  leadingSize: 5.0,
                  label: OpticalCapsuleLabel(
                    _label,key:_labelKey,style:_labelStyle,
                  ),
                ),
              )),
            ),
          ),
        ),
      )),
    );
  }
}

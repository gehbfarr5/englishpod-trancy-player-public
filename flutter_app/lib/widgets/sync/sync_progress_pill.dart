import 'dart:async';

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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _pulseCtrl = AnimationController(vsync: this);
  late final _opacity = _pulseCtrl
      .drive(CurveTween(curve: Curves.easeInOut))
      .drive(Tween(begin: 1.0, end: .58));
  Timer? _rest;
  bool _visible = false;
  bool _foreground = true;
  bool _pressed = false;
  bool _increasing = true;
  bool _reduced = false;
  final _focus = FocusNode(debugLabel: 'Progress sync');
  bool _showFocus = false;
  void restoreFocus() {
    if (mounted && _focus.context != null) _focus.requestFocus();
  }

  bool _morphActive = false;
  final _surfaceKey = GlobalKey(),
      _labelKey = GlobalKey(),
      _dotKey = GlobalKey();
  String get _label => '${widget.completedCount} / ${widget.totalCount} Done';
  TextStyle get _labelStyle => TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w700,
      color: widget.tokens.accentText,
      fontFeatures: const [FontFeature.tabularFigures()],
      height: 1);
  ProgressCapsuleOrigin? captureOrigin() {
    final surface = measuredCapsuleRect(_surfaceKey),
        label = measuredCapsuleRect(_labelKey);
    if (surface == null || label == null) return null;
    return ProgressCapsuleOrigin(
        surface: surface,
        label: label,
        viewport: MediaQuery.sizeOf(context),
        text: _label,
        textStyle: _labelStyle,
        dot: measuredCapsuleRect(_dotKey),
        dotColor: _dotColor);
  }

  void setMorphActive(bool active) {
    if (mounted && active != _morphActive) {
      setState(() => _morphActive = active);
      _syncPulse();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    _syncPulse();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    final visible = TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (reduced == _reduced && visible == _visible) return;
    _reduced = reduced;
    _visible = visible;
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant SyncProgressPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.completedCount != widget.completedCount) {
      _increasing = widget.completedCount > oldWidget.completedCount;
    }
    if ((oldWidget.syncStatus == SyncStatus.syncing) !=
        (widget.syncStatus == SyncStatus.syncing)) {
      _syncPulse();
    }
  }

  void _syncPulse() {
    _rest?.cancel();
    _pulseCtrl.reset();
    if (_reduced || !_visible || !_foreground || _morphActive) return;
    final syncing = widget.syncStatus == SyncStatus.syncing;
    // Rest at full brightness between breaths, with no frames scheduled.
    _pulseCtrl
        .repeat(
      period: Duration(milliseconds: syncing ? 900 : 1200),
      reverse: true,
      count: 2,
    )
        .then((_) {
      if (mounted) {
        _rest = Timer(Duration(milliseconds: syncing ? 600 : 800), _syncPulse);
      }
    });
  }

  Widget _roll(Widget child, Animation<double> animation) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (_, digit) {
        final direction = _increasing ? 1.0 : -1.0;
        final exiting = animation.status == AnimationStatus.reverse;
        final t = animation.value;
        final shift = exiting ? t - 1 : 1 - Curves.easeOutBack.transform(t);
        return Transform.translate(
          offset: Offset(0, direction * 7 * shift),
          child: Opacity(opacity: t, child: digit),
        );
      },
    );
  }

  Widget _completionLabel() {
    final style = _labelStyle;
    final count = OpticalCapsuleLabel(
      '${widget.completedCount}',
      key: ValueKey(widget.completedCount),
      style: style,
    );
    return Row(
      key: _labelKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_reduced)
          count
        else
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.centerRight,
            curve: Curves.easeOutCubic,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              reverseDuration: const Duration(milliseconds: 140),
              transitionBuilder: _roll,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.centerRight,
                clipBehavior: Clip.none,
                children: [...previous, if (current != null) current],
              ),
              child: count,
            ),
          ),
        Flexible(
          child:
              OpticalCapsuleLabel(' / ${widget.totalCount} Done', style: style),
        ),
      ],
    );
  }

  Widget _contents() {
    final width = MediaQuery.sizeOf(context).width;
    // Leave a little more air than the standard dot-to-label gap. The stroke
    // of a tabular 1 starts farther inside its cell on both SF and Roboto.
    final clearance = width > 0 && width < 360 ? 1.1 : 1.6;
    final inset = widget.completedCount.toString().startsWith('1') ? .6 : 0.0;
    Widget group(Widget dot, Widget label, {bool reserve = false}) =>
        OpticalCapsuleContent(
          height: 28,
          fontSize: 11.5,
          leadingKind: OpticalCapsuleAdornment.dot,
          leadingSize: 5,
          // Align the dot with the ink, slightly below the text box center.
          leadingOpticalOffset: const Offset(0, .4),
          leading: Padding(
            padding: EdgeInsets.only(right: clearance - (reserve ? 0 : inset)),
            child: dot,
          ),
          label: label,
        );
    // Reserve width outside the visible group. Scale it as one unit only if
    // enlarged text would otherwise crowd the theme control or clip "Done".
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxWidth: width > 0 ? width * .4 : double.infinity),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Opacity(
              opacity: 0,
              child: group(
                const SizedBox.square(dimension: 5),
                OpticalCapsuleLabel(
                  '${widget.totalCount} / ${widget.totalCount} Done',
                  style: _labelStyle,
                ),
                reserve: true,
              ),
            ),
            group(
              FadeTransition(
                opacity: _opacity,
                child: Container(
                  key: _dotKey,
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: _dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              _completionLabel(),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _rest?.cancel();
    _focus.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  Color get _dotColor {
    final t = widget.tokens;
    switch (widget.syncStatus) {
      case SyncStatus.unlinked:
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
    return Semantics(
      button: true,
      label:
          'Progress sync, ${widget.completedCount} of ${widget.totalCount} done',
      value: switch (widget.syncStatus) {
        SyncStatus.unlinked => 'Not connected',
        SyncStatus.synced => 'Synced',
        SyncStatus.syncing => 'Syncing',
        SyncStatus.pendingOffline => 'Offline, sync pending',
        SyncStatus.error => 'Sync failed',
        SyncStatus.revoked => 'Disconnected',
      },
      onTap: _morphActive ? null : widget.onTap,
      child: FocusableActionDetector(
          focusNode: _focus,
          enabled: !_morphActive,
          onShowFocusHighlight: (value) {
            if (mounted) setState(() => _showFocus = value);
          },
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
              widget.onTap();
              return null;
            })
          },
          child: GestureDetector(
            key: const ValueKey('top_right_progress_sync_pill'),
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _pressed = true),
            onTapCancel: () => setState(() => _pressed = false),
            onTapUp: (_) => setState(() => _pressed = false),
            onTap: _morphActive ? null : widget.onTap,
            excludeFromSemantics: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 36),
              child: Center(
                widthFactor: 1.0,
                heightFactor: 1.0,
                child: AnimatedScale(
                  scale: _pressed && !_reduced ? 0.96 : 1.0,
                  duration: const Duration(milliseconds: 100),
                  curve: Curves.easeOut,
                  child: Opacity(
                      opacity: _morphActive ? 0 : 1,
                      child: Container(
                        key: _surfaceKey,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: t.surfaceInset,
                          borderRadius: BorderRadius.circular(9999),
                          border: Border.all(
                              color: _showFocus ? t.accent : t.border),
                        ),
                        child: ExcludeSemantics(child: _contents()),
                      )),
                ),
              ),
            ),
          )),
    );
  }
}

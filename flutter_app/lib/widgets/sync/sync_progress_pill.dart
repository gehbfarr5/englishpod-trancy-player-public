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
  bool _increasing = true;
  bool _reduced = false;
  Color? _exitColor;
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
      color: widget.tokens.accent,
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
        dotColor: _dotColor(widget.tokens, widget.syncStatus));
  }

  void setMorphActive(bool active) {
    if (mounted && active != _morphActive) {
      setState(() => _morphActive = active);
    }
  }

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      value: 0.0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant SyncProgressPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.completedCount != widget.completedCount) {
      _increasing = widget.completedCount > oldWidget.completedCount;
    }
    if (oldWidget.syncStatus != widget.syncStatus) {
      _exitColor = _dotColor(oldWidget.tokens, oldWidget.syncStatus);
      _syncPulse();
    }
  }

  void _syncPulse() {
    // Two breaths acknowledge the start of a sync. A slow network should
    // never keep the library scheduling frames indefinitely.
    _pulseCtrl.reset();
    if (widget.syncStatus == SyncStatus.syncing && !_reduced) {
      _pulseCtrl.repeat(reverse: true, count: 4);
    }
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
        // Tabular figures reserve room for 9 → 10 and 99 → 100 without
        // changing the width of the header or moving the suffix.
        Stack(
          alignment: Alignment.centerRight,
          clipBehavior: Clip.none,
          children: [
            Opacity(
              opacity: 0,
              child: OpticalCapsuleLabel(
                  '0' * widget.totalCount.toString().length,
                  style: style),
            ),
            if (_reduced)
              count
            else
              AnimatedSwitcher(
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
          ],
        ),
        Flexible(
          child:
              OpticalCapsuleLabel(' / ${widget.totalCount} Done', style: style),
        ),
      ],
    );
  }

  Widget _contents(Color? dotColor) {
    // Keep the dot's slot even during rapid link/unlink reversals. Center
    // the label over that space when the dot is hidden.
    final metrics = OpticalCapsuleMetrics.resolve(
      height: 28,
      fontSize: 11.5,
      leading: OpticalCapsuleAdornment.dot,
      leadingSize: 5,
    );
    final shift =
        (metrics.paddingLeft + 5 + metrics.leadingGap - metrics.paddingRight) /
            2;
    return TweenAnimationBuilder<double>(
      key: ValueKey(_reduced),
      tween: Tween(end: dotColor == null ? 0 : 1),
      duration: _reduced ? Duration.zero : const Duration(milliseconds: 190),
      curve: Curves.easeOutCubic,
      child: _completionLabel(),
      builder: (context, visible, label) => OpticalCapsuleContent(
        height: 28,
        fontSize: 11.5,
        leadingKind: OpticalCapsuleAdornment.dot,
        leadingSize: 5,
        leading: Transform.scale(
          scale: visible,
          child: FadeTransition(
            opacity: _pulseCtrl.drive(Tween(begin: 1.0, end: 0.35)),
            child: Container(
              key: _dotKey,
              width: 5,
              height: 5,
              decoration: BoxDecoration(
                color: dotColor ?? _exitColor ?? widget.tokens.accent,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        label: Transform.translate(
            offset: Offset((visible - 1) * shift, 0), child: label),
      ),
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  Color? _dotColor(SyncPaletteTokens t, SyncStatus status) {
    switch (status) {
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
    final dotColor = _dotColor(t, widget.syncStatus);

    return Semantics(
      button: true,
      label:
          'Progress sync, ${widget.completedCount} of ${widget.totalCount} done',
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
                        child: ExcludeSemantics(child: _contents(dotColor)),
                      )),
                ),
              ),
            ),
          )),
    );
  }
}

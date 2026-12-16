import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../optical_capsule.dart';
import 'clipboard_morph_icon.dart';
import 'motion_tokens.dart';

/// M02: a single stable control; only a real clipboard acknowledgement
/// starts the feedback. Replacing/expiring its payload invalidates late results.
class InlineCopyFeedback extends StatefulWidget {
  const InlineCopyFeedback({
    super.key,
    required this.payload,
    required this.enabled,
    required this.onCopy,
    required this.surface,
    required this.border,
    required this.accent,
    this.accentForeground = Colors.white,
    this.desktop = false,
  });
  final String payload;
  final bool enabled, desktop;
  final Future<bool> Function() onCopy;
  final Color surface, border, accent, accentForeground;
  @override
  State<InlineCopyFeedback> createState() => _InlineCopyFeedbackState();
}

class _InlineCopyFeedbackState extends State<InlineCopyFeedback>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(vsync: this);
  Timer? _hold;
  int _generation = 0;
  bool _working = false;
  bool _failed = false;
  bool _pressed = false;
  double _from = 0, _to = 0;
  double get _position =>
      _from + (_to - _from) * MotionTokens.continuous.transform(_motion.value);

  void _animate(double next) {
    final position = _position;
    _motion.stop();
    _from = position;
    _to = next;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _motion.value = 1;
      return;
    }
    _motion.duration = Duration(
        milliseconds: reduced
            ? MotionTokens.reducedMs
            : next == 1
                ? MotionTokens.feedbackSuccess(widget.desktop)
                : MotionTokens.feedbackReset(widget.desktop));
    _motion.forward(from: 0);
  }

  void _invalidate() {
    _generation++;
    _hold?.cancel();
    _working = false;
    _failed = false;
    _motion.stop();
    _from = _to = 0;
  }

  @override
  void didUpdateWidget(covariant InlineCopyFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.payload != oldWidget.payload || !widget.enabled) _invalidate();
  }

  Future<void> _activate() async {
    if (_working || !widget.enabled) return;
    final generation = ++_generation;
    _hold?.cancel();
    setState(() {
      _working = true;
      _failed = false;
    });
    bool ok = false;
    try {
      ok = await widget.onCopy();
    } catch (_) {}
    if (!mounted || generation != _generation || !widget.enabled) return;
    setState(() {
      _working = false;
      _failed = !ok;
    });
    _animate(ok ? 1 : 0);
    _hold = Timer(const Duration(seconds: 2), () {
      if (!mounted || generation != _generation) return;
      setState(() => _failed = false);
      _animate(0);
    });
  }

  @override
  void dispose() {
    _generation++;
    _hold?.cancel();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _motion,
      builder: (context, _) {
        final p = _position.clamp(0.0, 1.0).toDouble();
        final copied = p >= .5 && !_failed;
        final label = _failed
            ? 'Retry'
            : copied
                ? 'Copied'
                : 'Copy';
        final foreground =
            Color.lerp(widget.accent, widget.accentForeground, p)!;
        return Semantics(
          button: true,
          enabled: widget.enabled,
          label: _failed
              ? 'Copy failed. Try again'
              : copied
                  ? 'Pairing code copied'
                  : 'Copy pairing code',
          liveRegion: copied || _failed,
          child: ExcludeSemantics(
              child: InkWell(
            onTap: widget.enabled ? _activate : null,
            onHighlightChanged: (pressed) {
              if (mounted && _pressed != pressed) {
                setState(() => _pressed = pressed);
              }
            },
            borderRadius: BorderRadius.circular(999),
            child: AnimatedScale(
                scale: !reduced && _pressed ? .97 : 1,
                duration: Duration(milliseconds: reduced ? 0 : 140),
                child: Container(
                  height: 32,
                  width: 120,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                      color: Color.lerp(widget.surface, widget.accent, p),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: widget.border)),
                  child: Opacity(
                      opacity: widget.enabled ? 1 : .45,
                      child: Center(
                        child: AnimatedSwitcher(
                          key: const ValueKey('inline_copy_content'),
                          duration: Duration(milliseconds: reduced ? 0 : 380),
                          reverseDuration:
                              Duration(milliseconds: reduced ? 0 : 250),
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.center,
                            children: [
                              ...previous,
                              if (current != null) current
                            ],
                          ),
                          transitionBuilder: (child, animation) =>
                              FadeTransition(
                            opacity: animation,
                            child: SlideTransition(
                              position: Tween(
                                      begin: const Offset(0, .3),
                                      end: Offset.zero)
                                  .animate(animation),
                              child: child,
                            ),
                          ),
                          child: OpticalCapsuleContent(
                            key: ValueKey(label),
                            height: 32,
                            fontSize: 11.5,
                            leadingKind: OpticalCapsuleAdornment.icon,
                            leadingSize: 15,
                            leading: ClipboardMorphIcon(
                                key: ValueKey(
                                    copied ? 'copy_check' : 'copy_icon'),
                                progress: copied ? 1 : 0,
                                color: foreground),
                            label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: StaggeredCapsuleLabel(
                                    label: label,
                                    reduced: reduced,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: foreground))),
                          ),
                        ),
                      )),
                )),
          )),
        );
      },
    );
  }
}

/// Uses the player's staggered entrance rhythm while the entire icon/label
/// group remains centered and enters or exits together.
class StaggeredCapsuleLabel extends StatelessWidget {
  const StaggeredCapsuleLabel({
    super.key,
    required this.label,
    required this.style,
    required this.reduced,
    this.visibility,
  });

  final String label;
  final TextStyle style;
  final bool reduced;
  final Animation<double>? visibility;

  @override
  Widget build(BuildContext context) {
    final progress = visibility;
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: reduced
            ? _buildLetters(1)
            : progress != null
                ? AnimatedBuilder(
                    animation: progress,
                    builder: (context, _) => _buildLetters(progress.value),
                  )
                : TweenAnimationBuilder<double>(
                    key: ValueKey('capsule_label_$label'),
                    tween: Tween(begin: 0.0, end: 1.0),
                    duration: const Duration(milliseconds: 380),
                    builder: (context, value, _) => _buildLetters(value),
                  ),
      ),
    );
  }

  Widget _buildLetters(double value) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < label.length; i++) _buildLetter(i, value),
        ],
      );

  Widget _buildLetter(int index, double value) {
    final delay = (index * .034).clamp(0.0, .58);
    final t = ((value - delay) / (1 - delay)).clamp(0.0, 1.0);
    final curved = Curves.easeOutCubic.transform(t);
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, .004)
      ..translateByDouble(0, (1 - curved) * 6.5, 0, 1)
      ..rotateX((1 - curved) * -40 * math.pi / 180)
      ..scaleByDouble(.9 + .1 * curved, .9 + .1 * curved, 1, 1);
    return Opacity(
      opacity: t,
      child: Transform(
        alignment: Alignment.bottomCenter,
        transform: matrix,
        child: Text(
          label[index],
          style: style,
          textHeightBehavior: kOpticalCapsuleTextHeightBehavior,
        ),
      ),
    );
  }
}

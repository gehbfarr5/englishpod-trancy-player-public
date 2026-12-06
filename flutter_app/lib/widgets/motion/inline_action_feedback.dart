import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'motion_tokens.dart';

enum _Phase { idle, running, success }

/// The hit target and surface never move. One glyph is transformed in place.
/// Only a successful user-initiated action may schedule a success hold.
class InlineActionFeedback extends StatefulWidget {
  const InlineActionFeedback({
    super.key, required this.onAction, required this.surface,
    required this.border, required this.muted, required this.accent,
    this.running = false, this.enabled = true, this.desktop = false,
    this.successValid = true,
    this.label = 'Sync now',
  });

  final Future<bool> Function() onAction;
  final Color surface, border, muted, accent;
  final bool running, enabled, desktop, successValid;
  final String label;

  @override
  State<InlineActionFeedback> createState() => _InlineActionFeedbackState();
}

class _InlineActionFeedbackState extends State<InlineActionFeedback>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  _Phase _phase = _Phase.idle;
  bool _requestActive = false, _success = false, _reduced = false;
  bool _check = false, _fromCheck = false;
  double _angle = 0, _scale = 1, _opacity = 1, _accent = 0;
  double _fromAngle = 0, _fromScale = 1, _fromOpacity = 1, _fromAccent = 0;
  Duration? _start;
  Timer? _hold;
  int _serial = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced != reduced) {
      _reduced = reduced;
      _transition(force: true);
    } else {
      _transition();
    }
  }

  @override
  void didUpdateWidget(covariant InlineActionFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!widget.enabled && oldWidget.enabled) ||
        (oldWidget.successValid && !widget.successValid)) {
      _success = false;
      _hold?.cancel();
    }
    _transition();
  }

  void _transition({bool force = false}) {
    final next = (_requestActive || widget.running)
        ? _Phase.running : _success ? _Phase.success : _Phase.idle;
    if (!force && next == _phase) return;
    _phase = next;
    _fromAngle = _angle;
    _fromScale = _scale;
    _fromOpacity = _opacity;
    _fromAccent = _accent;
    _fromCheck = _check;
    _start = null;
    if (_ticker.isActive) _ticker.stop();
    if (_reduced) {
      _angle = 0;
      _scale = 1;
      _fromAngle = 0;
      _fromScale = 1;
    }
    _ticker.start();
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  void _tick(Duration elapsed) {
    _start ??= elapsed;
    final ms = (elapsed - _start!).inMicroseconds / 1000;
    final desktop = widget.desktop;
    final duration = _reduced ? MotionTokens.reducedMs
        : _phase == _Phase.running ? MotionTokens.feedbackStart(desktop)
        : _phase == _Phase.success ? MotionTokens.feedbackSuccess(desktop)
        : MotionTokens.feedbackReset(desktop);
    final raw = (ms / duration).clamp(0.0, 1.0).toDouble();
    final t = MotionTokens.continuous.transform(raw);
    final targetCheck = _phase == _Phase.success;
    final targetAccent = _phase == _Phase.idle ? 0.0 : 1.0;
    final swap = _fromCheck != targetCheck;
    setState(() {
      _check = raw < .5 ? _fromCheck : targetCheck;
      _accent = _lerp(_fromAccent, targetAccent, t);
      if (_reduced) {
        _angle = 0;
        _scale = 1;
        // No rotation/scale in reduced-motion mode. A single glyph changes
        // at the midpoint of a short opacity transition, never a crossfade.
        _opacity = swap ? (raw < .5 ? _lerp(_fromOpacity, .65, raw * 2)
            : _lerp(.65, 1, (raw - .5) * 2)) : _lerp(_fromOpacity, 1, t);
      } else if (_phase == _Phase.running) {
        _angle = _fromAngle + .3 * math.pi * t
            + math.max(0.0, ms - duration) * 2 * math.pi / MotionTokens.spinPeriod(desktop);
        _scale = _lerp(_fromScale, 1, t);
        _opacity = _lerp(_fromOpacity, 1, t);
      } else {
        final upright = (_fromAngle / (2 * math.pi)).round() * 2 * math.pi;
        _angle = _lerp(_fromAngle, upright, t);
        _scale = swap ? (raw < .5 ? _lerp(_fromScale, .86, raw * 2)
            : _lerp(.86, 1, (raw - .5) * 2)) : _lerp(_fromScale, 1, t);
        _opacity = _lerp(_fromOpacity, 1, t);
      }
    });
    if (raw >= 1 && (_phase != _Phase.running || _reduced)) _ticker.stop();
  }

  Future<void> _activate() async {
    if (!widget.enabled || _requestActive || widget.running) return;
    final serial = ++_serial;
    _hold?.cancel();
    setState(() { _success = false; _requestActive = true; });
    _transition();
    bool ok = false;
    try {
      ok = await widget.onAction();
    } catch (_) {
      // No successful visual feedback for a rejected task.
    }
    if (!mounted || serial != _serial) return;
    setState(() { _requestActive = false; _success = ok && widget.enabled; });
    _transition();
    if (_success) {
      _hold = Timer(Duration(milliseconds: (_reduced ? MotionTokens.reducedMs
          : MotionTokens.feedbackSuccess(widget.desktop)) + MotionTokens.feedbackHold(widget.desktop)), () {
        if (!mounted || serial != _serial) return;
        setState(() => _success = false);
        _transition();
      });
    }
  }

  @override
  void dispose() {
    _serial++;
    _hold?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final announcement = _phase == _Phase.running ? 'Syncing' : _phase == _Phase.success ? 'Sync complete' : widget.label;
    return Semantics(
      button: true, enabled: widget.enabled, label: announcement,
      onTap: widget.enabled ? _activate : null,
      liveRegion: _phase == _Phase.success,
      child: InkWell(
        onTap: widget.enabled ? _activate : null,
        borderRadius: BorderRadius.circular(15),
        excludeFromSemantics: true,
        child: Container(
          width: 30, height: 30,
          decoration: BoxDecoration(shape: BoxShape.circle, color: widget.surface, border: Border.all(color: widget.border)),
          child: Center(
            child: ExcludeSemantics(
              child: Opacity(
                opacity: _opacity.clamp(0.0, 1.0).toDouble(),
                child: Transform.rotate(angle: _angle,
                  child: Transform.scale(scale: _scale,
                    child: Icon(_check ? Icons.check_rounded : Icons.sync_rounded,
                      key: const ValueKey('inline_action_glyph'),
                      size: 16, color: Color.lerp(widget.muted, widget.accent, _accent)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

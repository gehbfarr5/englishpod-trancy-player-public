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
  double _morph = 0, _fromMorph = 0;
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
    _fromMorph = _morph;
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
    final targetMorph = _phase == _Phase.success ? 1.0 : 0.0;
    final targetAccent = _phase == _Phase.idle ? 0.0 : 1.0;
    final swap = _fromMorph != targetMorph;
    setState(() {
      _morph = _reduced ? (raw < .5 ? _fromMorph : targetMorph) : _lerp(_fromMorph, targetMorph, t);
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
    setState(() { _requestActive = false; _success = ok && widget.enabled && widget.successValid; });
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
                    child: CustomPaint(
                      key: const ValueKey('inline_action_glyph'),
                      size: const Size.square(16),
                      painter: InlineSyncGlyphPainter(_morph, Color.lerp(widget.muted, widget.accent, _accent)!),
                    ),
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

/// Continuous contour correspondence from Material's rounded sync/check icons.
 // Source: google/material-design-icons (Apache-2.0), notification/sync and navigation/check,
 // materialiconsround/24px.svg. The check contour is split at the elbow with a small overlap.
class InlineSyncGlyphPainter extends CustomPainter {
  final double morph;
  final Color color;
  const InlineSyncGlyphPainter(this.morph, this.color);
  static const List<List<double>> _from = [
    [12.000,4.000,12.000,3.296,12.000,2.592,11.902,1.909,11.271,1.768,10.759,2.249,10.261,2.746,9.762,3.243,9.263,3.740,8.764,4.237,8.276,4.743,8.373,5.383,8.871,5.881,9.369,6.379,9.867,6.877,10.365,7.375,10.863,7.873,11.414,8.288,11.972,7.957,12.000,7.256,12.000,6.552,12.152,6.006,12.853,6.064,13.542,6.204,14.210,6.425,14.848,6.723,15.446,7.094,15.996,7.532,16.493,8.030,16.926,8.584,17.295,9.183,17.587,9.823,17.806,10.492,17.940,11.182,17.995,11.884,17.972,12.587,17.864,13.282,17.672,13.959,17.494,14.634,17.768,15.267,18.384,15.577,19.054,15.415,19.466,14.859,19.692,14.193,19.857,13.508,19.959,12.812,19.999,12.109,19.976,11.405,19.896,10.706,19.750,10.017,19.545,9.344,19.281,8.692,18.961,8.065,18.588,7.468,18.165,6.906,17.695,6.382,17.179,5.903,16.622,5.473,16.030,5.093,15.407,4.766,14.758,4.494,14.088,4.280,13.401,4.126,12.703,4.032],
    [12.000,18.000,11.298,17.954,10.605,17.835,9.933,17.629,9.287,17.350,8.681,16.992,8.118,16.571,7.612,16.083,7.160,15.543,6.781,14.951,6.467,14.321,6.237,13.657,6.079,12.971,6.011,12.271,6.015,11.568,6.105,10.870,6.278,10.188,6.500,9.522,6.330,8.855,5.770,8.452,5.083,8.510,4.595,8.996,4.353,9.657,4.175,10.337,4.059,11.031,4.005,11.733,4.018,12.436,4.085,13.137,4.213,13.828,4.401,14.506,4.652,15.164,4.960,15.796,5.323,16.399,5.736,16.968,6.196,17.500,6.701,17.990,7.246,18.435,7.830,18.827,8.447,19.166,9.091,19.449,9.757,19.675,10.440,19.842,11.136,19.948,11.837,19.993,12.000,20.541,12.000,21.245,12.025,21.946,12.575,22.285,13.124,21.866,13.622,21.368,14.119,20.871,14.617,20.373,15.115,19.875,15.613,19.377,15.718,18.739,15.231,18.231,14.733,17.733,14.236,17.236,13.738,16.738,13.240,16.240,12.728,15.761,12.098,15.909,12.000,16.592,12.000,17.296]
  ];
  static const List<List<double>> _to = [
    [16.659,8.518,16.279,8.898,15.899,9.278,15.519,9.658,15.138,10.038,14.758,10.418,14.378,10.798,13.998,11.177,13.617,11.557,13.237,11.937,12.857,12.317,12.477,12.697,12.096,13.077,11.716,13.457,11.336,13.836,10.956,14.216,10.575,14.596,10.195,14.976,9.815,15.356,9.500,15.763,9.500,16.300,9.500,16.838,9.500,17.375,9.500,17.913,9.500,18.450,9.903,18.097,10.283,17.717,10.663,17.337,11.043,16.957,11.423,16.577,11.803,16.197,12.183,15.817,12.563,15.437,12.943,15.057,13.323,14.677,13.703,14.297,14.083,13.917,14.463,13.537,14.843,13.157,15.223,12.777,15.603,12.397,15.984,12.016,16.364,11.636,16.744,11.256,17.124,10.876,17.504,10.496,17.884,10.116,18.264,9.736,18.644,9.356,19.024,8.976,19.404,8.596,19.784,8.216,20.164,7.836,20.493,7.416,20.575,6.892,20.376,6.400,19.954,6.078,19.426,6.020,18.943,6.242,18.561,6.619,18.180,6.999,17.800,7.379,17.420,7.759,17.040,8.139],
    [9.000,16.170,8.783,15.953,8.567,15.737,8.350,15.520,8.134,15.304,7.917,15.087,7.700,14.870,7.484,14.654,7.267,14.437,7.051,14.221,6.834,14.004,6.617,13.787,6.401,13.571,6.184,13.354,5.968,13.138,5.751,12.921,5.534,12.704,5.289,12.523,5.001,12.424,4.696,12.417,4.403,12.502,4.150,12.672,3.960,12.911,3.850,13.195,3.833,13.500,3.908,13.796,4.069,14.055,4.283,14.273,4.500,14.490,4.716,14.706,4.933,14.923,5.150,15.140,5.366,15.356,5.583,15.573,5.800,15.790,6.016,16.006,6.233,16.223,6.449,16.439,6.666,16.656,6.883,16.873,7.099,17.089,7.316,17.306,7.532,17.522,7.749,17.739,7.966,17.956,8.182,18.172,8.406,18.381,8.674,18.525,8.974,18.581,9.277,18.544,9.554,18.417,9.784,18.216,9.800,17.916,9.800,17.610,9.800,17.303,9.800,16.997,9.800,16.691,9.800,16.384,9.800,16.078,9.800,15.772,9.800,15.465,9.650,15.521,9.433,15.737,9.217,15.954]
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final path = Path()..fillType = PathFillType.nonZero;
    for (var c = 0; c < _from.length; c++) {
      final a = _from[c], b = _to[c];
      for (var i = 0; i < a.length; i += 2) {
        final x = a[i] + (b[i] - a[i]) * morph;
        final y = a[i + 1] + (b[i + 1] - a[i + 1]) * morph;
        if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
      }
      path.close();
    }
    canvas.drawPath(path, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant InlineSyncGlyphPainter oldDelegate) =>
      oldDelegate.morph != morph || oldDelegate.color != color;
}

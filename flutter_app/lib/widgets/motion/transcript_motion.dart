import 'dart:math' as math;
import 'package:flutter/animation.dart';

/// Keep the start legible and arrive without overshoot. Distances are measured
/// in viewports, so a wrapped line and a one-line reply feel similar.
abstract final class TranscriptMotion {
  static const curve = Cubic(.35, .04, .32, 1);

  static Duration travel({
    required double distance,
    required bool automatic,
    double? secondsUntilNext,
    double speed = 1,
  }) {
    final fraction = distance.abs().clamp(0.0, 1.0);
    if (!automatic) {
      return Duration(milliseconds: (320 + 80 * fraction).round());
    }
    var ms = 450 + 100 * fraction;
    if (secondsUntilNext != null && speed > 0) {
      // Reserve a short settled interval before the following cue. If playback
      // overtakes us, the next scroll can still interrupt this one.
      ms = math.min(ms, math.max(80.0, secondsUntilNext * 850 / speed));
    }
    return Duration(milliseconds: ms.round());
  }
}

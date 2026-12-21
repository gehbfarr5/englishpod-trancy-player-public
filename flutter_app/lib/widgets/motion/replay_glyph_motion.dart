import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Motion of one glyph in the library's Hold to replay switcher.
/// The leading icon can occupy index zero before the first letter.
abstract final class ReplayGlyphMotion {
  static const enter = Duration(milliseconds: 380);
  static const exit = Duration(milliseconds: 250);
  static const bounce = Cubic(.34, 1.38, .64, 1);
  static const smoothOut = Cubic(.22, 1, .36, 1);

  static Widget build({
    required Widget child,
    required int index,
    required double progress,
    required bool entering,
  }) {
    final delay = (index * (entering ? .034 : .036)).clamp(0.0, .58);
    final t = ((progress - delay) / (1 - delay)).clamp(0.0, 1.0);
    final distance =
        entering ? 1 - bounce.transform(t) : smoothOut.transform(t);
    final scale = 1 - (entering ? .10 : .06) * distance;
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, .004)
      ..translateByDouble(0, (entering ? 6.5 : -4.5) * distance, 0, 1)
      ..rotateX((entering ? -40 : 26) * math.pi / 180 * distance)
      ..scaleByDouble(scale, scale, 1, 1);
    return Opacity(
      opacity: entering ? t : 1 - distance,
      child: Transform(
        alignment: Alignment.bottomCenter,
        transform: matrix,
        child: child,
      ),
    );
  }
}

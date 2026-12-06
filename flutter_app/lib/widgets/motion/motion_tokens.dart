import 'package:flutter/animation.dart';

/// EP-MOTION-001: M01 timings, in milliseconds.
abstract final class MotionTokens {
  static const Curve continuous = Cubic(.32, .72, 0, 1);
  static const int reducedMs = 150;
  static int feedbackStart(bool desktop) => desktop ? 120 : 180;
  static int spinPeriod(bool desktop) => desktop ? 600 : 900;
  static int feedbackSuccess(bool desktop) => desktop ? 145 : 220;
  static int feedbackHold(bool desktop) => desktop ? 600 : 900;
  static int feedbackReset(bool desktop) => desktop ? 130 : 200;
}

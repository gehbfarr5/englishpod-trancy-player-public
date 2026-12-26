import 'dart:async';

import 'package:flutter/services.dart';

import 'sync/sync_platform.dart' show isHarmonyHost;

/// One tick per accepted button action. The caller owns the timing.
void buttonHaptic() {
  if (isHarmonyHost) {
    // Reuse the existing native soft tick instead of vibrating via ArkWeb too.
    // ignore: avoid_print
    print('[EP_PLAYBACK_HAPTIC]tick');
  } else {
    unawaited(HapticFeedback.selectionClick());
  }
}

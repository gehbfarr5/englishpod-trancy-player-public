import 'dart:async';
import 'package:flutter/services.dart';

// Use the platform's short key sound without taking over the player's session.
void playSyncCodeSound(String kind, {int index = 0}) {
  unawaited(SystemSound.play(SystemSoundType.click));
}

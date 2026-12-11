import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

JSObject? _audio;

/// Short local tones following the approved preview; no network or audio file.
void playSyncCodeSound(String kind, {int index = 0}) {
  try {
    final constructor =
        globalContext.getProperty<JSFunction?>('AudioContext'.toJS) ??
            globalContext.getProperty<JSFunction?>('webkitAudioContext'.toJS);
    if (constructor == null) {
      debugPrint('Pairing input sound is unavailable in this web view.');
      return;
    }
    final context = _audio ??= constructor.callAsConstructor<JSObject>();
    if (context.getProperty<JSString>('state'.toJS).toDart == 'suspended') {
      context.callMethod<JSAny?>('resume'.toJS);
    }
    final now = context.getProperty<JSNumber>('currentTime'.toJS).toDartDouble;
    final destination = context.getProperty<JSObject>('destination'.toJS);

    void note(double frequency, double delay, double length, String type,
        double volume) {
      final oscillator = context.callMethod<JSObject>('createOscillator'.toJS);
      final envelope = context.callMethod<JSObject>('createGain'.toJS);
      oscillator.setProperty('type'.toJS, type.toJS);
      final pitch = oscillator.getProperty<JSObject>('frequency'.toJS);
      final gain = envelope.getProperty<JSObject>('gain'.toJS);
      pitch.callMethod<JSAny?>(
          'setValueAtTime'.toJS, frequency.toJS, (now + delay).toJS);
      if (kind == 'key') {
        pitch.callMethod<JSAny?>('exponentialRampToValueAtTime'.toJS,
            (frequency * .9).toJS, (now + delay + length).toJS);
      }
      gain.callMethod<JSAny?>(
          'setValueAtTime'.toJS, .0001.toJS, (now + delay).toJS);
      gain.callMethod<JSAny?>('exponentialRampToValueAtTime'.toJS, volume.toJS,
          (now + delay + .006).toJS);
      gain.callMethod<JSAny?>('exponentialRampToValueAtTime'.toJS, .0001.toJS,
          (now + delay + length).toJS);
      oscillator.callMethod<JSAny?>('connect'.toJS, envelope);
      envelope.callMethod<JSAny?>('connect'.toJS, destination);
      oscillator.callMethod<JSAny?>('start'.toJS, (now + delay).toJS);
      oscillator.callMethod<JSAny?>(
          'stop'.toJS, (now + delay + length + .01).toJS);
    }

    if (kind == 'error') {
      note(300, 0, .085, 'triangle', .027);
      note(224, .09, .12, 'triangle', .027);
    } else if (kind == 'success') {
      note(784, 0, .08, 'sine', .022);
      note(1175, .075, .12, 'sine', .022);
    } else {
      note((1000 * math.pow(2, index * 45 / 1200)).toDouble(), 0, .035, 'sine',
          .018);
    }
  } catch (error) {
    debugPrint('Pairing input sound failed: $error');
  }
}

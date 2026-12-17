import 'dart:async';

import 'package:flutter/material.dart';

/// One notice per owner. Insert above the current route (including modal
/// sheets), without changing its constraints or intercepting touches.
class FloatingNotice {
  static const duration = Duration(milliseconds: 2400);
  OverlayEntry? _entry;
  Timer? _timer;

  void show(BuildContext context, String message, {required bool dark}) {
    clear();
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final entry = OverlayEntry(
      builder: (context) => IgnorePointer(
        child: SafeArea(
          minimum: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                builder: (_, value, child) =>
                    Opacity(opacity: value, child: child),
                child: Material(
                  color:
                      dark ? const Color(0xfff1efe9) : const Color(0xff282826),
                  elevation: 3,
                  borderRadius: BorderRadius.circular(18),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 380),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(message,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: dark
                                    ? const Color(0xff282826)
                                    : Colors.white)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context).insert(entry);
    _entry = entry;
    _timer = Timer(duration, clear);
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    _entry
      ?..remove()
      ..dispose();
    _entry = null;
  }
}

import 'package:flutter/material.dart';

/// A shared, finite clock. Items built outside the original viewport receive
/// a constant animation, so scrolling doesn't schedule frames for new rows.
class LibraryReveal extends StatelessWidget {
  const LibraryReveal({
    super.key,
    required this.animation,
    required this.child,
    this.direction = 1,
    this.order = 0,
    this.empty = false,
  });

  final Animation<double> animation;
  final Widget child;
  final int order;
  final int direction;
  final bool empty;

  @override
  Widget build(BuildContext context) {
    final delay = empty ? 0.0 : 0.055 * order.clamp(0, 8);
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, content) {
        final t =
            ((animation.value - delay) / (empty ? 1 : .56)).clamp(0.0, 1.0);
        final remaining = 1 - Curves.easeOutCubic.transform(t);
        return Opacity(
          opacity: 1 - remaining,
          child: Transform.translate(
            offset:
                Offset(empty ? 0 : direction * 5 * remaining, 9 * remaining),
            child: empty
                ? Transform.scale(
                    scale: .91 + .09 * Curves.easeOutBack.transform(t),
                    child: content,
                  )
                : content,
          ),
        );
      },
    );
  }
}

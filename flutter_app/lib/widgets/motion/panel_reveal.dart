import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Shared timing for the app's transient panels. The route still owns
/// dismissal and drag gestures; this layer supplies the soft reveal.
AnimationStyle epPanelAnimationStyle(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation :
    const AnimationStyle(duration: Duration(milliseconds: 400), reverseDuration: Duration(milliseconds: 350));

class EpPanelReveal extends StatelessWidget {
  const EpPanelReveal({super.key, required this.child, this.animation, this.distance = 0});
  final Widget child;
  final Animation<double>? animation;
  final double distance;

  @override
  Widget build(BuildContext context) {
    final routeAnimation = animation ?? ModalRoute.of(context)?.animation;
    if (routeAnimation == null || MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedBuilder(
      animation: routeAnimation,
      child: child,
      builder: (context, child) {
        final value = const Cubic(.22, 1, .36, 1).transform(routeAnimation.value.clamp(0.0, 1.0));
        if (value >= .999) return child!;
        return Opacity(opacity: value, child: Transform.translate(
          offset: Offset(0, distance * (1 - value)),
          child: ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: 2 * (1-value), sigmaY: 2 * (1-value)), child: child),
        ));
      },
    );
  }
}

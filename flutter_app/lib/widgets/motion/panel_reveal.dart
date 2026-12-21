import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Used for the centered web dialog and nested page crossfades.
const epRevealCurve = Cubic(.22, 1, .36, 1);

class EpPanelRoute<T> extends RawDialogRoute<T> {
  EpPanelRoute({
    required super.pageBuilder,
    required bool reducedMotion,
    required super.barrierLabel,
    super.barrierColor,
    this.centered = false,
    this.canDismiss,
    this.onDismissBlocked,
  }) : super(
          transitionDuration: reducedMotion
              ? Duration.zero
              : Duration(milliseconds: centered ? 400 : 340),
          transitionBuilder: (context, animation, secondaryAnimation, child) =>
              child,
        );

  final bool centered;

  /// Lets a panel keep an in-progress nested interaction on screen when an
  /// outside tap or a sheet drag would otherwise pop the route directly.
  final bool Function()? canDismiss;
  final VoidCallback? onDismissBlocked;

  bool tryDismiss() {
    if (!isCurrent) return false;
    if (canDismiss?.call() == false) {
      onDismissBlocked?.call();
      return false;
    }
    navigator?.pop();
    return true;
  }

  @override
  Duration get reverseTransitionDuration => transitionDuration == Duration.zero
      ? Duration.zero
      : Duration(milliseconds: centered ? 350 : 240);

  late final _PanelController _motion;

  @override
  AnimationController createAnimationController() => _motion = _PanelController(
        vsync: navigator!,
        centered: centered,
        duration: transitionDuration,
        reverseDuration: reverseTransitionDuration,
      );

  // Back can navigate within a panel. Tapping the scrim always dismisses it.
  @override
  Widget buildModalBarrier() {
    final color = barrierColor ?? Colors.transparent;
    return AnimatedModalBarrier(
      color: animation!.drive(ColorTween(
        begin: color.withValues(alpha: 0),
        end: color,
      )),
      dismissible: true,
      semanticsLabel: barrierLabel,
      barrierSemanticsDismissible: semanticsDismissible,
      onDismiss: () {
        tryDismiss();
      },
    );
  }
}

/// The route value is the fraction of the sheet on screen, both during
/// animations and under the finger. The barrier reads this same fraction.
class _PanelController extends AnimationController {
  _PanelController({
    required super.vsync,
    required super.duration,
    required super.reverseDuration,
    required this.centered,
  });

  final bool centered;
  double releaseVelocity = 0;
  double height = 0;

  @override
  TickerFuture forward({double? from}) {
    if (from != null) value = from;
    return animateTo(1,
        curve: centered ? epRevealCurve : const Cubic(.27, .60, .33, 1));
  }

  void restore() {
    animateTo(
      1,
      duration: duration == Duration.zero
          ? Duration.zero
          : const Duration(milliseconds: 235),
      curve: const Cubic(.22, .65, .36, 1),
    );
  }

  @override
  TickerFuture reverse({double? from}) {
    if (from != null) value = from;
    if (centered) return animateBack(0, curve: epRevealCurve);
    // Shorten a partial close while preserving a readable tail on a flick.
    var time =
        reverseDuration! * math.max(.38, math.pow(value, .68).toDouble());
    if (releaseVelocity > 260) {
      final ms = (height * value * 1050 / releaseVelocity).clamp(112, 340);
      final coast = Duration(milliseconds: ms.round());
      if (coast < time) time = coast;
    }
    return animateBack(
      0,
      duration: time,
      curve: releaseVelocity > 150
          ? const Cubic(.24, .39, .47, .97)
          : const Cubic(.42, 0, .70, .36),
    );
  }
}

/// Only the transform and barrier move. The sheet stays laid out at its real
/// content height, including when a nested page changes height.
class EpPanelReveal extends StatelessWidget {
  const EpPanelReveal({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context)! as EpPanelRoute;
    final animation = route.animation!;
    return AnimatedBuilder(
      animation: animation,
      child: _SheetDrag(route: route, child: RepaintBoundary(child: child)),
      builder: (context, surface) {
        final hidden = 1 - animation.value;
        return IgnorePointer(
          ignoring: animation.status == AnimationStatus.reverse,
          child: route.centered
              ? EpRevealFrame(
                  opacity: animation.value,
                  offset: Offset(0, 93.5 * hidden),
                  blur: 2 * hidden,
                  child: surface!,
                )
              : FractionalTranslation(
                  translation: Offset(0, hidden),
                  child: surface!,
                ),
        );
      },
    );
  }
}

/// Keep the child mounted at both endpoints. Only paint properties change.
class EpRevealFrame extends StatelessWidget {
  const EpRevealFrame({
    super.key,
    required this.opacity,
    required this.offset,
    required this.blur,
    required this.child,
  });

  final double opacity;
  final Offset offset;
  final double blur;
  final Widget child;

  @override
  Widget build(BuildContext context) => Transform.translate(
        offset: offset,
        child: Opacity(
          opacity: opacity,
          child: ImageFiltered(
            enabled: blur > 0,
            imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: child,
          ),
        ),
      );
}

Future<T?> showEpBottomPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final navigator = Navigator.of(context);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  return navigator.push(EpPanelRoute<T>(
    reducedMotion: MediaQuery.disableAnimationsOf(context),
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    pageBuilder: (context, animation, secondaryAnimation) => themes.wrap(
      // Match Flutter's bottom sheet: the top safe-area inset belongs to the
      // viewport, not to this bottom-anchored surface. Keep the bottom inset.
      MediaQuery.removePadding(
        context: context,
        removeTop: true,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: LayoutBuilder(
            builder: (context, constraints) => ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: Theme.of(context)
                        .bottomSheetTheme
                        .constraints
                        ?.maxWidth ??
                    (Theme.of(context).useMaterial3 ? 640 : double.infinity),
                maxHeight: constraints.maxHeight * 9 / 16,
              ),
              child: EpPanelReveal(
                child: Builder(builder: builder),
              ),
            ),
          ),
        ),
      ),
    ),
  ));
}

/// Put this inside the vertical scroller. Register the sheet before the
/// Scrollable *only* if the touch started at the top. A list returning to
/// its first row keeps the gesture until lift-off.
class EpPanelScrollContent extends StatelessWidget {
  const EpPanelScrollContent({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) {
          final position = Scrollable.of(context, axis: Axis.vertical).position;
          context.findAncestorStateOfType<_SheetDragState>()?._down(
                event,
                allow: position.extentBefore <= 0,
              );
        },
        child: child,
      );
}

class _SheetDrag extends StatefulWidget {
  const _SheetDrag({required this.route, required this.child});
  final EpPanelRoute route;
  final Widget child;

  @override
  State<_SheetDrag> createState() => _SheetDragState();
}

class _SheetDragState extends State<_SheetDrag> {
  int? _pointer;
  double _offset = 0;
  double _height = 0;
  double _webOffset = 0;
  bool _dragging = false;
  late final _gesture = _SheetPull()
    ..onStart = (_) {
      final motion = widget.route._motion;
      _height = context.size!.height;
      if (_height <= 0 || !widget.route.isCurrent) return;
      _dragging = true;
      if (!widget.route.centered) motion.stop();
      _offset =
          widget.route.centered ? _webOffset : (1 - motion.value) * _height;
    }
    ..onUpdate = (details) {
      if (!_dragging || !widget.route.isCurrent) return;
      _offset += details.delta.dy;
      if (widget.route.centered) {
        setState(() => _webOffset = math.max(0, _offset));
      } else {
        // Only a real pop may reach the dismissed route endpoint.
        widget.route._motion.value = (1 - _offset / _height).clamp(.001, 1.0);
      }
    }
    ..onEnd = (details) => _end(details.primaryVelocity ?? 0);

  void _down(PointerDownEvent event, {bool allow = true}) {
    if (_pointer != null || !widget.route.isCurrent) return;
    _pointer = event.pointer;
    if (allow &&
        event.buttons == kPrimaryButton &&
        !(event.kind == PointerDeviceKind.mouse && widget.route.centered)) {
      _gesture.addPointer(event);
    }
  }

  void _lift(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    if (event is PointerCancelEvent) _end(0, cancelled: true);
  }

  void _end(double velocity, {bool cancelled = false}) {
    if (!_dragging || !widget.route.isCurrent) return;
    _dragging = false;
    final motion = widget.route._motion;
    final offset = (1 - motion.value) * _height;
    final dismiss = widget.route.centered
        ? _webOffset > 68
        : velocity > -420 &&
            (offset > .29 * _height || (offset > 12 && velocity > 700));
    if (!cancelled && dismiss) {
      motion.height = _height;
      motion.releaseVelocity = velocity;
      widget.route.tryDismiss();
    } else if (widget.route.centered) {
      setState(() => _webOffset = 0);
    } else {
      motion.restore();
    }
  }

  @override
  void dispose() {
    _gesture.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerUp: _lift,
        onPointerCancel: _lift,
        child: widget.route.centered
            ? AnimatedContainer(
                duration: _dragging || MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                transform: Matrix4.translationValues(0, _webOffset, 0),
                child: widget.child,
              )
            : widget.child,
      );
}

/// Compete with taps and scrolling rather than moving both at the same
/// time. Once a pull wins, reversing direction can bring the panel back.
class _SheetPull extends VerticalDragGestureRecognizer {
  _SheetPull() {
    dragStartBehavior = DragStartBehavior.down;
    onlyAcceptDragOnThreshold = true;
    gestureSettings = const DeviceGestureSettings(touchSlop: 10);
    minFlingDistance = 12;
  }

  Offset? _origin;
  bool _ignoreMoves = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _origin = event.position;
    _ignoreMoves = false;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_ignoreMoves && event is PointerMoveEvent) return;
    if (_origin != null && event is PointerMoveEvent) {
      final delta = event.position - _origin!;
      if (delta.dy < -10 ||
          (delta.dx.abs() > 10 && delta.dy < delta.dx.abs() * 1.2)) {
        resolve(GestureDisposition.rejected);
        // An uncontested drag can already own the arena. Ignore further
        // direction changes until lift-off in that case, too.
        _ignoreMoves = true;
        return;
      }
      if (delta.dy > 10) _origin = null;
    }
    super.handleEvent(event);
  }
}

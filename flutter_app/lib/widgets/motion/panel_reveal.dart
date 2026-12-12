import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Flutter port of Transitions.dev Panel reveal and Page side-by-side.
/// https://transitions.dev/transitions/panel-reveal/
/// https://transitions.dev/transitions/page-side-by-side/
const epRevealCurve = Cubic(.22, 1, .36, 1);

class EpPanelRoute<T> extends RawDialogRoute<T> {
  EpPanelRoute({
    required super.pageBuilder,
    required bool reducedMotion,
    required super.barrierLabel,
    super.barrierColor,
  }) : super(
          transitionDuration:
              reducedMotion ? Duration.zero : const Duration(milliseconds: 400),
          transitionBuilder: (context, animation, secondaryAnimation, child) =>
              child,
        );

  @override
  Duration get reverseTransitionDuration => transitionDuration == Duration.zero
      ? Duration.zero
      : const Duration(milliseconds: 350);

  @override
  AnimationController createAnimationController() => _PanelController(
        vsync: navigator!,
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
        if (isCurrent) navigator?.pop();
      },
    );
  }
}

/// Store the visible fraction on the route itself. Flutter then shortens a
/// reversal by the actual distance travelled, as CSS transitions do. The
/// surface, blur and scrim all follow this one clock in either direction.
class _PanelController extends AnimationController {
  _PanelController({
    required super.vsync,
    required super.duration,
    required super.reverseDuration,
  });

  @override
  TickerFuture forward({double? from}) {
    if (from != null) value = from;
    return animateTo(upperBound, curve: epRevealCurve);
  }

  @override
  TickerFuture reverse({double? from}) {
    if (from != null) value = from;
    return animateBack(lowerBound, curve: epRevealCurve);
  }
}

/// Animate only the bounded panel surface, keeping its layout fixed.
class EpPanelReveal extends StatelessWidget {
  const EpPanelReveal({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)!.animation!;
    return AnimatedBuilder(
      animation: animation,
      child: RepaintBoundary(child: child),
      builder: (context, child) {
        final hidden = 1 - animation.value;
        return IgnorePointer(
          ignoring: animation.status == AnimationStatus.reverse,
          child: EpRevealFrame(
            opacity: animation.value,
            offset: Offset(0, 93.5 * hidden),
            blur: 2 * hidden,
            child: child!,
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
                child: _DraggablePanel(child: Builder(builder: builder)),
              ),
            ),
          ),
        ),
      ),
    ),
  ));
}

class _DraggablePanel extends StatefulWidget {
  const _DraggablePanel({required this.child});
  final Widget child;

  @override
  State<_DraggablePanel> createState() => _DraggablePanelState();
}

class _DraggablePanelState extends State<_DraggablePanel> {
  double _offset = 0;
  bool _dragging = false;

  void _reset() => setState(() {
        _offset = 0;
        _dragging = false;
      });

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) => setState(() => _dragging = true),
        onVerticalDragUpdate: (details) => setState(() {
          _offset = (_offset + details.delta.dy).clamp(0.0, double.infinity);
        }),
        onVerticalDragCancel: _reset,
        onVerticalDragEnd: (details) {
          if (_offset > 68 || (details.primaryVelocity ?? 0) > 700) {
            Navigator.of(context).pop();
          } else {
            _reset();
          }
        },
        child: AnimatedContainer(
          duration: _dragging || MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: epRevealCurve,
          transform: Matrix4.translationValues(0, _offset, 0),
          child: widget.child,
        ),
      );
}

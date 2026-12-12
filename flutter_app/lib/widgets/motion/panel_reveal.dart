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
}

/// Animate the bounded panel surface while its route and layout stay fixed.
class EpPanelReveal extends StatefulWidget {
  const EpPanelReveal({super.key, required this.child});

  final Widget child;

  @override
  State<EpPanelReveal> createState() => _EpPanelRevealState();
}

class _EpPanelRevealState extends State<EpPanelReveal> {
  double _lastRaw = 0;
  double _lastVisible = 0;
  double _closeFromRaw = 1;
  double _closeFromVisible = 1;
  bool _closing = false;

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)!.animation!;
    return AnimatedBuilder(
      animation: animation,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final raw = animation.value;
        final closing = animation.status == AnimationStatus.reverse ||
            animation.status == AnimationStatus.dismissed;
        if (closing && !_closing) {
          _closeFromRaw = _lastRaw;
          _closeFromVisible = _lastVisible;
        }
        // Apply the opening ease to elapsed close time too. If dismissed
        // during opening, start the close at the last painted position.
        final elapsed =
            _closeFromRaw > 0 ? (1 - raw / _closeFromRaw).clamp(0.0, 1.0) : 1.0;
        final visible = closing
            ? _closeFromVisible * (1 - epRevealCurve.transform(elapsed))
            : epRevealCurve.transform(raw);
        _closing = closing;
        _lastRaw = raw;
        _lastVisible = visible;
        return EpRevealFrame(
          opacity: visible,
          offset: Offset(0, 93.5 * (1 - visible)),
          blur: 2 * (1 - visible),
          child: child!,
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

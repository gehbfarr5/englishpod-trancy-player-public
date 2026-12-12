import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import 'panel_reveal.dart';

/// Only the active page sizes the viewport during the crossfade. A rapid
/// reversal reuses the mounted page and starts from its current paint values.
class EpPageSideBySide extends StatefulWidget {
  const EpPageSideBySide({
    super.key,
    required this.page,
    required this.forward,
    required this.reducedMotion,
    required this.child,
  });

  final Object page;
  final bool forward;
  final bool reducedMotion;
  final Widget child;

  @override
  State<EpPageSideBySide> createState() => _EpPageSideBySideState();
}

class _PageFlight {
  const _PageFlight({
    required this.child,
    required this.fromOpacity,
    required this.toOpacity,
    required this.fromX,
    required this.toX,
  });

  factory _PageFlight.resting(Widget child) => _PageFlight(
        child: child,
        fromOpacity: 1,
        toOpacity: 1,
        fromX: 0,
        toX: 0,
      );

  final Widget child;
  final double fromOpacity;
  final double toOpacity;
  final double fromX;
  final double toX;

  double opacityAt(double t) => lerpDouble(fromOpacity, toOpacity, t)!;
  double xAt(double t) => lerpDouble(fromX, toX, t)!;
}

class _EpPageSideBySideState extends State<EpPageSideBySide>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
    value: 1,
  )..addStatusListener(_onStatus);
  final Map<Object, _PageFlight> _flights = {};

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _flights.isNotEmpty) {
      setState(_flights.clear);
    }
  }

  @override
  void didUpdateWidget(covariant EpPageSideBySide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reducedMotion) {
      _flights.clear();
      _controller.value = 1;
      return;
    }
    if (widget.page == oldWidget.page) return;

    final direction = widget.forward ? 1.0 : -1.0;
    final t = epRevealCurve.transform(_controller.value);
    final next = <Object, _PageFlight>{};
    final previous =
        _flights[oldWidget.page] ?? _PageFlight.resting(oldWidget.child);
    final incoming = _flights[widget.page];
    next[oldWidget.page] = _PageFlight(
      child: oldWidget.child,
      fromOpacity: previous.opacityAt(t),
      toOpacity: 0,
      fromX: previous.xAt(t),
      toX: -8 * direction,
    );
    next[widget.page] = _PageFlight(
      child: widget.child,
      fromOpacity: incoming?.opacityAt(t) ?? 0,
      toOpacity: 1,
      fromX: incoming?.xAt(t) ?? 8 * direction,
      toX: 0,
    );
    _flights.clear();
    // The deeper page paints on top in both directions, as in the reference.
    for (final id in widget.forward
        ? [oldWidget.page, widget.page]
        : [widget.page, oldWidget.page]) {
      _flights[id] = next[id]!;
    }
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _buildPage(Object id, _PageFlight flight) {
    final active = widget.page == id;
    // Retain the same keyed subtree when a transition reverses. The outgoing
    // page paints in the available space without imposing its previous height.
    return Positioned(
      key: ValueKey(id),
      left: active ? null : 0,
      top: active ? null : 0,
      right: active ? null : 0,
      bottom: active ? null : 0,
      child: ExcludeFocus(
        excluding: !active,
        child: ExcludeSemantics(
          excluding: !active,
          child: IgnorePointer(
            ignoring: !active,
            child: AnimatedBuilder(
              animation: _controller,
              child: TickerMode(
                enabled: active,
                child: RepaintBoundary(
                  child: active ? widget.child : flight.child,
                ),
              ),
              builder: (context, child) {
                final t = epRevealCurve.transform(_controller.value);
                final opacity = flight.opacityAt(t);
                return EpRevealFrame(
                  opacity: opacity,
                  offset: Offset(flight.xAt(t), 0),
                  blur: 3 * (1 - opacity),
                  child: child!,
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.passthrough,
        children: _flights.isEmpty
            ? [_buildPage(widget.page, _PageFlight.resting(widget.child))]
            : [
                for (final entry in _flights.entries)
                  _buildPage(entry.key, entry.value),
              ],
      );
}

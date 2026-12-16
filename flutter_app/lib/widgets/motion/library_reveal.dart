import 'package:flutter/material.dart';

typedef _Pose = ({double dx, double opacity});

/// One bounded transition for the visible list, independent of the header,
/// the filter pill and the number of lessons in the selected filter.
class LibraryFilterTransition extends StatefulWidget {
  const LibraryFilterTransition({
    super.key,
    required this.index,
    required this.child,
    this.enabled = true,
    this.empty = false,
  });

  final int index;
  final Widget child;
  final bool enabled;
  final bool empty;

  @override
  State<LibraryFilterTransition> createState() =>
      _LibraryFilterTransitionState();
}

class _LibraryFilterTransitionState extends State<LibraryFilterTransition>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 260);
  static const _exit = Interval(0, 110 / 260, curve: Cubic(.4, 0, .6, 1));
  static const _enter = Interval(58 / 260, 1, curve: Cubic(.22, 1, .36, 1));
  late final _clock = AnimationController(
    vsync: this,
    duration: _duration,
    value: 1,
  )..addListener(_tick);

  Widget? _previous;
  int _previousIndex = -1;
  static const _rest = (dx: 0.0, opacity: 1.0);
  _Pose _exitFrom = _rest;
  _Pose _enterFrom = _rest;
  double _exitTo = 0;

  _Pose get _incoming {
    final t = _enter.transform(_clock.value);
    return (
      dx: _enterFrom.dx * (1 - t),
      opacity: _enterFrom.opacity + (1 - _enterFrom.opacity) * t,
    );
  }

  _Pose get _outgoing {
    final t = _exit.transform(_clock.value);
    return (
      dx: _exitFrom.dx + (_exitTo - _exitFrom.dx) * t,
      opacity: _exitFrom.opacity * (1 - t),
    );
  }

  void _tick() {
    setState(() {
      if (_clock.value >= _exit.end) _previous = null;
    });
  }

  @override
  void didUpdateWidget(LibraryFilterTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      if (!_clock.isCompleted) _clock.value = 1;
      return;
    }
    if (widget.index == oldWidget.index) return;

    // Retarget from the painted positions. On a third tap keep the more
    // visible surface; on a reversal reuse the departing list itself.
    final incoming = _incoming;
    final outgoing = _outgoing;
    final reverse = _previous != null && _previousIndex == widget.index;
    if (reverse || _previous == null || incoming.opacity >= outgoing.opacity) {
      _previous = oldWidget.child;
      _previousIndex = oldWidget.index;
      _exitFrom = incoming;
    } else {
      _exitFrom = outgoing;
    }
    final direction = widget.index > _previousIndex ? 1.0 : -1.0;
    _exitTo = -22 * direction;
    _enterFrom = reverse ? outgoing : (dx: 28 * direction, opacity: 0.0);
    _clock.forward(from: 0);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  Widget _layer(int index, Widget child, _Pose pose, {bool exiting = false}) {
    // Retain the same subtree through the last frame. Each filter also gets
    // independent scroll storage, including when the other list is empty.
    return IgnorePointer(
      key: PageStorageKey('library-filter-$index'),
      ignoring: exiting || pose.opacity == 0,
      child: ExcludeSemantics(
        excluding: exiting,
        child: TickerMode(
          enabled: !exiting,
          child: Transform.translate(
            offset: Offset(pose.dx, 0),
            child: Opacity(
              opacity: pose.opacity,
              child: RepaintBoundary(child: child),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _clock.value;
    final current = widget.empty
        ? Transform.scale(
            scale: .91 + .09 * Curves.easeOutBack.transform(t),
            child: widget.child,
          )
        : widget.child;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_previous != null)
          _layer(_previousIndex, _previous!, _outgoing, exiting: true),
        _layer(widget.index, current, _incoming),
      ],
    );
  }
}

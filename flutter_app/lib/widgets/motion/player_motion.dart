import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Each position update extends one finite burst. Buffering or a stalled
/// source naturally comes to rest without a timer or a perpetually busy ticker.
class EpLiveEqualizer extends StatefulWidget {
  const EpLiveEqualizer({super.key, required this.pulse, required this.color});

  final Listenable pulse;
  final Color color;

  @override
  State<EpLiveEqualizer> createState() => _EpLiveEqualizerState();
}

class _EpLiveEqualizerState extends State<EpLiveEqualizer>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController.unbounded(vsync: this);
  bool _enabled = false;

  void _advance() {
    _phase.animateTo(_phase.value + 1,
        duration: const Duration(milliseconds: 850));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (enabled) {
      widget.pulse.addListener(_advance);
      _advance();
    } else {
      widget.pulse.removeListener(_advance);
      _phase.stop();
    }
  }

  @override
  void didUpdateWidget(EpLiveEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_enabled && widget.pulse != oldWidget.pulse) {
      oldWidget.pulse.removeListener(_advance);
      widget.pulse.addListener(_advance);
    }
  }

  @override
  void dispose() {
    widget.pulse.removeListener(_advance);
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
            size: const Size(11, 12), painter: _Bars(_phase, widget.color)),
      );
}

class _Bars extends CustomPainter {
  _Bars(this.phase, this.color) : super(repaint: phase);
  final Animation<double> phase;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var i = 0; i < 3; i++) {
      final wave = math.sin(phase.value * (10 + i * 2) + i * 2.2);
      final bar = Rect.fromCenter(
        center: Offset(1.5 + 4 * i, size.height / 2),
        width: 2.5,
        height: 7 + wave * 4,
      );
      canvas.drawRRect(
          RRect.fromRectAndRadius(bar, const Radius.circular(1.25)), paint);
    }
  }

  @override
  bool shouldRepaint(_Bars oldDelegate) =>
      oldDelegate.color != color || oldDelegate.phase != phase;
}

class EpSentenceIndicator extends StatelessWidget {
  const EpSentenceIndicator({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    final bar = DecoratedBox(
        decoration: BoxDecoration(
            color: color, borderRadius: BorderRadius.circular(2)));
    if (MediaQuery.disableAnimationsOf(context)) return bar;
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 290),
      curve: Curves.easeOutBack,
      tween: Tween(begin: .25, end: 1),
      child: bar,
      builder: (_, value, child) =>
          Transform.scale(scaleY: value, child: child),
    );
  }
}

/// Keep the button and its hit target stationary. Only a confirmed tap
/// (not the pointer down of a scroll) moves its glyph.
class EpTransportNudge extends StatefulWidget {
  const EpTransportNudge(
      {super.key,
      required this.icon,
      required this.onTap,
      required this.builder});
  final Icon icon;
  final VoidCallback onTap;
  final Widget Function(VoidCallback onTap, Widget icon) builder;

  @override
  State<EpTransportNudge> createState() => _EpTransportNudgeState();
}

class _EpTransportNudgeState extends State<EpTransportNudge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return widget.builder(widget.onTap, widget.icon);
    }
    final left = widget.icon.icon == Icons.skip_previous_rounded ||
        widget.icon.icon == Icons.fast_rewind_rounded;
    return widget.builder(() {
      _controller.forward(from: 0);
      widget.onTap();
    },
        AnimatedBuilder(
          animation: _controller,
          child: widget.icon,
          builder: (_, child) {
            final t = _controller.value;
            final dx = t < .28
                ? Curves.easeOut.transform(t / .28)
                : 1 - Curves.easeOutBack.transform((t - .28) / .72);
            return Transform.translate(
                offset: Offset(dx * (left ? -4 : 4), 0), child: child);
          },
        ));
  }
}

/// A bounded stagger for the five rates and up to three example sentences.
/// Offset is paint-only, so the enclosing panel can measure once at full size.
class EpPlayerEntry extends StatelessWidget {
  const EpPlayerEntry(
      {super.key,
      required this.index,
      required this.child,
      this.fromAbove = false});
  final int index;
  final bool fromAbove;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final delay = index * (fromAbove ? 44 : 26);
    final duration = delay + 220;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: duration),
      curve: Interval(delay / duration, 1, curve: Curves.easeOutCubic),
      child: child,
      builder: (_, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
            offset: Offset(0, (1 - value) * (fromAbove ? -8 : 8)),
            child: child),
      ),
    );
  }
}

/// Apply the rate immediately, then let the check finish before returning.
/// A dismissed panel cannot pop a second route.
class EpSpeedOptions extends StatefulWidget {
  const EpSpeedOptions({
    super.key,
    required this.count,
    required this.initialIndex,
    required this.onSelect,
    required this.onDone,
    required this.checkColor,
    required this.itemBuilder,
  });
  final int count;
  final int initialIndex;
  final ValueChanged<int> onSelect;
  final VoidCallback onDone;
  final Color checkColor;
  final Widget Function(int index, VoidCallback select, Widget? check)
      itemBuilder;

  @override
  State<EpSpeedOptions> createState() => _EpSpeedOptionsState();
}

class _EpSpeedOptionsState extends State<EpSpeedOptions> {
  int? _chosen;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A rapid Back → Speed can reuse this page mid-flight. Drop the old
    // pending close as soon as the route starts showing More again.
    if (!TickerMode.valuesOf(context).enabled) _chosen = null;
  }

  void _select(int index) {
    if (_chosen != null) return;
    widget.onSelect(index);
    if (MediaQuery.disableAnimationsOf(context) ||
        index == widget.initialIndex) {
      widget.onDone();
    } else {
      setState(() => _chosen = index);
    }
  }

  Widget _check() {
    final icon = Icon(Icons.check_rounded, size: 20, color: widget.checkColor);
    if (MediaQuery.disableAnimationsOf(context) && _chosen == null) return icon;
    return TweenAnimationBuilder<double>(
      duration: Duration(milliseconds: _chosen == null ? 300 : 160),
      curve: Curves.easeOutBack,
      tween: Tween(begin: 0, end: 1),
      onEnd: _chosen == null
          ? null
          : () {
              if (mounted &&
                  TickerMode.valuesOf(context).enabled &&
                  ModalRoute.isCurrentOf(context) == true) {
                widget.onDone();
              }
            },
      child: icon,
      builder: (_, value, child) => Transform.scale(scale: value, child: child),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < widget.count; i++)
            EpPlayerEntry(
                index: i,
                child: widget.itemBuilder(i, () => _select(i),
                    (_chosen ?? widget.initialIndex) == i ? _check() : null)),
        ],
      );
}

import 'dart:async';

import 'package:flutter/material.dart';

/// A shimmering placeholder that occupies the same geometry as loaded content.
class SyncSkeleton extends StatefulWidget {
  const SyncSkeleton(
      {super.key,
      required this.width,
      required this.height,
      required this.color,
      this.radius = 8});
  final double width, height, radius;
  final Color color;

  @override
  State<SyncSkeleton> createState() => _SyncSkeletonState();
}

class _SyncSkeletonState extends State<SyncSkeleton>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void _updateMotion() {
    // Keep the older Flutter SDKs supported by this project working as well.
    // ignore: deprecated_member_use
    final tickerEnabled = TickerMode.of(context);
    if (!_foreground ||
        !tickerEnabled ||
        MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = .5;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (mounted) _updateMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, __) {
            final base = widget.color.withValues(alpha: .35);
            final highlight = Color.alphaBlend(
              Colors.white.withValues(alpha: .55),
              widget.color.withValues(alpha: 1),
            ).withValues(alpha: .65);
            final position = _controller.value * 3 - 1.5;
            final reduced = MediaQuery.disableAnimationsOf(context);
            return Container(
              width: widget.width,
              height: widget.height,
              decoration: BoxDecoration(
                color: reduced ? base : null,
                gradient: reduced
                    ? null
                    : LinearGradient(
                        begin: Alignment(position - 1, 0),
                        end: Alignment(position + 1, 0),
                        colors: [base, highlight, base],
                        stops: const [0, .5, 1],
                      ),
                borderRadius: BorderRadius.circular(widget.radius),
              ),
            );
          },
        ),
      );
}

/// A quiet placeholder: fast requests never start an animation, while a
/// longer wait gets a subtle pulse without holding back the resulting code.
class SyncQrSkeleton extends StatefulWidget {
  const SyncQrSkeleton({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  State<SyncQrSkeleton> createState() => _SyncQrSkeletonState();
}

class _SyncQrSkeletonState extends State<SyncQrSkeleton>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );
  Timer? _delay;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  void _updateMotion() {
    // Keep compatibility with the older Flutter SDKs used by this app.
    // ignore: deprecated_member_use
    if (!_foreground || !TickerMode.of(context) || MediaQuery.disableAnimationsOf(context)) {
      _delay?.cancel();
      _delay = null;
      _pulse.stop();
      _pulse.value = 0;
    } else if (!_pulse.isAnimating && _delay == null) {
      _delay = Timer(const Duration(milliseconds: 350), () {
        _delay = null;
        if (!mounted) return;
        // Keep compatibility with the older Flutter SDKs used by this app.
        // ignore: deprecated_member_use
        final tickerEnabled = TickerMode.of(context);
        if (_foreground && tickerEnabled &&
            !MediaQuery.disableAnimationsOf(context)) {
          _pulse.repeat(reverse: true);
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (mounted) _updateMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _delay?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size + 62,
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (context, _) => CustomPaint(
              painter: _QrSkeletonPainter(
                color: widget.color,
                progress: _pulse.value,
              ),
            ),
          ),
        ),
      );
}

class _QrSkeletonPainter extends CustomPainter {
  const _QrSkeletonPainter({required this.color, required this.progress});
  final Color color;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final q = size.width;
    final shapes = Path()
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, q, q), const Radius.circular(14)))
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH((q - 82) / 2, q + 12, 82, 10), const Radius.circular(5)))
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH((q - 126) / 2, q + 37, 126, 20), const Radius.circular(10)));
    canvas.drawPath(shapes, Paint()..color = color.withValues(alpha: .35));
    if (progress > 0) {
      canvas.drawPath(shapes, Paint()..color = Colors.white.withValues(alpha: .08 * progress));
    }
  }

  @override
  bool shouldRepaint(covariant _QrSkeletonPainter old) =>
      old.color != color || old.progress != progress;
}

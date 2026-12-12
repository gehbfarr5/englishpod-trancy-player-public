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

/// One viewport-aligned highlight across the QR and its two label placeholders.
class SyncQrSkeleton extends StatefulWidget {
  const SyncQrSkeleton({
    super.key,
    required this.size,
    required this.color,
    required this.isDark,
  });

  final double size;
  final Color color;
  final bool isDark;

  @override
  State<SyncQrSkeleton> createState() => _SyncQrSkeletonState();
}

class _SyncQrSkeletonState extends State<SyncQrSkeleton>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _paintKey = GlobalKey();
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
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
    // ignore: deprecated_member_use
    if (!_foreground ||
        !TickerMode.of(context) ||
        MediaQuery.disableAnimationsOf(context)) {
      _motion.stop();
      _motion.value = 0;
    } else if (!_motion.isAnimating) {
      _motion.repeat();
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
    _motion.dispose();
    super.dispose();
  }

  double _viewportLeft() {
    final box = _paintKey.currentContext!.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero).dx;
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size + 62,
          child: RepaintBoundary(
            child: CustomPaint(
              key: _paintKey,
              painter: _QrSkeletonPainter(
                color: widget.color,
                highlight: widget.isDark
                    ? const Color(0x0FFFFFFF)
                    : const Color(0xB3FFFFFF),
                motion: _motion,
                viewportWidth: MediaQuery.sizeOf(context).width,
                viewportLeft: _viewportLeft,
                reduced: MediaQuery.disableAnimationsOf(context),
              ),
            ),
          ),
        ),
      );
}

class _QrSkeletonPainter extends CustomPainter {
  _QrSkeletonPainter({
    required this.color,
    required this.highlight,
    required this.motion,
    required this.viewportWidth,
    required this.viewportLeft,
    required this.reduced,
  }) : super(repaint: motion);

  final Color color;
  final Color highlight;
  final Animation<double> motion;
  final double viewportWidth;
  final double Function() viewportLeft;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final q = size.width;
    final expiryWidth = 82.0.clamp(0.0, q);
    final codeWidth = 126.0.clamp(0.0, q);
    final shapes = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, q, q), const Radius.circular(14)))
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH((q - expiryWidth) / 2, q + 12, expiryWidth, 10),
          const Radius.circular(5)))
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH((q - codeWidth) / 2, q + 37, codeWidth, 20),
          const Radius.circular(10)));
    canvas.drawPath(shapes, Paint()..color = color);
    if (reduced || viewportWidth <= 0) return;

    // Keep the X-style 30vw strip and sweep it from left to right.
    final phase = Curves.easeInOut.transform(motion.value);
    final width = viewportWidth * .3;
    final left = viewportWidth * (-.65 + 2 * phase) - viewportLeft();
    if (left >= q || left + width <= 0) return;

    final gradient = LinearGradient(
      colors: [
        highlight.withValues(alpha: 0),
        highlight,
        highlight.withValues(alpha: 0)
      ],
    );
    final strip = Rect.fromLTWH(left, 0, width, size.height);
    canvas.drawPath(shapes, Paint()..shader = gradient.createShader(strip));
  }

  @override
  bool shouldRepaint(covariant _QrSkeletonPainter old) =>
      old.color != color ||
      old.highlight != highlight ||
      old.motion != motion ||
      old.viewportWidth != viewportWidth ||
      old.reduced != reduced;
}

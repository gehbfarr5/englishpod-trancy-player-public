import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'sync_theme.dart';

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

/// All three rows are painted underneath one moving highlight. In particular,
/// spacing and text scaling do not change the x coordinate of the band.
class SyncQrSkeleton extends StatefulWidget {
  const SyncQrSkeleton({
    super.key,
    required this.size,
    required this.tokens,
  });

  final double size;
  final SyncPaletteTokens tokens;

  // A failed first fetch has no ticket to fade. Reuse the decorative matrix
  // without a shimmer, label or encoded data under the same Refresh control.
  static Widget inactiveMatrix(SyncPaletteTokens t) => ClipRect(
        child: CustomPaint(
          painter: _QrSkeletonPainter(
            color: Color.alphaBlend(t.surfaceInset, t.mobileSheetBg),
            ink: t.textSecondary,
            slotColor: Colors.transparent,
          ),
        ),
      );

  @override
  State<SyncQrSkeleton> createState() => _SyncQrSkeletonState();
}

class _SyncQrSkeletonState extends State<SyncQrSkeleton>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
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
    if (!_foreground ||
        !TickerMode.valuesOf(context).enabled ||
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

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final ink = t.isDark ? Colors.white : const Color(0xFF141413);
    // Resolve translucent white against the sheet once. Otherwise white
    // source-atop translucent white would be invisible in the dark theme.
    final placeholder = CustomPaint(
      painter: _QrSkeletonPainter(
        color: Color.alphaBlend(t.surfaceInset, t.mobileSheetBg),
        ink: ink,
        slotColor:
            Color.alphaBlend(ink.withValues(alpha: .13), t.mobileSheetBg),
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 36),
          child: SizedBox(
            height: 18,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('Generating code…', style: t.pairingStatusStyle),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      liveRegion: true,
      label: 'Generating pairing code',
      excludeSemantics: true,
      child: SizedBox(
        width: widget.size,
        height: widget.size + 62,
        child: RepaintBoundary(
          child: MediaQuery.disableAnimationsOf(context)
              ? placeholder
              : AnimatedBuilder(
                  animation: _motion,
                  child: placeholder,
                  builder: (_, child) => ShaderMask(
                    blendMode: BlendMode.srcATop,
                    shaderCallback: (bounds) {
                      final width = bounds.width * .76;
                      final left =
                          (bounds.width + width) * _motion.value - width;
                      return LinearGradient(colors: [
                        const Color(0x00FFFFFF),
                        Colors.white.withValues(alpha: t.isDark ? .25 : .48),
                        const Color(0x00FFFFFF),
                      ]).createShader(
                          Rect.fromLTWH(left, 0, width, bounds.height));
                    },
                    child: child,
                  ),
                ),
        ),
      ),
    );
  }
}

class _QrSkeletonPainter extends CustomPainter {
  const _QrSkeletonPainter({
    required this.color,
    required this.ink,
    required this.slotColor,
  });

  final Color color, ink, slotColor;

  // A decorative grid with no pairing data. Build both paths only once.
  static final _matrix = _buildMatrix();
  static final _slots = Path()
    ..addRRect(RRect.fromRectAndRadius(
        const Rect.fromLTWH(-6, 46, 12, 2), const Radius.circular(1)))
    ..addPath(_slotGroup, const Offset(-80, 0))
    ..addPath(_slotGroup, const Offset(11, 0));

  static Path get _slotGroup {
    final path = Path();
    for (var i = 0; i < 4; ++i) {
      path.addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH(i * 18.0, 36, 15, 22), const Radius.circular(4)));
    }
    return path;
  }

  static Path _buildMatrix() {
    final path = Path()..fillType = PathFillType.evenOdd;
    for (final origin in const [Offset.zero, Offset(18, 0), Offset(0, 18)]) {
      for (var inset = 0; inset < 3; ++inset) {
        path.addRRect(RRect.fromRectAndRadius(
          (origin & const Size.square(5)).deflate(inset * .95),
          Radius.circular(1.3 - .4 * inset),
        ));
      }
    }
    final pattern = math.Random(19);
    for (var y = 0; y < 23; ++y) {
      for (var x = 0; x < 23; ++x) {
        if ((x < 6 && (y < 6 || y >= 17)) || (x >= 17 && y < 6)) continue;
        final center = Offset(x + .5, y + .5);
        if (pattern.nextBool()) {
          path.addOval(Rect.fromCircle(center: center, radius: .43));
        }
      }
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final q = size.width;
    if (q <= 0) return;
    final center = Offset(q / 2, q / 2);
    final panel = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, q, q), const Radius.circular(14));
    final paint = Paint()..color = color;
    canvas.drawRRect(panel, paint);

    canvas.save();
    canvas.scale(q / 27);
    canvas.translate(2, 2);
    canvas.drawPath(_matrix, paint..color = ink.withValues(alpha: .18));
    canvas.restore();

    final slotScale = math.min(q / 160, 1.0);
    canvas.save();
    canvas.translate(center.dx, q);
    canvas.scale(slotScale, 1);
    canvas.drawPath(_slots, paint..color = slotColor);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _QrSkeletonPainter old) =>
      old.color != color || old.ink != ink || old.slotColor != slotColor;
}

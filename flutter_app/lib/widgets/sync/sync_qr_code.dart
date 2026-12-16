import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:qr/qr.dart';

import 'sync_theme.dart';

/// A scannable pairing code with a short, local ripple on creation and taps.
class SyncQrCodeWidget extends StatefulWidget {
  const SyncQrCodeWidget({
    super.key,
    required this.payload,
    required this.tokens,
    this.size = 152,
    this.active = true,
    this.animateArrival = true,
  });

  final String payload;
  final SyncPaletteTokens tokens;
  final double size;
  final bool active;
  final bool animateArrival;

  @override
  State<SyncQrCodeWidget> createState() => _SyncQrCodeWidgetState();
}

class _SyncQrCodeWidgetState extends State<SyncQrCodeWidget>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _waveDuration = Duration(milliseconds: 1100);
  late final Ticker _ticker = createTicker(_tick);
  final _waves = <_QrWave>[];
  final _pointers = <int, Offset>{};
  Duration _elapsed = Duration.zero;
  late QrImage _image;
  bool _foreground = true;
  bool _initialized = false;

  @visibleForTesting
  int get debugActiveWaveCount => _waves.length;

  void _tick(Duration elapsed) {
    _elapsed = elapsed;
    _waves.removeWhere((wave) => elapsed - wave.start >= _waveDuration);
    if (_waves.isEmpty) {
      _ticker.stop();
      _elapsed = Duration.zero;
    }
    if (mounted) setState(() {});
  }

  void _stopWaves() {
    _ticker.stop();
    _elapsed = Duration.zero;
    _waves.clear();
    _pointers.clear();
  }

  void _makeCode() {
    // The centre badge intentionally covers some modules. H provides the
    // highest correction level without changing the pairing payload.
    _image = QrImage(QrCode.fromData(
      data: widget.payload,
      errorCorrectLevel: QrErrorCorrectLevel.H,
    ));
  }

  @override
  void initState() {
    super.initState();
    _makeCode();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  bool get _canAnimate =>
      widget.active &&
      _foreground &&
      // Keep compatibility with the older Flutter SDKs used by this app.
      // ignore: deprecated_member_use
      TickerMode.of(context) &&
      !MediaQuery.disableAnimationsOf(context);

  void _startWave(
      {required bool arrival,
      Offset origin = const Offset(.5, .5),
      bool notify = true}) {
    if (!_canAnimate) return;
    _waves.add(_QrWave(origin, _elapsed, arrival));
    if (!_ticker.isActive) _ticker.start();
    if (notify && mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (widget.animateArrival) _startWave(arrival: true, notify: false);
    } else if (!_canAnimate && _waves.isNotEmpty) {
      _stopWaves();
    }
  }

  @override
  void didUpdateWidget(covariant SyncQrCodeWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.payload != widget.payload) {
      _makeCode();
      _stopWaves();
      if (widget.animateArrival) _startWave(arrival: true, notify: false);
    } else if (!widget.active && oldWidget.active) {
      // Expiry is immediate: never play or retain a transition on the code.
      _stopWaves();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground && _waves.isNotEmpty) {
      _stopWaves();
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final iconSize = widget.size * .21;
    final frames = [
      for (final wave in _waves)
        _QrWaveFrame(
          wave.origin,
          ((_elapsed - wave.start).inMicroseconds /
                  _waveDuration.inMicroseconds)
              .clamp(0.0, 1.0),
          wave.arrival,
        )
    ];
    return RepaintBoundary(
      child: Semantics(
        button: widget.active,
        label: 'Pairing QR code',
        onTap: widget.active ? () => _startWave(arrival: false) : null,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: widget.active
              ? (event) => _pointers[event.pointer] = event.localPosition
              : null,
          onPointerMove: (event) {
            final start = _pointers[event.pointer];
            if (start != null && (event.localPosition - start).distance > 12) {
              _pointers.remove(event.pointer);
            }
          },
          onPointerCancel: (event) => _pointers.remove(event.pointer),
          onPointerUp: (event) {
            final start = _pointers.remove(event.pointer);
            final point = event.localPosition;
            if (widget.active &&
                start != null &&
                point.dx >= 0 &&
                point.dy >= 0 &&
                point.dx <= widget.size &&
                point.dy <= widget.size) {
              _startWave(
                  arrival: false,
                  origin:
                      Offset(point.dx / widget.size, point.dy / widget.size));
            }
          },
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              color: t.qrBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: t.isDark
                      ? const Color(0x33FFFFFF)
                      : const Color(0x1F141413)),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Stack(alignment: Alignment.center, children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _QrMatrixPainter(
                      image: _image,
                      foreground: t.qrFg,
                      background: t.qrBg,
                      accent: t.accent,
                      waves: frames,
                    ),
                  ),
                ),
                Positioned.fill(
                  child: _QrBrandWave(
                    moduleCount: _image.moduleCount,
                    waves: frames,
                    child: Center(
                      child: ClipRRect(
                        key: const ValueKey('sync_qr_brand_clip'),
                        borderRadius: BorderRadius.circular(14),
                        child: Image.asset(
                          t.isDark
                              ? 'assets/branding/brand_icon_dark.png'
                              : 'assets/branding/brand_icon_light.png',
                          key: const ValueKey('sync_qr_brand_icon'),
                          width: iconSize,
                          height: iconSize,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _QrWave {
  const _QrWave(this.origin, this.start, this.arrival);
  final Offset origin;
  final Duration start;
  final bool arrival;
}

class _QrWaveFrame {
  const _QrWaveFrame(this.origin, this.progress, this.arrival);
  final Offset origin;
  final double progress;
  final bool arrival;
}

class _QrWaveSample {
  const _QrWaveSample(this.shifted, this.scale, this.strength);
  final Offset shifted;
  final double scale, strength;
}

/// The matrix and its brand badge sample the same radial motion field.
class _QrWaveField {
  _QrWaveField(
      Size size, int moduleCount, Offset origin, this.progress, this.arrival)
      : unit = size.shortestSide / (moduleCount + 8),
        center = Offset(origin.dx * size.width, origin.dy * size.height),
        reach = [
          Offset.zero,
          Offset(size.width, 0),
          Offset(0, size.height),
          Offset(size.width, size.height)
        ]
            .map((p) =>
                (p - Offset(origin.dx * size.width, origin.dy * size.height))
                    .distance)
            .reduce(math.max);

  final double unit, reach, progress;
  final Offset center;
  final bool arrival;

  _QrWaveSample sample(Offset point) {
    final delta = point - center;
    final dist = delta.distance;
    final distanceRatio = reach == 0 ? 0.0 : dist / reach;
    final band = ((dist - progress * reach) / (unit * 4)).abs();
    final moving = progress < 1;
    final strength =
        moving ? math.exp(-band * band) * math.sin(progress * math.pi) : 0.0;
    final direction = dist == 0 ? Offset.zero : delta / dist;
    final shifted = point + direction * (unit * .55 * strength);
    final growth = arrival && moving
        ? ((progress - distanceRatio * .45) / .32).clamp(0.0, 1.0)
        : 1.0;
    return _QrWaveSample(shifted, growth * (1 + strength * .12), strength);
  }
}

class _QrCompositeField {
  _QrCompositeField(Size size, int moduleCount, List<_QrWaveFrame> waves)
      : fields = [
          for (final wave in waves)
            _QrWaveField(
                size, moduleCount, wave.origin, wave.progress, wave.arrival)
        ];
  final List<_QrWaveField> fields;

  _QrWaveSample sample(Offset point) {
    var shifted = point;
    var scale = 1.0;
    var strength = 0.0;
    for (final field in fields) {
      final part = field.sample(point);
      shifted += part.shifted - point;
      scale *= part.scale;
      strength = math.max(strength, part.strength);
    }
    return _QrWaveSample(shifted, scale.clamp(0.0, 1.35), strength);
  }
}

/// Paint the actual rounded brand image in small clipped pieces so it moves
/// with the code, instead of placing a motionless image over the ripple.
class _QrBrandWave extends SingleChildRenderObjectWidget {
  const _QrBrandWave(
      {required this.moduleCount, required this.waves, required super.child});
  final int moduleCount;
  final List<_QrWaveFrame> waves;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderQrBrandWave(moduleCount, waves);

  @override
  void updateRenderObject(
          BuildContext context, _RenderQrBrandWave renderObject) =>
      renderObject.update(moduleCount, waves);
}

class _RenderQrBrandWave extends RenderProxyBox {
  _RenderQrBrandWave(this._moduleCount, this._waves);
  int _moduleCount;
  List<_QrWaveFrame> _waves;

  void update(int moduleCount, List<_QrWaveFrame> waves) {
    _moduleCount = moduleCount;
    _waves = waves;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    if (_waves.isEmpty) {
      super.paint(context, offset);
      return;
    }
    final field = _QrCompositeField(size, _moduleCount, _waves);
    final badgeSize = size.shortestSide * .21;
    final tile = badgeSize / 7;
    final start =
        Offset((size.width - badgeSize) / 2, (size.height - badgeSize) / 2);
    final canvas = context.canvas;
    for (var row = 0; row < 7; row++) {
      for (var col = 0; col < 7; col++) {
        final point = start + Offset((col + .5) * tile, (row + .5) * tile);
        final sample = field.sample(point);
        if (sample.scale <= 0) continue;
        canvas.save();
        canvas.translate(
            offset.dx + sample.shifted.dx, offset.dy + sample.shifted.dy);
        canvas.scale(sample.scale);
        canvas.clipRect(Rect.fromCenter(
            center: Offset.zero, width: tile + .15, height: tile + .15));
        canvas.translate(-point.dx, -point.dy);
        context.paintChild(child!, Offset.zero);
        canvas.restore();
      }
    }
  }
}

class _QrMatrixPainter extends CustomPainter {
  const _QrMatrixPainter({
    required this.image,
    required this.foreground,
    required this.background,
    required this.accent,
    required this.waves,
  });

  final QrImage image;
  final Color foreground, background, accent;
  final List<_QrWaveFrame> waves;

  @override
  void paint(Canvas canvas, Size size) {
    final count = image.moduleCount;
    final unit = size.shortestSide / (count + 8); // four-module quiet zone
    final start = (size.shortestSide - unit * count) / 2;
    final field = _QrCompositeField(size, count, waves);
    final paint = Paint()..isAntiAlias = true;

    void drawModule(double x, double y, {bool finder = false}) {
      final point = Offset(start + (x + (finder ? 3.5 : .5)) * unit,
          start + (y + (finder ? 3.5 : .5)) * unit);
      final motion = field.sample(point);
      if (motion.scale <= 0) return;
      canvas.save();
      canvas.translate(motion.shifted.dx, motion.shifted.dy);
      canvas.scale(motion.scale);
      paint.color = Color.lerp(foreground, accent, motion.strength * .7)!;
      if (finder) {
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromCenter(
                    center: Offset.zero, width: 7 * unit, height: 7 * unit),
                Radius.circular(2 * unit)),
            paint);
        paint.color = background;
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromCenter(
                    center: Offset.zero, width: 5 * unit, height: 5 * unit),
                Radius.circular(unit)),
            paint);
        paint.color = Color.lerp(foreground, accent, motion.strength * .7)!;
        canvas.drawRRect(
            RRect.fromRectAndRadius(
                Rect.fromCenter(
                    center: Offset.zero, width: 3 * unit, height: 3 * unit),
                Radius.circular(.75 * unit)),
            paint);
      } else {
        canvas.drawCircle(Offset.zero, unit * .46, paint);
      }
      canvas.restore();
    }

    bool inFinder(int row, int col) =>
        (row < 7 && col < 7) ||
        (row < 7 && col >= count - 7) ||
        (row >= count - 7 && col < 7);
    for (var row = 0; row < count; row++) {
      for (var col = 0; col < count; col++) {
        if (image.isDark(row, col) && !inFinder(row, col)) {
          drawModule(col.toDouble(), row.toDouble());
        }
      }
    }
    drawModule(0, 0, finder: true);
    drawModule((count - 7).toDouble(), 0, finder: true);
    drawModule(0, (count - 7).toDouble(), finder: true);
  }

  @override
  bool shouldRepaint(covariant _QrMatrixPainter old) =>
      old.image != image ||
      old.foreground != foreground ||
      old.background != background ||
      old.accent != accent ||
      old.waves != waves;
}

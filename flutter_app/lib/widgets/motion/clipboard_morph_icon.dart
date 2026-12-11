import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

/// Morphs a clipboard/copy outline into a check without changing its bounds.
class ClipboardMorphIcon extends StatelessWidget {
  const ClipboardMorphIcon(
      {super.key,
      required this.progress,
      required this.color,
      this.paste = false,
      this.size = 15});
  final double progress, size;
  final Color color;
  final bool paste;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: CustomPaint(
            painter: _ClipboardPainter(progress.clamp(0, 1), color, paste)),
      );
}

class _ClipboardPainter extends CustomPainter {
  const _ClipboardPainter(this.progress, this.color, this.paste);
  final double progress;
  final Color color;
  final bool paste;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final source = paste
        ? <(Offset, Offset)>[
            (const Offset(5, 4), const Offset(5, 21)),
            (const Offset(5, 21), const Offset(19, 21)),
            (const Offset(19, 21), const Offset(19, 4)),
            (const Offset(19, 4), const Offset(15, 4)),
            (const Offset(15, 4), const Offset(15, 7)),
            (const Offset(15, 7), const Offset(9, 7)),
            (const Offset(9, 7), const Offset(9, 4)),
            (const Offset(9, 4), const Offset(5, 4)),
          ]
        : <(Offset, Offset)>[
            (const Offset(8, 6), const Offset(19, 6)),
            (const Offset(19, 6), const Offset(19, 21)),
            (const Offset(19, 21), const Offset(8, 21)),
            (const Offset(8, 21), const Offset(8, 6)),
            (const Offset(16, 3), const Offset(5, 3)),
            (const Offset(5, 3), const Offset(5, 18)),
            (const Offset(5, 18), const Offset(8, 18)),
            (const Offset(16, 3), const Offset(16, 6)),
          ];
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (var i = 0; i < source.length; i++) {
      final target = i < 4
          ? (const Offset(4.5, 12), const Offset(9.2, 16.7))
          : (const Offset(9.2, 16.7), const Offset(19.5, 6.5));
      Offset lerp(Offset a, Offset b) => Offset(
          lerpDouble(a.dx, b.dx, progress)!, lerpDouble(a.dy, b.dy, progress)!);
      canvas.drawLine(
          lerp(source[i].$1, target.$1), lerp(source[i].$2, target.$2), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ClipboardPainter old) =>
      old.progress != progress || old.color != color || old.paste != paste;
}

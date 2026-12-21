import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

/// Copy and Paste both acknowledge completion by switching to a check.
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
    // Use a single stroke for both checks. Repeated coincident lines make
    // Copy look heavier than Paste on high-density displays.
    if (paste || progress == 1) {
      _paintPaste(canvas);
      canvas.restore();
      return;
    }
    final source = <(Offset, Offset)>[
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

  void _paintPaste(Canvas canvas) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final framePen = Paint()
      ..color = color.withValues(alpha: color.a * (1 - progress))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(8, 5)
        ..lineTo(6.5, 5)
        ..quadraticBezierTo(4, 5, 4, 7.5)
        ..lineTo(4, 19)
        ..quadraticBezierTo(4, 21.5, 6.5, 21.5)
        ..lineTo(17.5, 21.5)
        ..quadraticBezierTo(20, 21.5, 20, 19)
        ..lineTo(20, 7.5)
        ..quadraticBezierTo(20, 5, 17.5, 5)
        ..lineTo(16, 5),
      framePen,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(8, 2.5, 8, 5),
        const Radius.circular(2),
      ),
      framePen,
    );

    // Paste starts as a plain clipboard. Completion crossfades to the same
    // rounded check used by Copy, without introducing an idle arrow.
    pen.color = color.withValues(alpha: color.a * progress);
    canvas.drawPath(
      Path()
        ..moveTo(4.5, 12)
        ..lineTo(9.2, 16.7)
        ..lineTo(19.5, 6.5),
      pen,
    );
  }

  @override
  bool shouldRepaint(covariant _ClipboardPainter old) =>
      old.progress != progress || old.color != color || old.paste != paste;
}

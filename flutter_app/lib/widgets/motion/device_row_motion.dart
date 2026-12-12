import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/material.dart';

/// Normalized edges sampled from the 60 fps reference. The return has its own
/// easing: the cover starts shrinking as soon as Cancel is pressed.
const _openingEdge = <double>[
  0,
  .223,
  .409,
  .574,
  .701,
  .789,
  .858,
  .904,
  .934,
  .956,
  .971,
  .983,
  .990,
  .993,
  .998,
  .998,
  1,
];
const _closingEdge = <double>[
  1,
  .801,
  .630,
  .475,
  .353,
  .262,
  .189,
  .132,
  .093,
  .062,
  .041,
  .026,
  .015,
  .008,
  .004,
  .001,
  0,
];

double _sample(List<double> frames, double frame) {
  final index = frame.floor();
  if (index >= frames.length - 1) return frames.last;
  return lerpDouble(frames[index], frames[index + 1], frame - index)!;
}

class _RowPose {
  const _RowPose(this.edge, this.fill, this.original, this.prompt, this.lid);

  static const closed = _RowPose(0, 0, 1, 0, 0);
  final double edge, fill, original, prompt, lid;

  // Retarget from the visible pose if another row is selected mid-transition.
  _RowPose moveTo(bool open, bool committing, double progress) {
    final liftLid = open && !committing;
    if (progress == 1) {
      return open ? _RowPose(1, 1, 0, 1, liftLid ? 1 : 0) : closed;
    }
    final frame = progress * 18;
    final travel =
        open ? _sample(_openingEdge, frame) : _sample(_closingEdge, frame);
    final early = (frame / 6).clamp(0.0, 1.0);
    final late = Curves.easeInOut.transform(((frame - 6) / 12).clamp(0.0, 1.0));
    final lift = _sample(
      liftLid
          ? const [
              0.0,
              .17,
              .42,
              .71,
              .98,
              1.14,
              1.20,
              1.17,
              1.10,
              1.04,
              1.0,
              .98,
              .98,
              .99,
              1.0
            ]
          : const [
              1.0,
              .94,
              .76,
              .50,
              .25,
              .07,
              -.035,
              -.04,
              -.01,
              .02,
              .01,
              0.0
            ],
      frame,
    );
    return _RowPose(
      open ? lerpDouble(edge, 1, travel)! : edge * travel,
      open ? lerpDouble(fill, 1, (frame / .8).clamp(0.0, 1.0))! : fill * travel,
      open
          ? original * (1 - Curves.easeOutCubic.transform(early))
          : lerpDouble(original, 1, late)!,
      open
          ? lerpDouble(prompt, 1, late)!
          : prompt * (1 - Curves.easeOut.transform(early)),
      liftLid ? lerpDouble(lid, 1, lift)! : lid * lift,
    );
  }
}

/// The action remains over the same hit target while the other layers move.
class DeviceRowConfirmation extends StatefulWidget {
  const DeviceRowConfirmation({
    super.key,
    required this.open,
    required this.committing,
    required this.color,
    required this.child,
    required this.details,
    required this.actionBuilder,
  });

  final bool open;
  final bool committing;
  final Color color;
  final Widget child;
  final Widget details;
  final Widget Function(double lidProgress, double highlight) actionBuilder;

  @override
  State<DeviceRowConfirmation> createState() => _DeviceRowConfirmationState();
}

class _DeviceRowConfirmationState extends State<DeviceRowConfirmation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 300),
  );
  _RowPose _from = _RowPose.closed;
  bool _reduced = false;
  bool _hovered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced) _clock.value = 1;
  }

  @override
  void didUpdateWidget(DeviceRowConfirmation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open == widget.open &&
        oldWidget.committing == widget.committing) {
      return;
    }
    _from = _from.moveTo(oldWidget.open, oldWidget.committing, _clock.value);
    if (!_reduced) _clock.forward(from: 0);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  Widget _fade(Widget child, double opacity) {
    if (opacity == 1) return child;
    if (opacity == 0) return Opacity(opacity: 0, child: child);
    final blur = 3.2 * (1 - opacity);
    return Opacity(
      opacity: opacity,
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Transform.scale(scale: .96 + .04 * opacity, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _clock,
      builder: (context, _) {
        final pose = _from.moveTo(widget.open, widget.committing, _clock.value);
        return Stack(
          alignment: Alignment.centerRight,
          children: [
            ExcludeSemantics(
              excluding: widget.open,
              child: _fade(widget.child, pose.original),
            ),
            if (widget.open || pose.fill > 0)
              Positioned.fill(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: ExcludeFocus(
                    excluding: !widget.open,
                    child: ExcludeSemantics(
                      excluding: !widget.open,
                      child: IgnorePointer(
                        ignoring: !widget.open || pose.prompt < .1,
                        child: ClipRRect(
                          clipper: _ConfirmationReveal(pose.edge),
                          child: Opacity(
                            opacity: pose.fill,
                            child: ColoredBox(
                              color: widget.color,
                              child: Padding(
                                padding:
                                    const EdgeInsets.only(left: 14, right: 44),
                                child: _fade(widget.details, pose.prompt),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              key: const ValueKey('device-row-action'),
              right: 8,
              child: MouseRegion(
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: _hovered ? 1 : 0),
                  duration: _reduced
                      ? Duration.zero
                      : const Duration(milliseconds: 100),
                  curve: Curves.easeOut,
                  builder: (context, hover, _) => widget.actionBuilder(
                    pose.lid,
                    lerpDouble(pose.edge, 1, hover)!,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ConfirmationReveal extends CustomClipper<RRect> {
  const _ConfirmationReveal(this.reveal);
  final double reveal;

  @override
  RRect getClip(Size size) {
    final anchor = Rect.fromCenter(
      center: Offset(size.width - 24, size.height / 2),
      width: 32,
      height: 32,
    );
    final rect = Rect.lerp(anchor, Offset.zero & size, reveal)!;
    return RRect.fromRectAndRadius(rect, Radius.circular(16 - 2 * reveal));
  }

  @override
  bool shouldReclip(_ConfirmationReveal oldClipper) =>
      oldClipper.reveal != reveal;
}

/// The bucket and hinged lid are drawn independently in one fixed icon box.
class DeviceTrashIcon extends StatelessWidget {
  const DeviceTrashIcon({
    super.key,
    required this.lidProgress,
    required this.color,
    required this.semanticLabel,
  });

  final double lidProgress;
  final Color color;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) => Semantics(
        label: semanticLabel,
        child: CustomPaint(
          painter: _TrashPainter(lidProgress, color),
          size: const Size.square(18),
        ),
      );
}

class _TrashPainter extends CustomPainter {
  const _TrashPainter(this.lift, this.color);
  final double lift;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()..color = color;
    final bucket = Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(5.1, 9)
      ..lineTo(18.9, 9)
      ..lineTo(18.2, 18.9)
      ..quadraticBezierTo(18.05, 21.4, 15.5, 21.4)
      ..lineTo(8.5, 21.4)
      ..quadraticBezierTo(5.95, 21.4, 5.8, 18.9)
      ..close();
    for (final x in [9.1, 13.3]) {
      bucket.addRRect(RRect.fromRectAndRadius(
        Rect.fromLTWH(x, 11.2, 1.6, 7.3),
        const Radius.circular(.8),
      ));
    }
    canvas.drawPath(bucket, paint);
    // The right edge stays near the rim. The handle and lip move as one part.
    canvas.translate(19, 7.4 - .45 * lift);
    canvas.rotate(.315 * lift);
    canvas.translate(-19, -7.4);
    final lid = Path()
      ..addRRect(RRect.fromRectAndRadius(
        const Rect.fromLTWH(3.2, 5.5, 17.6, 2.2),
        const Radius.circular(1.1),
      ))
      ..addRRect(RRect.fromRectAndRadius(
        const Rect.fromLTWH(8.0, 3.1, 8.0, 4.0),
        const Radius.circular(1.85),
      ));
    canvas.drawPath(lid, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TrashPainter old) =>
      old.lift != lift || old.color != color;
}

/// Fades and folds a confirmed row while the list closes the gap.
class DeviceRowMotion extends StatelessWidget {
  const DeviceRowMotion({
    super.key,
    required this.child,
    this.onFolded,
  });

  final Widget child;
  final VoidCallback? onFolded;

  @override
  Widget build(BuildContext context) {
    final folding = onFolded != null;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: folding ? 1 : 0),
      duration: const Duration(milliseconds: 240),
      onEnd: onFolded,
      child: child,
      builder: (context, progress, row) {
        final gap = const Cubic(.28, .04, .18, 1).transform(progress);
        final fade =
            Curves.easeOutCubic.transform((progress * 1.25).clamp(0.0, 1.0));
        // Keep the confirmation mounted when a fast reply starts the fold
        // before the hinged lid has reached its resting position.
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: 1 - gap,
            child: Opacity(
              opacity: 1 - fade,
              child: ImageFiltered(
                enabled: fade > 0,
                imageFilter:
                    ImageFilter.blur(sigmaX: 3 * fade, sigmaY: 3 * fade),
                child: Transform.scale(
                  scale: 1 - .04 * fade,
                  child: row,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

import 'package:flutter/material.dart';

/// A quiet placeholder that occupies the same geometry as the loaded content.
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
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _controller.value = .5;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) => Container(
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              color:
                  widget.color.withValues(alpha: .35 + .35 * _controller.value),
              borderRadius: BorderRadius.circular(widget.radius),
            ),
          ),
        ),
      );
}

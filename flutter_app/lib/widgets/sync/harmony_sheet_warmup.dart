import 'package:flutter/material.dart';

import '../motion/device_row_motion.dart';
import 'sync_showcase.dart';

/// ArkWeb compiles the sheet's stroke, path and fill programs on first draw.
/// Exercise those primitives on the library's own canvas under the native
/// splash. Offstage or zero opacity would skip the GPU work altogether.
///
/// No route, sync state, real device content, or platform calls. Every shape
/// uses the opaque well's own RGB. The library paints over it in the same frame.
class HarmonySheetWarmup extends StatefulWidget {
  const HarmonySheetWarmup({super.key, required this.background});

  final Color background;

  @override
  State<HarmonySheetWarmup> createState() => _HarmonySheetWarmupState();
}

class _HarmonySheetWarmupState extends State<HarmonySheetWarmup> {
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    // Flutter can finish its synthetic startup frame before ArkWeb presents
    // the first canvas. Keep the sample through the next vsync, then remove it.
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      binding.addPostFrameCallback((_) {
        if (mounted) setState(() => _finished = true);
      });
      binding.scheduleFrame();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_finished) return const SizedBox.shrink();
    final color = widget.background;
    // A fractional position also occurs while the sheet travels upwards.
    return ExcludeSemantics(
      child: IgnorePointer(
        child: Transform.translate(
          offset: const Offset(0, .375),
          child: Stack(
            children: [
              Positioned.fill(
                  child: ColoredBox(color: color.withValues(alpha: .2))),
              Positioned.fill(
                top: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(24)),
                  ),
                ),
              ),
              Positioned(
                  left: 8,
                  top: 15,
                  child: SyncPlatformMark('harmonyos', color: color, size: 22)),
              Positioned(
                  left: 42,
                  top: 17,
                  child: SyncPlatformMark('ios', color: color, size: 17)),
              Positioned(
                  left: 75,
                  top: 17,
                  child: DeviceTrashIcon(
                    lidProgress: 0,
                    color: color,
                    semanticLabel: '',
                  )),
              Positioned(
                  left: 8,
                  right: 8,
                  top: 44,
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: color,
                  )),
            ],
          ),
        ),
      ),
    );
  }
}

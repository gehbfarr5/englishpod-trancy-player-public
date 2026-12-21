import 'package:flutter/material.dart';

import '../motion/clipboard_morph_icon.dart';
import 'sync_theme.dart';

/// Flutter owns the label and completion morph while Harmony's PasteButton
/// provides the system-authorized clipboard tap over the same slot.
class PairingPasteButton extends StatelessWidget {
  const PairingPasteButton({
    super.key,
    required this.tokens,
    required this.confirmed,
    required this.onPaste,
    this.nativeAnchor,
  });

  final SyncPaletteTokens tokens;
  final bool confirmed;
  final VoidCallback? onPaste;
  final GlobalKey? nativeAnchor;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final native = nativeAnchor != null;
    final background =
        tokens.isDark ? const Color(0xFF2B2C36) : const Color(0xFFEFE8DE);
    final ink =
        tokens.isDark ? const Color(0xFF50EF87) : const Color(0xFF92371C);
    // Match the ink under the lightly tinted ArkUI control.
    final iconColor = Color.alphaBlend(background.withAlpha(0x33), ink);
    final duration =
        reduced ? Duration.zero : const Duration(milliseconds: 380);
    final label = Text(
      confirmed ? 'Pasted' : 'Paste',
      key: ValueKey(confirmed),
      maxLines: 1,
      style: TextStyle(
        fontSize: 13,
        height: 1.2,
        fontWeight: FontWeight.w600,
        color: tokens.textPrimary,
      ),
    );
    return SizedBox(
      key: nativeAnchor,
      width: 108,
      height: 36,
      child: Material(
        shape: const StadiumBorder(),
        color: background,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: native ? null : onPaste,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(
                left: 21,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: confirmed ? 1 : 0),
                  duration: native && !confirmed ? Duration.zero : duration,
                  curve: Curves.easeInOut,
                  builder: (context, progress, child) {
                    // The full-size ArkUI PasteButton paints its own idle
                    // icon. Never draw a second clipboard underneath it.
                    if (native && !confirmed) {
                      return const SizedBox.square(dimension: 18);
                    }
                    final icon = ClipboardMorphIcon(
                      progress: native ? 1 : progress,
                      color: iconColor,
                      paste: true,
                      size: 18,
                    );
                    return native
                        ? Opacity(opacity: progress, child: icon)
                        : icon;
                  },
                ),
              ),
              Positioned(
                left: 44,
                right: 14,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: reduced
                        ? label
                        : AnimatedSwitcher(
                            duration: duration,
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                              opacity: animation,
                              child: SlideTransition(
                                position: Tween(
                                        begin: const Offset(0, .3),
                                        end: Offset.zero)
                                    .animate(animation),
                                child: child,
                              ),
                            ),
                            child: label,
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

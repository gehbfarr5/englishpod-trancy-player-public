import 'package:flutter/material.dart';

import '../motion/clipboard_morph_icon.dart';
import '../motion/replay_glyph_motion.dart';
import '../optical_capsule.dart';
import 'sync_theme.dart';

/// Copy and Paste share ArkUI's capsule dimensions. The native PasteButton
/// must own the full tap area and be the only idle icon on HarmonyOS.
class PairingClipboardButton extends StatefulWidget {
  const PairingClipboardButton({
    super.key,
    required this.tokens,
    required this.paste,
    required this.confirmed,
    required this.onPressed,
    this.failed = false,
    this.nativeAnchor,
  });

  static const feedbackDuration = Duration(milliseconds: 1600);
  static const height = 36.0;
  final SyncPaletteTokens tokens;
  final bool paste;
  final bool confirmed;
  final bool failed;
  final VoidCallback? onPressed;
  final GlobalKey? nativeAnchor;

  @override
  State<PairingClipboardButton> createState() => _PairingClipboardButtonState();
}

class _PairingClipboardButtonState extends State<PairingClipboardButton>
    with SingleTickerProviderStateMixin {
  // One linear timeline for both sides. Reversing this same controller also
  // preserves continuity if a second acknowledgement arrives mid-return.
  late final _wave = AnimationController(
    vsync: this,
    duration: ReplayGlyphMotion.enter,
  );

  void _updateMotion() {
    if (MediaQuery.disableAnimationsOf(context) || widget.failed) {
      _wave.value = widget.confirmed ? 1 : 0;
    } else if (widget.confirmed) {
      _wave.forward();
    } else {
      _wave.reverse();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didUpdateWidget(covariant PairingClipboardButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.confirmed != widget.confirmed ||
        oldWidget.failed != widget.failed) {
      _updateMotion();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  Widget _glyph(Widget child, int index, double time, bool entering) =>
      ReplayGlyphMotion.build(
        child: child,
        index: index,
        progress: time,
        entering: entering,
      );

  Widget _letters(String label, TextStyle style, double time, bool entering) =>
      Row(key: ValueKey(label), mainAxisSize: MainAxisSize.min, children: [
        for (int i = 0; i < label.length; i++)
          _glyph(
            Text(label[i],
                style: style,
                textHeightBehavior: kOpticalCapsuleTextHeightBehavior),
            i + 1,
            time,
            entering,
          ),
      ]);

  @override
  Widget build(BuildContext context) {
    final dark = widget.tokens.isDark;
    final background = dark ? const Color(0xFF2B2C36) : const Color(0xFFEFE8DE);
    final iconColor = dark ? const Color(0xFF50EF87) : const Color(0xFF92371C);
    final anchor = widget.nativeAnchor;
    final style = TextStyle(
      fontSize: 13,
      height: 1.2,
      fontWeight: FontWeight.w600,
      color: widget.tokens.textPrimary,
    );
    final idle = widget.failed
        ? 'Retry'
        : widget.paste
            ? 'Paste'
            : 'Copy';
    final done = widget.paste ? 'Pasted' : 'Copied';
    final String semanticLabel = widget.failed
        ? 'Copy failed. Try again'
        : widget.confirmed
            ? 'Pairing code ${done.toLowerCase()}'
            : '$idle pairing code';
    final enabled = anchor != null || widget.onPressed != null;

    return SizedBox(
      width: 108,
      height: PairingClipboardButton.height,
      child: Material(
        shape: const StadiumBorder(),
        color: background,
        child: Semantics(
          button: anchor == null,
          enabled: enabled,
          label: semanticLabel,
          liveRegion: widget.confirmed || widget.failed,
          onTap: anchor == null ? widget.onPressed : null,
          excludeSemantics: true,
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: anchor == null ? widget.onPressed : null,
            child: Opacity(
              opacity: enabled ? 1 : .45,
              child: AnimatedBuilder(
                animation: _wave,
                builder: (context, _) {
                  final incoming = _wave.value;
                  final outgoing = (incoming *
                          ReplayGlyphMotion.enter.inMilliseconds /
                          ReplayGlyphMotion.exit.inMilliseconds)
                      .clamp(0.0, 1.0);
                  final showDone = incoming > 0;
                  final showIdle = outgoing < 1;
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      // On the first confirmation frame the check still has
                      // zero progress. Keep the passive native slot until it paints.
                      if (anchor != null && !showDone)
                        Positioned.fill(child: SizedBox(key: anchor)),
                      Positioned(
                        left: 21,
                        child: SizedBox.square(
                          dimension: 18,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              if (anchor == null && showIdle)
                                _glyph(
                                  ClipboardMorphIcon(
                                    key: ValueKey(widget.paste
                                        ? 'paste_icon'
                                        : 'copy_icon'),
                                    progress: 0,
                                    paste: widget.paste,
                                    color: iconColor,
                                    size: 18,
                                  ),
                                  0,
                                  outgoing,
                                  false,
                                ),
                              if (showDone)
                                _glyph(
                                  ClipboardMorphIcon(
                                    key: ValueKey(widget.paste
                                        ? 'paste_check'
                                        : 'copy_check'),
                                    progress: 1,
                                    paste: widget.paste,
                                    color: iconColor,
                                    size: 18,
                                  ),
                                  0,
                                  incoming,
                                  true,
                                ),
                            ],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 44,
                        right: 14,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Stack(
                            alignment: Alignment.center,
                            clipBehavior: Clip.none,
                            children: [
                              // Reserve the larger caption in both controls,
                              // including at large system text sizes. The fitted
                              // scale stays fixed while the two words overlap.
                              for (final caption in const ['Copied', 'Pasted'])
                                Opacity(
                                  opacity: 0,
                                  child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        for (final ch in caption.split(''))
                                          Text(ch, style: style),
                                      ]),
                                ),
                              if (showIdle)
                                _letters(idle, style, outgoing, false),
                              if (showDone)
                                _letters(done, style, incoming, true),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

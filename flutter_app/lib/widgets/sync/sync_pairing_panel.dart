import 'package:flutter/material.dart';

import 'sync_qr_code.dart';
import 'sync_skeleton.dart';
import 'sync_theme.dart';

/// A fixed footprint shared by the sheet and the offline motion preview.
/// Switching back to loading removes the previous ticket immediately.
class SyncPairingPanel extends StatelessWidget {
  const SyncPairingPanel({
    super.key,
    required this.tokens,
    required this.size,
    required this.loading,
    required this.payload,
    required this.displayCode,
    required this.status,
    this.retry,
  }) : assert(loading ||
            retry != null ||
            (payload != null && displayCode != null));

  final SyncPaletteTokens tokens;
  final double size;
  final bool loading;
  final String? payload, displayCode;
  final Widget status;
  final Widget? retry;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    if (loading) {
      return SyncQrSkeleton(
        key: const ValueKey('sync_qr_skeleton'),
        size: size,
        color: t.surfaceInset,
        isDark: t.isDark,
        accent: t.accent,
      );
    }
    final valid = retry == null;
    Widget qr = payload == null
        ? DecoratedBox(
            decoration: BoxDecoration(
                color: t.surfaceInset, borderRadius: BorderRadius.circular(14)))
        : SyncQrCodeWidget(
            key: const ValueKey('sync_pairing_qr_widget'),
            payload: payload!,
            tokens: t,
            size: size,
            active: valid,
            // The panel scales the cached QR as a unit. Reserve the more
            // expensive per-module waves for explicit taps on the code.
            animateArrival: false,
          );
    if (!valid) {
      qr = Stack(fit: StackFit.expand, children: [
        ExcludeSemantics(
          child: ColorFiltered(
            key: const ValueKey('sync_qr_expiry_filter'),
            colorFilter: const ColorFilter.matrix(<double>[
              .2126,
              .7152,
              .0722,
              0,
              0,
              .2126,
              .7152,
              .0722,
              0,
              0,
              .2126,
              .7152,
              .0722,
              0,
              0,
              0,
              0,
              0,
              .38,
              0,
            ]),
            child: qr,
          ),
        ),
        Center(child: retry),
      ]);
    } else if (!MediaQuery.disableAnimationsOf(context)) {
      qr = TweenAnimationBuilder<double>(
        key: ValueKey(payload),
        tween: Tween(begin: .82, end: 1),
        curve: Curves.easeOutBack,
        duration: const Duration(milliseconds: 360),
        builder: (_, scale, child) => Transform.scale(
          key: const ValueKey('sync_qr_arrival'),
          scale: scale,
          child: child,
        ),
        child: qr,
      );
    }

    return SizedBox(
      width: size,
      height: size + 62,
      child: Column(children: [
        SizedBox.square(dimension: size, child: qr),
        const SizedBox(height: 8),
        SizedBox(
            height: 18, child: FittedBox(fit: BoxFit.scaleDown, child: status)),
        const SizedBox(height: 6),
        SizedBox(
          height: 30,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: displayCode == null
                ? Text('— — — —',
                    style: TextStyle(color: t.textMuted, fontSize: 18))
                : Opacity(
                    opacity: valid ? 1 : .45,
                    child: Text(
                      displayCode!,
                      key: const ValueKey('sync_display_pairing_code'),
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 2.5,
                        color: t.textPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
          ),
        ),
      ]),
    );
  }
}

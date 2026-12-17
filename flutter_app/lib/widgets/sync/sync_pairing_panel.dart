import 'dart:async';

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
        tokens: t,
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

/// Isolated 1-second countdown widget so ticking NEVER rebuilds the modal or QR code.
class PairingCountdownText extends StatefulWidget {
  final int Function() remainingMs;
  final bool forceExpired;
  final SyncPaletteTokens tokens;
  final VoidCallback onExpired;

  const PairingCountdownText({
    super.key,
    required this.remainingMs,
    required this.forceExpired,
    required this.tokens,
    required this.onExpired,
  });

  @override
  State<PairingCountdownText> createState() => _PairingCountdownTextState();
}

class _PairingCountdownTextState extends State<PairingCountdownText> {
  Timer? _timer;
  late int _remainingSec;

  @override
  void initState() {
    super.initState();
    _remainingSec = _computeRemainingSec();
    if (!widget.forceExpired && _remainingSec > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final next = _computeRemainingSec();
        if (next != _remainingSec) {
          setState(() => _remainingSec = next);
        }
        if (next <= 0) {
          _timer?.cancel();
          widget.onExpired();
        }
      });
    }
  }

  int _computeRemainingSec() {
    final remMs = widget.remainingMs();
    if (remMs <= 0) return 0;
    return (remMs / 1000).ceil().clamp(0, 300);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expired = widget.forceExpired || _remainingSec <= 0;
    final mm = (_remainingSec ~/ 60).toString().padLeft(2, '0');
    final ss = (_remainingSec % 60).toString().padLeft(2, '0');
    return Text(
      expired ? 'Code expired' : 'Expires in $mm:$ss',
      style: expired
          ? widget.tokens.pairingStatusStyle
              .copyWith(color: widget.tokens.warning)
          : widget.tokens.pairingStatusStyle,
    );
  }
}

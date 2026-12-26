import 'package:flutter/material.dart';

import 'pairing_clipboard_button.dart';
import 'sync_theme.dart';

/// The system host performs the authorized read when nativeAnchor is present.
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
  Widget build(BuildContext context) => PairingClipboardButton(
        tokens: tokens,
        paste: true,
        confirmed: confirmed,
        nativeAnchor: nativeAnchor,
        onPressed: onPaste,
      );
}

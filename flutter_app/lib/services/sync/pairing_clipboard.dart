import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'pairing_clipboard_stub.dart'
    if (dart.library.js_interop) 'pairing_clipboard_web.dart' as platform;

/// The embedded HarmonyOS page can write only the current pairing code.
/// Reading is owned by the visible ArkUI PasteButton, never triggered by Dart.
abstract interface class PairingClipboard {
  static final PairingClipboard? _host = platform.createPairingClipboard();
  @visibleForTesting
  static PairingClipboard? debugHost;
  static PairingClipboard? get host => kDebugMode ? debugHost ?? _host : _host;

  static Future<void> copy(String formattedCode) async {
    final native = host;
    if (native != null) {
      await native.writeCode(formattedCode);
    } else {
      await Clipboard.setData(ClipboardData(text: formattedCode));
    }
  }

  Future<void> writeCode(String formattedCode);

  /// A null callback keeps the same system glyph but suspends authorization.
  void showPaste(
      Rect fraction, bool dark, void Function(String, String)? onResult);
  void hidePaste();
}

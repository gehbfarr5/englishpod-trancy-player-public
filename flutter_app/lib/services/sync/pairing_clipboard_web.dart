import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui' show Rect;

import 'pairing_clipboard.dart';
import 'sync_models.dart';

PairingClipboard? createPairingClipboard() {
  if (Uri.base.origin != 'https://app.englishpod.local') return null;
  return _ArkClipboard();
}

class _ArkClipboard implements PairingClipboard {
  _ArkClipboard() {
    globalContext['__epClipboardResult'] =
        ((JSString id, JSString status, JSString code) {
      final key = id.toDart;
      if (key == _pendingId) {
        final pending = _pending;
        if (pending != null && !pending.isCompleted) {
          pending.complete(status.toDart == 'copied');
        }
      } else if (key.isNotEmpty && key == _pasteId) {
        _pasteHandler?.call(status.toDart, code.toDart);
      }
    }).toJS;
  }

  JSObject get _bridge => globalContext.getProperty<JSObject>('epPairing'.toJS);
  int _sequence = 0;
  String _pendingId = '';
  Completer<bool>? _pending;
  String _pasteId = '';
  Rect? _bounds;
  bool? _dark;
  void Function(String, String)? _pasteHandler;

  @override
  Future<void> writeCode(String formattedCode) async {
    if (_pending != null || normalizePairingCode(formattedCode) == null) {
      throw StateError('Invalid or concurrent copy');
    }
    final request = _pending = Completer<bool>();
    _pendingId = (++_sequence).toString();
    try {
      _bridge.callMethod<JSAny?>(
          'copyPairingCode'.toJS, _pendingId.toJS, formattedCode.toJS);
      if (!await request.future.timeout(const Duration(seconds: 5))) {
        throw StateError('Clipboard write rejected');
      }
    } finally {
      _pendingId = '';
      _pending = null;
    }
  }

  @override
  void showPaste(
      Rect fraction, bool dark, void Function(String, String) onResult) {
    _pasteHandler = onResult;
    if (_bounds == fraction && _dark == dark) return;
    if (_pasteId.isEmpty) _pasteId = (++_sequence).toString();
    _setBounds(_pasteId, fraction, dark);
    _bounds = fraction;
    _dark = dark;
  }

  @override
  void hidePaste() {
    if (_pasteId.isEmpty) return;
    _pasteHandler = null;
    _pasteId = '';
    _bounds = null;
    _setBounds('', Rect.zero, false);
  }

  void _setBounds(String id, Rect r, bool dark) {
    _bridge.callMethodVarArgs<JSAny?>('setPasteBounds'.toJS, [
      id.toJS,
      r.left.toJS,
      r.top.toJS,
      r.width.toJS,
      r.height.toJS,
      dark.toJS,
    ]);
  }
}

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
      Rect fraction, bool dark, void Function(String, String)? onResult) {
    final interactive = onResult != null;
    final changed = interactive != (_pasteHandler != null);
    _pasteHandler = onResult;
    if (!changed && _bounds == fraction && _dark == dark) return;
    // Numeric request IDs are never reused after locking. The display-only
    // marker keeps the native component mounted and cannot receive a result.
    if (_pasteId.isEmpty || changed) {
      _pasteId = interactive ? (++_sequence).toString() : 'display';
    }
    _bounds = _setBounds(_pasteId, fraction, dark) ? fraction : null;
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

  bool _setBounds(String id, Rect r, bool dark) {
    final accepted =
        _bridge.callMethodVarArgs<JSBoolean?>('setPasteBounds'.toJS, [
      id.toJS,
      r.left.toJS,
      r.top.toJS,
      r.width.toJS,
      r.height.toJS,
      dark.toJS,
    ]);
    // Older hosts performed the operation but returned void.
    return accepted?.toDart ?? true;
  }
}

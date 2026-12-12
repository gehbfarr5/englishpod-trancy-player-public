import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'sync_platform_types.dart';

bool get isHarmonyHost {
  final base = Uri.base;
  return base.host == 'app.englishpod.local' ||
      base.queryParameters['epHost'] == 'harmonyos';
}

bool get syncIsWeb => !isHarmonyHost;

void notifyHarmonySyncModalVisible(bool visible) {
  if (isHarmonyHost) {
    // A closed modal invalidates the matching ScanKit request in the host.
    if (!visible) _cancelQrScan?.call();
    // Keep modal visibility separate from playback metadata on the host bridge.
    // ignore: avoid_print
    print('[EP_SYNC_MODAL]${visible ? 'open' : 'closed'}');
  }
}

String detectSyncPlatform({double shortestSide = 0}) =>
    isHarmonyHost ? 'harmonyos' : 'web';

String defaultSyncDeviceName(String platform) {
  if (platform == 'harmonyos') {
    try {
      final name = Uri.base.queryParameters['epDeviceName'] ??
          globalContext.getProperty<JSString?>('__epDeviceName'.toJS)?.toDart;
      return harmonySyncDeviceName(name);
    } catch (_) {
      return 'HarmonyOS device';
    }
  }
  try {
    final nav = globalContext.getProperty<JSObject?>('navigator'.toJS);
    final ua = nav?.getProperty<JSString?>('userAgent'.toJS)?.toDart ?? '';
    return browserSyncDeviceName(ua);
  } catch (_) {
    return 'Web Browser';
  }
}

Future<String> resolveSyncDeviceName(String platform) async => defaultSyncDeviceName(platform);

Future<bool> detectSyncQrCapability() async {
  if (!isHarmonyHost || Uri.base.queryParameters['epQrBridge'] == '0') {
    return false;
  }
  final supported = globalContext.getProperty<JSAny?>('__epCanScanQr'.toJS);
  // Older hosts do not set the optional capability flag.
  return supported == null ||
      (supported.isA<JSBoolean>() && (supported as JSBoolean).toDart);
}

ValueNotifier<HostSafeInsets>? _safeInsetsNotifier;
double _hostTopInset = 0.0;
double _hostBottomInset = 0.0;
bool _safeInsetListenersAttached = false;

double _sanitizeInset(double? v) {
  if (v == null || v.isNaN || !v.isFinite || v <= 0.0) return 0.0;
  return v.clamp(0.0, 120.0).toDouble();
}

HostSafeInsets _readCssSafeInsets() {
  try {
    final doc = globalContext.getProperty<JSObject?>('document'.toJS);
    final docEl = doc?.getProperty<JSObject?>('documentElement'.toJS);
    if (docEl == null) return (top: 0.0, bottom: 0.0);
    final cs = globalContext.callMethod<JSObject?>(
      'getComputedStyle'.toJS,
      docEl,
    );
    if (cs == null) return (top: 0.0, bottom: 0.0);
    double readProp(String prop) {
      final raw = cs.callMethod<JSString?>('getPropertyValue'.toJS, prop.toJS);
      final parsed = globalContext.callMethod<JSNumber?>(
        'parseFloat'.toJS,
        (raw?.toDart ?? '0').toJS,
      );
      return _sanitizeInset(parsed?.toDartDouble);
    }

    return (top: readProp('--ep-sat'), bottom: readProp('--ep-sab'));
  } catch (_) {
    return (top: 0.0, bottom: 0.0);
  }
}

HostSafeInsets _computeEffectiveInsets() {
  final css = _readCssSafeInsets();
  return (
    top: math.max(_hostTopInset, css.top),
    bottom: math.max(_hostBottomInset, css.bottom),
  );
}

void _refreshSafeInsets() {
  final notifier = _safeInsetsNotifier;
  if (notifier == null) return;
  final next = _computeEffectiveInsets();
  if (notifier.value != next) {
    notifier.value = next;
  }
}

ValueListenable<HostSafeInsets> get hostSafeAreaInsets {
  if (_safeInsetsNotifier != null) return _safeInsetsNotifier!;
  final qp = Uri.base.queryParameters;
  final urlTop = _sanitizeInset(double.tryParse(qp['topInset'] ?? ''));
  final urlBottom = _sanitizeInset(double.tryParse(qp['bottomInset'] ?? ''));
  _hostTopInset =
      isHarmonyHost ? (urlTop > 0.0 ? urlTop : 38.0) : urlTop;
  _hostBottomInset =
      isHarmonyHost ? (urlBottom > 0.0 ? urlBottom : 18.0) : urlBottom;

  _safeInsetsNotifier = ValueNotifier<HostSafeInsets>(_computeEffectiveInsets());

  if (!_safeInsetListenersAttached) {
    _safeInsetListenersAttached = true;
    try {
      globalContext['__epUpdateSafeInsets'] =
          ((JSNumber top, JSNumber bottom) {
        final nextTop = _sanitizeInset(top.toDartDouble);
        final nextBottom = _sanitizeInset(bottom.toDartDouble);
        if (nextTop > 0.0 || !isHarmonyHost) {
          _hostTopInset = nextTop;
        }
        if (nextBottom > 0.0 || !isHarmonyHost) {
          _hostBottomInset = nextBottom;
        }
        _refreshSafeInsets();
      }).toJS;

      globalContext.callMethod<JSAny?>(
        'addEventListener'.toJS,
        'resize'.toJS,
        ((JSAny? _) {
          _refreshSafeInsets();
        }).toJS,
      );
    } catch (_) {
      // Ignore in restricted JS contexts.
    }
  }
  return _safeInsetsNotifier!;
}

String resolveDefaultSyncBaseUrl() {
  const configured = String.fromEnvironment('EP_SYNC_API_BASE', defaultValue: '');
  if (configured.isNotEmpty) {
    return configured.endsWith('/')
        ? configured.substring(0, configured.length - 1)
        : configured;
  }
  if (isHarmonyHost) {
    return kDefaultSyncApiBase;
  }
  final base = Uri.base;
  if (base.scheme == 'http' || base.scheme == 'https') {
    final resolved = base.resolve('/api/sync/v1').toString();
    return resolved.endsWith('/')
        ? resolved.substring(0, resolved.length - 1)
        : resolved;
  }
  return '';
}

void Function()? _cancelQrScan;
int _qrScanSequence = 0;

Future<QrScanResult> invokePlatformQrScanner() async {
  if (!isHarmonyHost || Uri.base.queryParameters['epQrBridge'] == '0') {
    return const QrScanResult(status: QrScanStatus.unavailable);
  }
  if (_cancelQrScan != null) {
    return const QrScanResult(status: QrScanStatus.error);
  }
  // Older ArkWeb shells only return (status, payload). New shells advertise
  // the third argument so an old or untagged result cannot claim a new scan.
  final scanId = Uri.base.queryParameters['epQrBridge'] == '2'
      ? '${DateTime.now().microsecondsSinceEpoch}-${++_qrScanSequence}'
      : null;
  final completer = Completer<QrScanResult>();
  const failure = QrScanResult(status: QrScanStatus.error);

  void finish(QrScanResult result) {
    if (completer.isCompleted) return;
    _cancelQrScan = null;
    globalContext['__epOnQrScanResult'] = null;
    completer.complete(result);
  }

  _cancelQrScan = () {
    if (scanId != null) {
      finish(const QrScanResult(status: QrScanStatus.cancelled));
    }
  };

  void receive(JSAny? status, JSAny? payload, [JSAny? id]) {
    if (id != null && !id.isA<JSString>()) return;
    if ((id as JSString?)?.toDart != scanId) return;
    if (!status.isA<JSString>() || !payload.isA<JSString>()) {
      finish(failure);
      return;
    }
    final text = (payload as JSString).toDart.trim();
    finish(switch ((status as JSString).toDart) {
      'success' when text.isNotEmpty =>
        QrScanResult(status: QrScanStatus.success, payload: text),
      'permission_denied' =>
        const QrScanResult(status: QrScanStatus.permissionDenied),
      'cancelled' => const QrScanResult(status: QrScanStatus.cancelled),
      _ => failure,
    });
  }

  try {
    globalContext['__epOnQrScanResult'] = receive.toJS;
    final consoleObj = globalContext.getProperty<JSObject>('console'.toJS);
    final idField = scanId == null ? '' : ',"scanId":"$scanId"';
    consoleObj.callMethod<JSAny?>(
      'log'.toJS,
      '[EP_BRIDGE]{"action":"scanQr"$idField}'.toJS,
    );
  } catch (_) {
    finish(failure);
  }

  return completer.future.timeout(
    const Duration(seconds: 120),
    onTimeout: () {
      // A legacy shell can only be safely reused after its outstanding
      // callback has drained. The timed-out caller never gets that result.
      const timeout = QrScanResult(status: QrScanStatus.timedOut);
      if (scanId != null) finish(timeout);
      return timeout;
    },
  );
}

Future<String?> invokeNativeQrScanner() async {
  final res = await invokePlatformQrScanner();
  return res.status == QrScanStatus.success ? res.payload : null;
}

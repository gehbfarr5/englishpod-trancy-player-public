// flutter test --platform chrome test/sync_harmony_qr_web_test.dart
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:englishpod_trancy/services/sync/sync_platform_types.dart';
import 'package:englishpod_trancy/services/sync/sync_platform_web.dart';
import 'package:flutter_test/flutter_test.dart';

const _callback = '__epOnQrScanResult';

void main() {
  final history = globalContext.getProperty<JSObject>('history'.toJS);
  final console = globalContext.getProperty<JSObject>('console'.toJS);
  final initialUrl = Uri.base;
  final log = console.getProperty<JSFunction>('log'.toJS);
  final requests = <String?>[];
  void replaceUrl(String url) {
    history.callMethod<JSAny?>(
        'replaceState'.toJS, JSObject(), ''.toJS, url.toJS);
  }

  void reply(String status, String payload, [String? id]) {
    if (id == null) {
      globalContext.callMethod<JSAny?>(
          _callback.toJS, status.toJS, payload.toJS);
    } else {
      globalContext.callMethod<JSAny?>(
        _callback.toJS,
        status.toJS,
        payload.toJS,
        id.toJS,
      );
    }
  }

  setUp(() {
    requests.clear();
    replaceUrl('?epHost=harmonyos&epQrBridge=2');
    console['log'] = ((JSString text) {
      const prefix = '[EP_BRIDGE]';
      if (!text.toDart.startsWith(prefix)) return;
      final value = jsonDecode(text.toDart.substring(prefix.length)) as Map;
      requests.add(value['scanId'] as String?);
    }).toJS;
  });
  tearDown(() {
    console['log'] = log;
    replaceUrl(initialUrl.toString());
  });

  test('only a Harmony host may supply the sync device model', () async {
    replaceUrl('?epHost=web&epDeviceName=Legacy');
    expect(await resolveSyncDeviceName(detectSyncPlatform()), 'Web');
    replaceUrl('?epHost=harmonyos&epDeviceName=HUAWEI%20Pura%20X');
    expect(await resolveSyncDeviceName(detectSyncPlatform()), 'HUAWEI Pura X');
  });

  test('ordinary Web and hosts without ScanKit never dispatch a scan',
      () async {
    for (final url in ['?epHost=web', '?epHost=harmonyos&epQrBridge=0']) {
      replaceUrl(url);
      expect(await detectSyncQrCapability(), isFalse);
      expect(
          (await invokePlatformQrScanner()).status, QrScanStatus.unavailable);
    }
    expect(requests, isEmpty);
  });

  test('only explicit cancellation is silent', () async {
    expect(await detectSyncQrCapability(), isTrue);
    for (final pair in {
      'success': QrScanStatus.error,
      'error': QrScanStatus.error,
      'unexpected': QrScanStatus.error,
      'permission_denied': QrScanStatus.permissionDenied,
      'cancelled': QrScanStatus.cancelled,
    }.entries) {
      final result = invokePlatformQrScanner();
      reply(pair.key, '  ', requests.last!);
      expect((await result).status, pair.value);
      expect(globalContext.getProperty<JSAny?>(_callback.toJS), isNull);
    }
  });

  test('closing the sheet releases the scanner for the next sheet', () async {
    final first = invokePlatformQrScanner();
    final oldId = requests.single!;
    notifyHarmonySyncModalVisible(false);
    expect((await first).status, QrScanStatus.cancelled);
    notifyHarmonySyncModalVisible(true);
    final next = invokePlatformQrScanner();
    reply('success', 'OLD', oldId);
    reply('success', 'NEW', requests.last!);
    expect((await next).payload, 'NEW');
  });

  testWidgets('late or untagged results cannot claim a retry', (tester) async {
    final first = invokePlatformQrScanner();
    final firstId = requests.single!;
    expect((await invokePlatformQrScanner()).status, QrScanStatus.error);
    expect(requests, hasLength(1));
    await tester.pump(const Duration(seconds: 121));
    expect((await first).status, QrScanStatus.timedOut);
    final next = invokePlatformQrScanner();
    final nextId = requests.last!;
    expect(nextId, isNot(firstId));
    reply('success', 'OLD', firstId);
    reply('cancelled', '');
    reply('success', '  K7M9P2XR  ', nextId);
    expect((await next).payload, 'K7M9P2XR');
  });

  testWidgets('legacy timeout drains its own callback before retry',
      (tester) async {
    replaceUrl('?epHost=harmonyos');
    final first = invokePlatformQrScanner();
    await tester.pump(const Duration(seconds: 121));
    expect((await first).status, QrScanStatus.timedOut);
    expect((await invokePlatformQrScanner()).status, QrScanStatus.error);
    expect(requests, [null]);
    reply('success', 'OLD');
    final next = invokePlatformQrScanner();
    reply('success', 'K7M9P2XR');
    expect((await next).payload, 'K7M9P2XR');
  });
}

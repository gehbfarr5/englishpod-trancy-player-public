import 'package:englishpod_trancy/services/sync/sync_presentation.dart';
import 'package:englishpod_trancy/services/sync/sync_platform_types.dart';
import 'package:englishpod_trancy/services/sync/sync_platform_native.dart' as native;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('five platform marks preserve canonical enums', () {
    expect(['web','ios','ipad','android','harmonyos','wechat'].map(syncPlatformIcon),
      ['web','apple','apple','android','harmonyos','miniprogram']);
  });
  test('Harmony mark recognizes legacy host identifiers', () {
    for (final id in ['HarmonyOS', 'hmos', 'ohos', ' harmony ']) {
      expect(syncPlatformIcon(id), 'harmonyos');
    }
    expect(syncPlatformIcon('web'), 'web');
  });

  test('native QR channel distinguishes cancellation, denial and payload', () async {
    const channel = MethodChannel('com.englishpod.trancy/qr_scanner');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'scanQrCode');
      return 'epsync://v1/pair?c=K7M9P2XR';
    });
    final read = await native.invokePlatformQrScanner();
    expect(read.status, QrScanStatus.success);
    expect(read.payload, 'epsync://v1/pair?c=K7M9P2XR');
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    expect((await native.invokePlatformQrScanner()).status, QrScanStatus.cancelled);
    messenger.setMockMethodCallHandler(channel,
        (call) async => throw PlatformException(code: 'CAMERA_PERMISSION_DENIED'));
    expect((await native.invokePlatformQrScanner()).status, QrScanStatus.permissionDenied);
    messenger.setMockMethodCallHandler(channel,
        (call) async => throw PlatformException(code: 'CAMERA_UNAVAILABLE'));
    expect((await native.invokePlatformQrScanner()).status, QrScanStatus.unavailable);
    messenger.setMockMethodCallHandler(channel,
        (call) async => throw PlatformException(code: 'SCAN_FAILED'));
    expect((await native.invokePlatformQrScanner()).status, QrScanStatus.error);
    messenger.setMockMethodCallHandler(channel, null);
    expect((await native.invokePlatformQrScanner()).status, QrScanStatus.unavailable);
  });

  test('only Web and Mini Program use fixed platform labels', () {
    expect(fixedSyncDeviceName('web'), 'Web');
    expect(fixedSyncDeviceName('  WeChat '), 'Mini Program');
    for (final platform in ['ios', 'ipad', 'android', 'harmonyos', null]) {
      expect(fixedSyncDeviceName(platform), isNull);
    }
  });

  test('native names are sanitized and unknown models fall back', () {
    expect(sanitizeSyncDisplayName('unknown', 'iPhone'), 'iPhone');
    expect(sanitizeSyncDisplayName('  My <iPhone>  ', 'iPhone'), 'My iPhone');
    expect(harmonySyncDeviceName('  HUAWEI Pura X  '), 'HUAWEI Pura X');
    expect(harmonySyncDeviceName('unknown'), 'HarmonyOS device');
  });
  test('scanner capability requires a working native bridge', () async {
    const channel = MethodChannel('com.englishpod.trancy/qr_scanner');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, null);
    expect(await native.detectSyncQrCapability(), isFalse);
    messenger.setMockMethodCallHandler(channel, (call) async => true);
    expect(await native.detectSyncQrCapability(), isTrue);
    messenger.setMockMethodCallHandler(channel, (call) async => false);
    expect(await native.detectSyncQrCapability(), isFalse);
    messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'FAILED'));
    await expectLater(native.detectSyncQrCapability(), throwsA(isA<PlatformException>()));
  });
}

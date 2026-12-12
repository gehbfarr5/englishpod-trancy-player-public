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
  test('browser identity is coarse and unknown model falls back', () {
    expect(browserSyncDeviceName('Mozilla Macintosh Safari/123'), 'Safari on Mac');
    expect(browserSyncDeviceName('Mozilla Tesla Chrome/123 Safari/123'), 'Chrome on Tesla');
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

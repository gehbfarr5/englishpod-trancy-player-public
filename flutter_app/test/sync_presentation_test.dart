import 'package:englishpod_trancy/services/sync/sync_presentation.dart';
import 'package:englishpod_trancy/services/sync/sync_platform_types.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('five platform marks preserve canonical enums', () {
    expect(['web','ios','ipad','android','harmonyos','wechat'].map(syncPlatformIcon),
      ['web','apple','apple','android','harmonyos','miniprogram']);
  });
  test('browser identity is coarse and unknown model falls back', () {
    expect(browserSyncDeviceName('Mozilla Macintosh Safari/123'), 'Safari on Mac');
    expect(browserSyncDeviceName('Mozilla Tesla Chrome/123 Safari/123'), 'Chrome on Tesla');
    expect(sanitizeSyncDisplayName('unknown', 'iPhone'), 'iPhone');
    expect(sanitizeSyncDisplayName('  My <iPhone>  ', 'iPhone'), 'My iPhone');
  });
}

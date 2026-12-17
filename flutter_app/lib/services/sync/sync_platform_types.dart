enum QrScanStatus {
  success,
  cancelled,
  timedOut,
  permissionDenied,
  unavailable,
  error,
}

class QrScanResult {
  final QrScanStatus status;
  final String? payload;
  final String? message;

  const QrScanResult({
    required this.status,
    this.payload,
    this.message,
  });
}

typedef HostSafeInsets = ({double top, double bottom});

const String kDefaultSyncApiBase = 'https://43.155.232.185:8888/api/sync/v1';

String sanitizeSyncDisplayName(String? raw, String fallback) {
  final clean = (raw ?? '').replaceAll(RegExp(r'[\x00-\x1f\x7f<>&"\x27]'), '').trim().replaceAll(RegExp(r'\s+'), ' ');
  if (clean.isEmpty || clean.toLowerCase() == 'unknown') return fallback;
  return String.fromCharCodes(clean.runes.take(32)).trim();
}

/// Only exact, platform-specific defaults are eligible. Never use prefix
/// matching: names such as "iPhone for work" must survive an upgrade.
const _deviceDefaults = <String, Set<String>>{
  'harmonyos': {'harmonyos', 'harmonyos device'},
  'ios': {'ios', 'ios device', 'iphone'},
  'ipad': {'ios', 'ios device', 'ipad', 'ipados'},
  'android': {'android', 'android device'},
};

bool hasDeviceModelPlatform(String platform) =>
    _deviceDefaults.containsKey(platform);

bool isDefaultDeviceLabel(String platform, String name) {
  final defaults = _deviceDefaults[platform];
  if (defaults == null) return false;
  final value = name.trim().toLowerCase();
  return value.isEmpty ||
      value == 'englishpod device' ||
      defaults.contains(value);
}

/// The native host supplies a public model name, never a hardware identifier.
String harmonySyncDeviceName(String? nativeModel) =>
    sanitizeSyncDisplayName(nativeModel, 'HarmonyOS device');

String browserSyncDeviceName(String ua) {
  final lower = ua.toLowerCase();
  final browser = lower.contains('edg/') ? 'Edge'
      : lower.contains('firefox/') || lower.contains('fxios/') ? 'Firefox'
      : lower.contains('chrome/') || lower.contains('crios/') ? 'Chrome'
      : lower.contains('safari/') ? 'Safari' : 'Browser';
  final host = lower.contains('tesla') ? 'Tesla'
      : lower.contains('ipad') ? 'iPad'
      : lower.contains('iphone') ? 'iPhone'
      : lower.contains('android') ? 'Android'
      : lower.contains('windows') ? 'Windows'
      : lower.contains('macintosh') || lower.contains('mac os') ? 'Mac'
      : lower.contains('linux') ? 'Linux' : '';
  return sanitizeSyncDisplayName(host.isEmpty ? browser : '$browser on $host', 'Web Browser');
}

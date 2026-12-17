import 'dart:async';

/// Use exact seconds when the current Podcast clock is available. A Dialogue
/// clock must never be passed in place of the saved Podcast percentage.
int libraryPodcastPercent({
  required int savedPercent,
  required double? liveSeconds,
  required double durationSeconds,
}) {
  if (liveSeconds == null || durationSeconds <= 1) return savedPercent;
  if (liveSeconds < 3) return 0;
  return (liveSeconds / durationSeconds * 100).floor().clamp(0, 100);
}

/// Coordinates one loaded audio source. Accepted checkpoints are persisted in
/// the lesson map immediately; only repositioning the live decoder is deferred.
class NativeResume {
  int _source = 0;
  int? _pendingMs;
  Future<bool>? _alignment;
  bool _hasLocalChange = false;

  int? get pendingMs => _pendingMs;
  bool get aligning => _alignment != null;
  bool get hasLocalChange => _hasLocalChange;

  void resetSource() {
    ++_source;
    _alignment = null;
    _pendingMs = null;
    _hasLocalChange = false;
  }

  void acceptRemote(int milliseconds) {
    _pendingMs = milliseconds;
    _hasLocalChange = false;
  }

  void recordLocalChange() {
    _pendingMs = null;
    _hasLocalChange = true;
  }

  void didFlush() => _hasLocalChange = false;

  /// UI, media controls and synchronization share one serialized seek. A
  /// second remote change during the await replaces the target before play.
  Future<bool> align({
    required bool Function() canSeek,
    required Future<void> Function(int milliseconds) seek,
    required void Function(int milliseconds) onAligned,
  }) {
    final source = _source;
    return _alignment ??= Future<bool>.microtask(() async {
      try {
        while (source == _source && _pendingMs != null) {
          if (!canSeek()) return false;
          final target = _pendingMs!;
          await seek(target);
          if (source != _source || !canSeek()) return false;
          if (target != _pendingMs) continue;
          onAligned(target);
          _pendingMs = null;
        }
        return source == _source;
      } finally {
        if (source == _source) _alignment = null;
      }
    });
  }
}

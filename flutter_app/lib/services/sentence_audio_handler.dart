import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';

/// Custom AudioHandler that intercepts lock-screen / Bluetooth headphone
/// "Previous Track" and "Next Track" buttons and routes them directly to
/// "Previous Sentence" and "Next Sentence" in the active EnglishPod transcript.
class SentenceAudioHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayer player;
  Future<void> Function()? onPlay;
  Future<void> Function()? onPause;
  Future<void> Function(Duration)? onSeek;
  void Function()? onSkipToPreviousSentence;
  void Function()? onSkipToNextSentence;
  Uri? _defaultArtUri;
  StreamSubscription<PlaybackState>? _playbackEventSub;

  SentenceAudioHandler(this.player) {
    _playbackEventSub = player.playbackEventStream
        .map(_transformEvent)
        .listen(playbackState.add, onError: playbackState.addError);
  }

  Future<void> dispose() async {
    await _playbackEventSub?.cancel();
    _playbackEventSub = null;
  }

  void setDefaultArtUri(Uri? artUri) {
    if (_defaultArtUri == artUri) return;
    _defaultArtUri = artUri;
    final current = mediaItem.valueOrNull;
    if (current != null && current.artUri != artUri) {
      mediaItem.add(current.copyWith(artUri: artUri));
    }
  }

  void updateCurrentMediaItem({
    String? id,
    required String title,
    required String subtitle,
    Duration? duration,
    Uri? artUri,
  }) {
    final effectiveArt = artUri ?? _defaultArtUri;
    mediaItem.add(
      MediaItem(
        id: id ?? title,
        album: 'EnglishPod',
        title: title,
        artist: subtitle,
        duration: duration,
        artUri: effectiveArt,
      ),
    );
  }

  @override
  Future<void> play() => onPlay?.call() ?? player.play();

  @override
  Future<void> pause() => onPause?.call() ?? player.pause();

  @override
  Future<void> seek(Duration position) =>
      onSeek?.call(position) ?? player.seek(position);

  @override
  Future<void> stop() => player.stop();

  @override
  Future<void> skipToPrevious() async {
    onSkipToPreviousSentence?.call();
  }

  @override
  Future<void> skipToNext() async {
    onSkipToNextSentence?.call();
  }

  PlaybackState _transformEvent(PlaybackEvent event) {
    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (player.playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.skipToPrevious,
        MediaAction.skipToNext,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: const {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[player.processingState]!,
      playing: player.playing,
      updatePosition: player.position,
      bufferedPosition: player.bufferedPosition,
      speed: player.speed,
      queueIndex: event.currentIndex,
    );
  }
}

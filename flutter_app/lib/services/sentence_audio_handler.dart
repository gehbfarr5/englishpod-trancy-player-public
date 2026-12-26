import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';

/// just_audio can stay in buffering after a pause or a paused seek.
/// Leave the decoder alone, but keep Play available on both the player
/// and system controls. A source that is still loading remains loading.
ProcessingState transportProcessingState(PlayerState state) {
  if (!state.playing && state.processingState == ProcessingState.buffering) {
    return ProcessingState.ready;
  }
  return state.processingState;
}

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
    final state = PlayerState(player.playing, player.processingState);
    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (state.playing) MediaControl.pause else MediaControl.play,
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
      }[transportProcessingState(state)]!,
      playing: state.playing,
      updatePosition: player.position,
      bufferedPosition: player.bufferedPosition,
      speed: player.speed,
      queueIndex: event.currentIndex,
    );
  }
}

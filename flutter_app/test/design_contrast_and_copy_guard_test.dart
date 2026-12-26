import 'dart:io';
import 'dart:math' as math;

import 'package:englishpod_trancy/main.dart' show AppPalette;
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/playback_contract_policy.dart';
import 'package:englishpod_trancy/services/transcript_navigation.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:englishpod_trancy/widgets/sync/sync_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrastRatio(Color fg, Color bg) {
  final blended = Color.alphaBlend(fg, bg);
  final l1 = blended.computeLuminance();
  final l2 = bg.computeLuminance();
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

class _StubAudio implements ContractAudio {
  void Function(double)? _onPos;
  void Function()? _onEnd;
  void Function(Object)? _onErr;
  double pos = 0;
  bool playing = false;

  @override
  Future<void> dispose() async {}

  @override
  Future<double> load(LessonDetail lesson, String track) async => 100;

  @override
  set onEnded(void Function() callback) => _onEnd = callback;

  @override
  set onError(void Function(Object) callback) => _onErr = callback;

  @override
  set onPosition(void Function(double) callback) => _onPos = callback;

  @override
  Future<void> pause() async {
    playing = false;
  }

  @override
  Future<void> play() async {
    playing = true;
  }

  @override
  Future<void> seek(double seconds) async {
    pos = seconds;
  }

  @override
  Future<void> speed(double value) async {}

  void emitPos(double seconds) => _onPos?.call(seconds);
  void emitEnd() => _onEnd?.call();
  void emitErr(Object err) => _onErr?.call(err);
}

LessonDetail _lessonDetail(String id) => LessonDetail.fromJson({
      'lesson_id': id,
      'lesson_number': int.tryParse(id) ?? 1,
      'title': 'Lesson $id',
      'level': 'Elementary',
      'audio': {'pb': 'pb.mp3', 'dg': 'dg.mp3'},
      'tracks': {
        'pb': [
          {'id': 0, 'text': 'Hello world.', 'start': 0, 'end': 10},
          {'id': 1, 'text': 'Second line.', 'start': 10, 'end': 20},
        ],
        'dg': [
          {'id': 0, 'text': 'Dialogue line.', 'start': 0, 'end': 15},
        ],
      },
      'vocabulary': const [],
    });

SyncPaletteTokens _tokensFor(AppPalette p) => SyncPaletteTokens.fromColors(
      isDark: p.isDark,
      bgWell: p.bgWell,
      deckBg: p.deckBg,
      deckBorder: p.deckBorder,
      surface1: p.surface1,
      surface2: p.surface2,
      surface3: p.surface3,
      surfaceInset: p.surfaceInset,
      border: p.border,
      metroOutline: p.metroOutline,
      textPrimary: p.textPrimary,
      textPassed: p.textPassed,
      textUpcoming: p.textUpcoming,
      accent: p.accent,
      accentText: p.accentText,
      accentFg: p.accentFg,
      accentSoft: p.accentSoft,
    );

void main() {
  group('Text contrast and playback accent', () {
    test('dark palette meets readable contrast thresholds', () {
      const p = AppPalette.dark;
      expect(_contrastRatio(p.textPrimary, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textPassed, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textUpcoming, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.accentText, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.accentFg, p.accentText), greaterThanOrEqualTo(4.5));
      expect(p.accent, const Color(0xFF1ED760));
      expect(p.accentText, p.accent);
      expect(p.vocabHlActive, p.accent);
      final t = _tokensFor(p);
      expect(t.accentText, t.accent);
      expect(_contrastRatio(t.textSecondary, t.surfaceMuted), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(t.warning, t.dialogBg), greaterThanOrEqualTo(4.5));
    });

    test('paper uses readable body text and the playback accent for controls', () {
      const p = AppPalette.paper;
      expect(_contrastRatio(p.textPrimary, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textPassed, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textUpcoming, p.bgWell), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(p.textUpcoming, p.surface1), greaterThanOrEqualTo(4.5));
      expect(p.accent, const Color(0xFFCC785C));
      expect(p.accentText, p.accent);
      expect(p.vocabHlActive, p.accent);
      // Paper uses the specified white-on-terracotta combination (~3.28:1).
      // This control check does not establish AA for small labels.
      expect(_contrastRatio(p.accent, p.surface1), greaterThanOrEqualTo(3.0));
      expect(_contrastRatio(p.accentFg, p.accent), greaterThanOrEqualTo(3.0));
      final t = _tokensFor(p);
      expect(t.accentText, t.accent);
      expect(_contrastRatio(t.textSecondary, t.surfaceMuted), greaterThanOrEqualTo(4.5));
      expect(_contrastRatio(t.warning, t.dialogBg), greaterThanOrEqualTo(4.5));
    });
  });

  group('E4 copy and English-only SyncEngine guard', () {
    test('sync_modal.dart uses standardized E4 strings', () {
      final src = File('lib/widgets/sync/sync_modal.dart').readAsStringSync();
      expect(src, contains("'Merge devices?'"));
      expect(src, contains("'Syncing…'"));
      expect(src, contains("'Sync pending.'"));
      expect(src, contains("'Waiting for a device…'"));
      expect(src, contains("'0, O, 1, I, L excluded'"));
    });

    test('sync_engine.dart contains no CJK status/error strings', () {
      final src = File('lib/services/sync/sync_engine.dart').readAsStringSync();
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(src), isFalse);
    });
  });

  group('WEB-01 / MOB-01 / MOB-03 / MOB-11 / WEB-13 contract guards', () {
    test('WEB-01 continueListening inherits playing/paused state', () {
      final paused = PlaybackContractPolicy.evaluateTransition(
        intent: CourseEntryIntent.continueListening,
        currentLessonId: '0001',
        targetLessonId: '0001',
        currentTrack: 'pb',
        lessonIdOrder: const ['0001', '0002'],
        isCurrentlyPlaying: false,
        isTargetCompleted: false,
        savedPbSec: 20,
        savedDgSec: 0,
        pbDurationSec: 120,
        dgDurationSec: 60,
      );
      expect(paused.requestPlay, isFalse);

      final playing = PlaybackContractPolicy.evaluateTransition(
        intent: CourseEntryIntent.continueListening,
        currentLessonId: '0001',
        targetLessonId: '0001',
        currentTrack: 'pb',
        lessonIdOrder: const ['0001', '0002'],
        isCurrentlyPlaying: true,
        isTargetCompleted: false,
        savedPbSec: 20,
        savedDgSec: 0,
        pbDurationSec: 120,
        dgDurationSec: 60,
      );
      expect(playing.requestPlay, isTrue);
    });

    test('WEB-01 EntryIntent.resume with requestPlay false stays paused even after stale wantsPlay', () async {
      final audio = _StubAudio();
      final p = ContractPlayer(
        audioFactory: () => audio,
        readLesson: (id) async => _lessonDetail(id),
        write: (_) async {},
      );
      p.lessons = [
        LessonSummary.fromJson({'lesson_id': '0001', 'lesson_number': 1, 'title': 'One', 'level': 'Elementary'}),
        LessonSummary.fromJson({'lesson_id': '0002', 'lesson_number': 2, 'title': 'Two', 'level': 'Elementary'}),
      ];
      await p.open('0001', EntryIntent.preload);
      p.wantsPlay = true;
      p.playing = false;
      await p.open('0002', EntryIntent.resume, requestPlay: false);
      expect(p.wantsPlay, isFalse);
      expect(p.playing, isFalse);
      p.dispose();
    });

    test('WEB-13 naturalEnd avoids duplicate identical complete commit after 95% tick', () async {
      final audio = _StubAudio();
      final triggers = <String>[];
      final p = ContractPlayer(
        audioFactory: () => audio,
        readLesson: (id) async => _lessonDetail(id),
        write: (_) async {},
      );
      p.onSyncCommit = (id, track, pos, dur, completed, trigger) {
        if (trigger == 'complete') triggers.add('$id:$track:$completed');
      };
      p.lessons = [
        LessonSummary.fromJson({'lesson_id': '0001', 'lesson_number': 1, 'title': 'One', 'level': 'Elementary'}),
      ];
      await p.open('0001', EntryIntent.library, requestPlay: true);
      p.tick(10);
      p.tick(96);
      await p.naturalEnd();
      expect(triggers, equals(['0001:pb:true']));
      p.dispose();
    });

    test('MOB-01 manualPrev/manualNext inherit active track & play state at 00:00 while autoNext forces pb & play', () {
      final manual = PlaybackContractPolicy.evaluateTransition(
        intent: CourseEntryIntent.manualNext,
        currentLessonId: '0001',
        targetLessonId: '',
        currentTrack: 'dg',
        lessonIdOrder: const ['0001', '0002'],
        isCurrentlyPlaying: false,
        isTargetCompleted: false,
        savedPbSec: 40,
        savedDgSec: 25,
        pbDurationSec: 120,
        dgDurationSec: 60,
      );
      expect(manual.targetLessonId, '0002');
      expect(manual.targetTrack, 'dg');
      expect(manual.targetPositionSec, 0.0);
      expect(manual.requestPlay, isFalse);

      final auto = PlaybackContractPolicy.evaluateTransition(
        intent: CourseEntryIntent.autoNext,
        currentLessonId: '0001',
        targetLessonId: '',
        currentTrack: 'dg',
        lessonIdOrder: const ['0001', '0002'],
        isCurrentlyPlaying: false,
        isTargetCompleted: false,
        savedPbSec: 40,
        savedDgSec: 25,
        pbDurationSec: 120,
        dgDurationSec: 60,
      );
      expect(auto.targetTrack, 'pb');
      expect(auto.targetPositionSec, 0.0);
      expect(auto.requestPlay, isTrue);
    });

    test('MOB-03 loop toggles are strictly mutually exclusive', () {
      final p = ContractPlayer(
        audioFactory: _StubAudio.new,
        readLesson: (id) async => _lessonDetail(id),
        write: (_) async {},
      );
      p.toggleSentenceLoop();
      expect(p.sentenceLoop, isTrue);
      expect(p.trackLoop, isFalse);
      p.toggleTrackLoop();
      expect(p.sentenceLoop, isFalse);
      expect(p.trackLoop, isTrue);
      p.toggleSentenceLoop();
      expect(p.sentenceLoop, isTrue);
      expect(p.trackLoop, isFalse);
      p.dispose();
    });

    test('MOB-11 transcript boundary navigation returns null when boundary is a section', () {
      final segs = [
        TranscriptSegment.fromJson({'id': 0, 'text': 'INTRO', 'start': 0, 'end': 1, 'is_section': true}),
        TranscriptSegment.fromJson({'id': 1, 'text': 'Spoken line', 'start': 1, 'end': 5}),
        TranscriptSegment.fromJson({'id': 2, 'text': 'OUTRO', 'start': 5, 'end': 6, 'is_section': true}),
      ];
      expect(previousTranscriptSegmentIndex(segs, 1), isNull);
      expect(nextTranscriptSegmentIndex(segs, 1), isNull);
    });
  });

  group('HMOS-10 vocab sentence dedup guard', () {
    test('main.dart deduplicates normalized sentences across both pb and dg loops', () {
      final src = File('lib/main.dart').readAsStringSync();
      expect(src, contains('final Set<String> seen = {};'));
      expect(src, contains('if (seen.add(norm(seg.text)))'));
    });
  });
}

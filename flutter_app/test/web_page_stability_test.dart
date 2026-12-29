import 'dart:async';

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show FakeAudio, detail, make;

void main() {
  Future<void> home(WidgetTester tester, ContractPlayer player,
      {Size size = const Size(390, 844)}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: ImmersivePlayerScreen(
        webPlayer: player,
        initialPreference: AppThemePreference.light,
      ),
    ));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  }

  final hero = find.byKey(const ValueKey('web_audio_hero'));
  final reading = find.byKey(const ValueKey('web_reading_area'));
  final first = find.text('Sentence 0', findRichText: true);
  Finder card(String id) => find.byKey(ValueKey('course_card_$id'));

  for (final size in [const Size(390, 844), const Size(773, 601)]) {
    testWidgets(
        'Web first cue stays at its inset across immersion and pause $size',
        (t) async {
      final player = make();
      await home(t, player, size: size);
      await t.tap(card('0001'));
      await t.pumpAndSettle();
      expect(player.playing, isTrue);
      double inset() => t.getTopLeft(first).dy - t.getTopLeft(reading).dy;
      final initial = inset();
      final buttonRect = t.getRect(hero);
      Future<void> checkFrames() async {
        // A settled-only assertion misses the jump followed by a spring back.
        for (var i = 0; i < 42; i++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(inset(), closeTo(initial, 0.5), reason: 'frame $i');
          expect(t.getRect(hero), buttonRect, reason: 'frame $i');
        }
      }

      for (var repeat = 0; repeat < 2; repeat++) {
        await t.pump(const Duration(seconds: 4));
        expect(t.getTopLeft(reading).dy, 0);
        await checkFrames();
        expect(find.byTooltip('More'), findsNothing);
        final finger = await t.startGesture(buttonRect.center);
        await t.pump(const Duration(milliseconds: 50));
        expect(t.getRect(hero), buttonRect);
        expect(t.getTopLeft(reading).dy, 0);
        await finger.up();
        await t.pump();
        expect(t.getRect(hero), buttonRect);
        expect(player.playing, isFalse);
        expect(t.getTopLeft(reading).dy, 60);
        await checkFrames();
        await t.tap(hero);
        await t.pump();
        expect(player.playing, isTrue);
        await checkFrames();
      }
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final size in [const Size(390, 844), const Size(1256, 706)]) {
    testWidgets(
        'Web same lesson enters at the same position from both cards $size',
        (t) async {
      final player = make();
      await home(t, player, size: size);
      final live = find.byKey(const ValueKey('top_live_card_0001'));
      final library = find.text('Library').first;
      List<Rect> layout() => [
            for (final f in [library, reading, first, hero]) t.getRect(f)
          ];
      List<Rect>? expected;
      for (final entry in [live, card('0001'), live, card('0001')]) {
        await t.tap(entry);
        await t.pumpAndSettle();
        expect(player.lesson!.lessonId, '0001');
        expect(player.playing, entry != live);
        expected ??= layout();
        expect(layout(), expected);
        if (!player.playing) {
          await t.tap(hero);
          await t.pumpAndSettle();
        }
        expect(player.playing, isTrue);
        await t.tap(hero);
        for (var i = 0; i < 32; i++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(layout(), expected, reason: 'pause frame $i');
        }
        expect(player.playing, isFalse);
        await t.tap(library);
        await t.pumpAndSettle();
      }
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Web last cue does not spring back when controls change height',
      (t) async {
    final player = make();
    player.record('0001').tracks['pb']!.position = 91;
    await home(t, player);
    await t.tap(card('0001'));
    await t.pumpAndSettle();
    expect(player.activeIndex, 9);
    final last = find.text('Sentence 9', findRichText: true);
    Future<void> stableAfterResize() async {
      // Include the very first frame in the new viewport.
      final y = t.getTopLeft(last).dy;
      expect(t.getRect(reading).contains(t.getCenter(last)), isTrue);
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getTopLeft(last).dy, closeTo(y, 1), reason: 'frame $i');
      }
    }

    await t.pump(const Duration(seconds: 4));
    expect(t.getTopLeft(reading).dy, 0);
    await stableAfterResize();
    await t.tap(hero);
    await t.pump();
    expect(t.getTopLeft(reading).dy, 60);
    await stableAfterResize();
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final slow in [true, false]) {
    testWidgets('Web library slide never paints the old lesson (slow=$slow)',
        (t) async {
      final gate = Completer<LessonDetail>();
      final player = make(read: (id) async {
        if (id == '0002' && slow) return gate.future;
        return detail(id);
      });
      await home(t, player);
      expect(player.lesson!.lessonId, '0001');
      final stale = find.byKey(const ValueKey('tab_transcript_0001_pb'));
      await t.tap(card('0002'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      expect(stale, findsNothing);
      if (slow) gate.complete(detail('0002'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(stale, findsNothing);
      expect(t.getTopLeft(reading).dx, greaterThan(0));
      await t.pumpAndSettle();
      expect(t.getTopLeft(reading).dx, 0);
      expect(player.lesson!.lessonId, '0002');
      expect(player.playing, isTrue);
      expect(
          find.byKey(const ValueKey('tab_transcript_0002_pb')), findsOneWidget);
      await t.tap(find.text('Dialogue').first);
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      expect(
          find.byKey(const ValueKey('tab_transcript_0002_pb')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('tab_transcript_0002_dg')), findsOneWidget);
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Web detail failure and retry do not reveal the previous lesson',
      (t) async {
    final retry = Completer<LessonDetail>();
    final audio = Completer<double>();
    var attempts = 0;
    final player = make(
        read: (id) async {
          if (id != '0002') return detail(id);
          if (++attempts == 1) throw StateError('offline');
          return retry.future;
        },
        factory: () => FakeAudio()..loading = attempts > 0 ? audio : null);
    await home(t, player, size: const Size(1256, 706));
    final stale = find.byKey(const ValueKey('tab_transcript_0001_pb'));
    await t.tap(card('0002'));
    await t.pumpAndSettle();
    expect(stale, findsNothing);
    expect(find.text('Audio failed · Retry'), findsOneWidget);
    await t.tap(hero);
    await t.pump();
    expect(attempts, 2);
    expect(stale, findsNothing);
    retry.complete(detail('0002'));
    await t.pump();
    await t.pump();
    expect(player.loading, isTrue);
    await t.tap(find.text('Vocab').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 320));
    expect(find.byKey(const ValueKey('tab_vocab_0002')), findsOneWidget);
    audio.complete(100);
    await t.pumpAndSettle();
    await t.tap(find.text('Library').first);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('top_live_card_0002')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('tab_vocab_0002')), findsNothing);
    expect(
        find.byKey(const ValueKey('tab_transcript_0002_pb')), findsOneWidget);
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox.shrink());
  });
}

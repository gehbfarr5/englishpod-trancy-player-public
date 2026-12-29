import 'dart:async';

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show detail, make;

void main() {
  final hero = find.byKey(const ValueKey('web_audio_hero'));
  final reading = find.byKey(const ValueKey('web_reading_area'));
  final card = find.byKey(const ValueKey('course_card_0001'));
  final live = find.byKey(const ValueKey('top_live_card_0001'));
  final library = find.text('Library').first;
  Finder cue(int index) => find.descendant(
      of: reading, matching: find.text('Sentence $index', findRichText: true));

  Future<void> start(WidgetTester t, ContractPlayer player,
      {bool play = false, TargetPlatform? platform}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 550);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(platform: platform),
      home: ImmersivePlayerScreen(
        webPlayer: player,
        initialPreference: AppThemePreference.light,
      ),
    ));
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    await t.tap(play ? card : live);
    await t.pumpAndSettle();
    expect(player.playing, play);
    expect(cue(0).hitTestable(), findsOneWidget);
  }

  Future<void> browse(WidgetTester t, double distance) async {
    await t.drag(reading, Offset(0, -distance));
    await t.pumpAndSettle();
    expect(find.text('Return'), findsOneWidget);
    expect(cue(0).hitTestable(), findsNothing);
  }

  for (final (distance, platform) in [
    (250.0, TargetPlatform.android),
    (1200.0, TargetPlatform.android),
    (1200.0, TargetPlatform.iOS)
  ]) {
    testWidgets(
        'Web manual reading stays still after the first resized frame ($distance, $platform)',
        (t) async {
      final player = make();
      await start(t, player, play: true, platform: platform);
      await browse(t, distance);
      final lastY = distance > 1000 ? t.getCenter(cue(9)).dy : null;
      final anchor = List.generate(10, cue).firstWhere((f) =>
          f.evaluate().isNotEmpty &&
          t.getRect(reading).contains(t.getCenter(f)));
      Future<void> check() async {
        if (lastY != null) {
          expect(t.getCenter(cue(9)).dy, closeTo(lastY, 1));
          expect(t.getBottomLeft(cue(9)).dy,
              lessThan(t.getTopLeft(find.text('Return')).dy));
        }
        final y = t.getTopLeft(anchor).dy;
        expect(t.getRect(reading).contains(t.getCenter(anchor)), isTrue);
        for (var i = 0; i < 40; i++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(t.getTopLeft(anchor).dy, closeTo(y, 0.5), reason: 'frame $i');
        }
        expect(find.text('Return'), findsOneWidget);
      }

      await t.pump(const Duration(seconds: 4));
      expect(t.getTopLeft(reading).dy, 0);
      await check();
      await t.tap(hero);
      await t.pump();
      expect(t.getTopLeft(reading).dy, 60);
      await check();
      expect(player.playing, isFalse);
      expect(player.position, 0);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Web reflows manual reading without a second adjustment',
      (t) async {
    final player = make();
    await start(t, player);
    await browse(t, 250);
    final anchor = List.generate(10, cue).firstWhere((f) =>
        f.evaluate().isNotEmpty && t.getRect(reading).contains(t.getCenter(f)));
    for (final size in [
      const Size(773, 601),
      const Size(1256, 706),
      const Size(390, 550)
    ]) {
      t.view.physicalSize = size;
      await t.pump();
      final y = t.getTopLeft(anchor).dy;
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getTopLeft(anchor).dy, closeTo(y, 0.5),
            reason: '$size frame $i');
      }
      expect(find.text('Return'), findsOneWidget);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Web reflows playing last cue without a second adjustment',
      (t) async {
    final player = make();
    await start(t, player);
    await player.seek(91);
    await t.pumpAndSettle();
    for (final size in [
      const Size(773, 601),
      const Size(1256, 706),
      const Size(390, 550)
    ]) {
      t.view.physicalSize = size;
      await t.pump();
      final y = t.getTopLeft(cue(9)).dy;
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getTopLeft(cue(9)).dy, closeTo(y, 0.5),
            reason: '$size frame $i');
      }
      expect(cue(9).hitTestable(), findsOneWidget);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });

  for (final background in [false, true]) {
    testWidgets(
        'Web same lesson enters on current cue (background=$background)',
        (t) async {
      final player = make();
      await start(t, player, play: background);
      if (!background) await browse(t, 250);
      await t.tap(library);
      await t.pumpAndSettle();
      if (background) player.tick(81);
      await t.pumpAndSettle();
      await t.tap(live);
      await t.pump();
      await t.pump(const Duration(milliseconds: 64));
      final y = t.getTopLeft(cue(player.activeIndex)).dy;
      for (var i = 0; i < 30; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getTopLeft(cue(player.activeIndex)).dy, closeTo(y, 0.5),
            reason: 'frame $i');
      }
      await t.pumpAndSettle();
      expect(player.playing, background);
      expect(player.activeIndex, background ? 8 : 0);
      expect(find.text('Return'), findsNothing);
      expect(cue(player.activeIndex).hitTestable(), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final ended in [true, false]) {
    testWidgets('Web resume position is ready during the slide (ended=$ended)',
        (t) async {
      final player = make();
      await start(t, player);
      if (ended) {
        await player.seek(100);
      } else {
        player.record('0002').tracks['pb']!.position = 81;
        await player.navigate(1);
      }
      await t.pumpAndSettle();
      expect(player.activeIndex, ended ? 9 : 0);
      await t.tap(library);
      await t.pumpAndSettle();
      await t.tap(
          find.byKey(ValueKey('top_live_card_${player.lesson!.lessonId}')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 64));
      expect(player.position, ended ? 0 : 81);
      final target = cue(ended ? 0 : 8);
      expect(target, findsOneWidget);
      final y = t.getTopLeft(target).dy;
      await t.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
      expect(t.getTopLeft(target).dy, closeTo(y, 0.5));
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'Web completed lesson restarts from list without first showing the old cue',
      (t) async {
    final gate = Completer<LessonDetail>();
    var reads = 0;
    final player =
        make(read: (id) async => ++reads == 1 ? detail(id) : gate.future);
    player.record('0001').completed = true;
    await start(t, player);
    await player.seek(71);
    await t.pumpAndSettle();
    expect(cue(7).hitTestable(), findsOneWidget);
    await t.tap(library);
    await t.pumpAndSettle();
    await t.tap(live);
    await t.pumpAndSettle();
    expect(player.position, 71);
    expect(cue(7).hitTestable(), findsOneWidget);
    await t.tap(library);
    await t.pumpAndSettle();
    await t.tap(card);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final stale = cue(7).hitTestable().evaluate().isNotEmpty;
    gate.complete(detail('0001'));
    await t.pump();
    await t.pump();
    expect(stale, isFalse);
    expect(cue(0).hitTestable(), findsOneWidget);
    await t.pumpAndSettle();
    expect(player.position, 0);
    expect(player.playing, isTrue);
    await t.pumpWidget(const SizedBox.shrink());
  });
}

import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/models/lesson_models.dart';
import 'package:englishpod_trancy/services/web_contract_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tesla_contract_test.dart' show make;

Future<ContractPlayer> openPlayer(WidgetTester tester, {Future<LessonDetail> Function(String)? read}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = make(read: read);
  await tester.pumpWidget(MaterialApp(home: ImmersivePlayerScreen(
    webPlayer: player, initialPreference: AppThemePreference.dark,
  )));
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
  await tester.tap(find.text('START LISTENING').first);
  await tester.pumpAndSettle();
  return player;
}

void main() {
  testWidgets('transcript can be scrolled without a press flash and still seeks on tap', (tester) async {
    final player = await openPlayer(tester);
    final line = find.text('Sentence 2', findRichText: true).first;
    await tester.ensureVisible(line);
    await tester.pumpAndSettle();
    final before = tester.getSize(line);
    final gesture = await tester.startGesture(tester.getCenter(line));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(line).size, before);
    await gesture.moveBy(const Offset(0, -140));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.position, 0);
    await tester.ensureVisible(line);
    await tester.tap(line);
    await tester.pumpAndSettle();
    expect(player.position, closeTo(20, .05));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('speed options stay still during a drag and remain selectable', (tester) async {
    final player = await openPlayer(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speed 1.0x'));
    await tester.pumpAndSettle();
    final option = find.text('0.9x · Slightly Slower');
    final before = tester.getSize(option);
    final gesture = await tester.startGesture(tester.getCenter(option));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(option).size, before);
    await gesture.moveBy(const Offset(0, 140));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.rate, 1);
    if (find.text('Playback Speed').evaluate().isEmpty) {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speed 1.0x'));
      await tester.pumpAndSettle();
    }
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(player.rate, .9);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('vocabulary cards stay still during a scroll and still expand on tap', (tester) async {
    await openPlayer(tester, read: (id) async => LessonDetail.fromJson({
      'lesson_id': id,
      'title': 'Test lesson',
      'audio': {'pb': 'pb.mp3', 'dg': 'dg.mp3'},
      'tracks': {'pb': [{'id': 0, 'text': 'Sentence 0', 'start': 0, 'end': 9}], 'dg': []},
      'vocabulary': [for (var i = 0; i < 12; i++)
        {'type': 'key', 'word': 'term$i', 'pos': 'n.', 'definition': 'Definition $i'}],
    }));
    await tester.tap(find.text('Vocab'));
    await tester.pumpAndSettle();
    final word = find.text('term0');
    await tester.ensureVisible(word);
    await tester.pumpAndSettle();
    final before = tester.getSize(word);
    final gesture = await tester.startGesture(tester.getCenter(word));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(word).size, before);
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.ensureVisible(word);
    await tester.tap(word);
    await tester.pumpAndSettle();
    expect(find.text('Tap "term0" inside the transcript to hear it in context.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('scrollable more controls react only to a confirmed tap', (tester) async {
    final player = await openPlayer(tester);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    final next = find.byTooltip('Next sentence');
    final icon = find.descendant(of: next, matching: find.byIcon(Icons.fast_forward_rounded));
    final before = tester.getSize(icon);
    final gesture = await tester.startGesture(tester.getCenter(next));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(icon).size, before);
    await gesture.moveBy(const Offset(0, 120));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.position, 0);
    if (find.byTooltip('Next sentence').evaluate().isEmpty) {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('Next sentence'));
    await tester.pumpAndSettle();
    expect(player.position, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion lays out play and pause without resizing during layout', (tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final player = await openPlayer(tester);
    final content = find.byKey(const ValueKey('hero_idle_content'));
    for (var i = 0; i < 2; i++) {
      final previous = player.playing;
      await tester.tap(content);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(player.playing, isNot(previous));
      expect(find.descendant(of: content, matching: find.byType(AnimatedSize)), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the fixed play button retains press feedback', (tester) async {
    final player = await openPlayer(tester);
    final content = find.byKey(const ValueKey('hero_idle_content'));
    final before = tester.getSize(content);
    final wasPlaying = player.playing;
    final gesture = await tester.startGesture(tester.getCenter(content));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(content).width, lessThan(before.width));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.playing, isNot(wasPlaying));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a return gesture starting on the header does not flash or activate it', (tester) async {
    await openPlayer(tester);
    final back = find.text('Library');
    final before = tester.getSize(back);
    final gesture = await tester.startGesture(tester.getCenter(back));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(back).size, before);
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('web_player')), findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('web_player')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a confirmed header tap keeps feedback and switches tracks', (tester) async {
    final player = await openPlayer(tester);
    final tab = find.text('Dialogue');
    final before = tester.getRect(tab).size;
    final gesture = await tester.startGesture(tester.getCenter(tab));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getRect(tab).size, before);
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getRect(tab).width, lessThan(before.width));
    await tester.pumpAndSettle();
    expect(player.track, 'dg');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

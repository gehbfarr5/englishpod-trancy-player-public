import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:englishpod_trancy/tesla/tesla_app.dart';
import 'tesla_contract_test.dart' show make, FakeAudio;

class _Audio extends FakeAudio {
  final seeks = <double>[];

  @override
  Future<void> seek(double p) {
    seeks.add(p);
    return super.seek(p);
  }
}

void main() {
  for (final size in [const Size(773, 601), const Size(1256, 706)]) {
    testWidgets('Tesla ${size.width} previews without seeking on cancel or track change', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      late _Audio audio;
      final p = make(factory: () => audio = _Audio());
      await t.pumpWidget(TeslaApp(player: p));
      await t.tap(find.text('Start listening · Podcast'));
      await t.pumpAndSettle();
      audio.seeks.clear();
      Future<TestGesture> preview() async {
        final finger = await t.startGesture(t.getCenter(find.byType(Slider)));
        await t.pump(const Duration(milliseconds: 140));
        await t.pumpAndSettle();
        expect(find.text('0:50 / 1:40'), findsOneWidget);
        expect(t.widget<Text>(find.text('Sentence 5')).style!.color, Colors.white);
        expect(audio.seeks, isEmpty);
        return finger;
      }
      final cancel = await preview();
      final slider = find.byType(Slider);
      final bounds = t.getRect(slider);
      await cancel.moveBy(Offset(bounds.width * .2, 0));
      await t.pump(const Duration(seconds: 5));
      expect(t.getRect(slider), bounds);
      expect(audio.seeks, isEmpty);
      await cancel.cancel();
      await t.pumpAndSettle();
      expect(find.text('0:00 / 1:40'), findsOneWidget);
      expect(audio.seeks, isEmpty);
      final stale = await preview();
      await p.switchTrack('dg');
      await t.pumpAndSettle();
      await stale.up();
      await t.pumpAndSettle();
      expect(audio.seeks, [0]);
      audio.seeks.clear();
      final commit = await preview();
      p.tick(2);
      await t.pump();
      expect(find.text('0:50 / 1:40'), findsOneWidget);
      await commit.up();
      await t.pumpAndSettle();
      expect(audio.seeks, [closeTo(50, .01)]);
      expect(p.playing, isFalse);
      await t.pumpWidget(const SizedBox());
      p.dispose();
    });
  }

  testWidgets('Tesla keeps progress and audio failures out of the layout', (t) async {
    late FakeAudio audio;
    var blocked = false;
    final p = make(factory: () => audio = FakeAudio(), write: (_) async {
      if (blocked) throw StateError('storage unavailable');
    });
    await t.pumpWidget(TeslaApp(player: p));
    await t.tap(find.text('Start listening · Podcast'));
    await t.pumpAndSettle();
    final list = find.byType(ScrollablePositionedList);
    final before = t.getRect(list);
    final slider = t.getRect(find.byType(Slider));
    audio.playFailure = StateError('NotAllowed');
    await t.tap(find.byTooltip('Play'));
    await t.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    expect(t.getRect(list), before);
    expect(t.getRect(find.byType(Slider)), slider);
    audio.playFailure = null;
    await t.tap(find.text('Play'));
    await t.pumpAndSettle();
    expect(p.playing, isTrue);
    audio.onError(StateError('decode'));
    await t.pumpAndSettle();
    expect(t.getRect(list), before);
    expect(t.getRect(find.byType(Slider)), slider);
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(p.error, isNull);
    blocked = true;
    await p.persist();
    await t.pumpAndSettle();
    final notice = find.textContaining('Progress is not saved');
    expect(notice, findsOneWidget);
    expect(t.getRect(list), before);
    await t.pump(const Duration(seconds: 3));
    await p.persist();
    await t.pumpAndSettle();
    expect(notice, findsNothing);
    await t.tap(find.byTooltip('Library'));
    await t.pumpAndSettle();
    expect(find.textContaining('could not be saved'), findsNothing);
    await t.pumpWidget(const SizedBox());
    p.dispose();
  });

  testWidgets('S09 S10: both Tesla windows preserve media and manual follow in both modes', (tester) async {
    tester.view.devicePixelRatio=1;
    tester.view.physicalSize=const Size(1256,706);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var loads=0;
    final p=make(factory:(){loads++;return FakeAudio();});
    await tester.pumpWidget(TeslaApp(player:p));
    await tester.tap(find.text('Start listening · Podcast'));
    await tester.pumpAndSettle();
    expect(tester.takeException(),isNull);
    await p.setPlaying(true); p.tick(12); p.toggleTrackLoop(); await p.setRate(1.25);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ScrollablePositionedList),const Offset(0,-220));
    await tester.pumpAndSettle();
    expect(find.text('Current sentence'),findsOneWidget);
    for (final immersive in [false,true]) {
      if(p.immersive!=immersive)p.toggleImmersive();
      for(final size in [const Size(773,601),const Size(1256,706)]) {
        tester.view.physicalSize=size; await tester.pumpAndSettle();
        expect(tester.takeException(),isNull);
        expect(p.playing,true); expect(p.position,12); expect(p.track,'pb');
        expect(p.trackLoop,true); expect(p.rate,1.25); expect(p.immersive,immersive);
        expect(loads,1); expect(find.text('Current sentence'),findsOneWidget);
        if(size.width==773)expect(find.byTooltip('More'),findsOneWidget);
      }
    }
    await tester.pumpWidget(const SizedBox());p.dispose();
  });
}

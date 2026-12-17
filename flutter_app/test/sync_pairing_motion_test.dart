import 'package:englishpod_trancy/qr_preview.dart' show QrPreview;
import 'package:englishpod_trancy/services/sync/sync_api_client.dart';
import 'package:englishpod_trancy/widgets/sync/sync_pairing_panel.dart';
import 'package:englishpod_trancy/widgets/sync/sync_qr_code.dart';
import 'package:englishpod_trancy/widgets/sync/sync_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_engine_test.dart' show FakeSyncApiClient;
import 'sync_modal_interaction_test.dart'
    show capsuleLabel, openSync, pumpSheet;

void main() {
  testWidgets('independent 250 ms / 2.8 s previews keep their exact bounds',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const QrPreview());
    final panels = find.byType(SyncPairingPanel);
    final skeletons = find.byType(SyncQrSkeleton);
    final qr = find.byType(SyncQrCodeWidget);
    final loadingLabel = find.text('Generating code…');
    final readyLabel = find.textContaining('Expires in');
    final loadingStyle = tester.widget<Text>(loadingLabel.first).style;
    final loadingCenter = tester.getCenter(loadingLabel.first);
    final frames = [tester.getRect(panels.first), tester.getRect(panels.last)];
    expect(skeletons, findsNWidgets(2));
    expect(qr, findsNothing);
    await tester.pump(const Duration(milliseconds: 249));
    expect(skeletons, findsNWidgets(2));
    await tester.pump(const Duration(milliseconds: 1));
    expect(qr, findsOneWidget);
    expect(tester.widget<SyncQrCodeWidget>(qr).payload,
        isNot(startsWith('epsync:')));
    expect(tester.getRect(panels.first), frames.first);
    expect(tester.widget<Text>(readyLabel).style, loadingStyle);
    expect(tester.getCenter(readyLabel), loadingCenter);
    final fastWave = tester.state(qr) as dynamic;
    expect(fastWave.debugActiveWaveCount, 1);
    await tester.pump(const Duration(milliseconds: 220));
    expect(fastWave.debugActiveWaveCount, 1);
    await tester.pump(const Duration(milliseconds: 2329));
    expect(fastWave.debugActiveWaveCount, 0);
    expect(skeletons, findsOneWidget);
    final fastState = tester.state(qr);
    await tester.pump(const Duration(milliseconds: 1));
    expect(skeletons, findsNothing);
    expect(qr, findsNWidgets(2));
    expect(tester.getRect(panels.last), frames.last);
    final slowWave = tester.state(qr.last) as dynamic;
    expect(slowWave.debugActiveWaveCount, 1);
    expect(fastWave.debugActiveWaveCount, 0);
    await tester.pumpAndSettle();
    expect(slowWave.debugActiveWaveCount, 0);
    expect(tester.hasRunningAnimations, isFalse);

    final replaySlow = find.byKey(const ValueKey('preview_replay_2800'));
    await tester.tap(replaySlow);
    await tester.pump();
    expect(skeletons, findsOneWidget);
    expect(tester.state(qr), same(fastState));
    await tester.pump(const Duration(milliseconds: 2000));
    await tester.tap(replaySlow);
    await tester.pump(const Duration(milliseconds: 900));
    expect(skeletons, findsOneWidget, reason: 'replace the previous timer');
    await tester.tap(find.text('Replay both'));
    await tester.pump();
    expect(skeletons, findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('small preview, reduced motion and cancellation leave no ticker',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 590);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(const QrPreview());
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SyncQrCodeWidget), findsOneWidget);
    final state = tester.state(find.byType(SyncQrCodeWidget)) as dynamic;
    expect(state.debugActiveWaveCount, 0);
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('keypad focus moves without shifting the input, character pops',
      (tester) async {
    final engine = await openSync(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final field = find.byKey(const ValueKey('sync_code_text_field'));
    final frame = tester.getRect(field);
    Finder slot(int index) => find.byKey(ValueKey('sync_code_focus_$index'));
    expect(tester.widget<AnimatedScale>(slot(0)).scale, greaterThan(1));
    await tester.enterText(field, 'K');
    await tester.pump();
    expect(tester.widget<AnimatedScale>(slot(0)).scale, 1);
    expect(tester.widget<AnimatedScale>(slot(1)).scale, greaterThan(1));
    final character = find.descendant(of: slot(0), matching: find.text('K'));
    double pop() => tester
        .widget<ScaleTransition>(find
            .ancestor(of: character, matching: find.byType(ScaleTransition))
            .first)
        .scale
        .value;
    expect(pop(), lessThan(1));
    await tester.pump(const Duration(milliseconds: 150));
    expect(pop(), greaterThan(1));
    expect(tester.getRect(field), frame);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('QR feedback stays inside retry without moving the sheet',
      (tester) async {
    final api = FakeSyncApiClient();
    final engine = await openSync(tester, api: api, size: const Size(320, 568));
    api.nextError = const SyncApiException(
        statusCode: 503, code: 'NETWORK_ERROR', message: 'private diagnostics');
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final initial = tester.getRect(surface);
    final generate = find.byKey(const ValueKey('sync_generate_code_btn'));
    await tester.ensureVisible(generate);
    await tester.pump();
    await tester.tap(generate);
    await pumpSheet(tester);
    final retry = find.byKey(const ValueKey('sync_regenerate_code_btn'));
    final panel = find.byKey(const ValueKey('sync_qr_outer'));
    expect(find.descendant(of: retry, matching: capsuleLabel('Offline')),
        findsOneWidget);
    expect(find.textContaining('private diagnostics'), findsNothing);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(find.byType(SyncQrSkeleton), findsNothing);
    expect(find.byType(SyncQrCodeWidget), findsNothing);
    final frame = tester.getRect(retry);
    final qr = tester.getRect(panel);
    for (final ms in [1800, 190, 300]) {
      await tester.pump(Duration(milliseconds: ms));
      expect(tester.getRect(retry), frame);
      expect(tester.getRect(panel), qr);
      expect(tester.getRect(surface), initial);
    }
    expect(capsuleLabel('Try again'), findsOneWidget);
    api.nextError = null;
    await tester.tap(retry);
    await pumpSheet(tester);
    expect(find.byType(SyncQrCodeWidget), findsOneWidget);
    expect(api.createCalls, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });
}

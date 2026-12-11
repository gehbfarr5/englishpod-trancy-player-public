import 'package:englishpod_trancy/main.dart';
import 'package:englishpod_trancy/services/sync/sync_engine.dart';
import 'package:englishpod_trancy/services/sync/sync_storage_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sync_engine_test.dart' show FakeSyncApiClient;
import 'tesla_contract_test.dart' show make;

Future<SyncEngine> openSync(
  WidgetTester tester, {
  Size size = const Size(440, 744),
  String platform = 'harmonyos',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final player = make();
  final engine = SyncEngine(
    apiClient: FakeSyncApiClient(),
    kvStore: InMemorySyncKeyValueStore(),
    bridge: WebContractSyncBridge(player, preloadRemoteLastOpened: false),
    baseUrl: 'https://sync.example.test/api/sync/v1',
    platform: platform,
    defaultDeviceName: 'Test device',
    pollInterval: const Duration(days: 1),
    heartbeatInterval: const Duration(days: 1),
  );
  await engine.initialize();
  await tester.pumpWidget(MaterialApp(
      home: ImmersivePlayerScreen(
    webPlayer: player,
    initialPreference: AppThemePreference.dark,
    syncEngine: engine,
    qrScanner: (_) async => null,
  )));
  await tester.pump(const Duration(seconds: 3));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('top_right_progress_sync_pill')));
  await pumpSheet(tester);
  return engine;
}

Future<void> pumpSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 650));
  await tester.pump();
}

Future<void> systemBack(WidgetTester tester) async {
  final result = tester.binding.handlePopRoute();
  await pumpSheet(tester);
  await result;
}

void main() {
  testWidgets(
      'system back returns from both pairing pages while the scrim closes the sheet',
      (tester) async {
    final engine = await openSync(tester);
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final home = find.byKey(const ValueKey('sync_generate_code_btn'));
    await tester.tap(home);
    await pumpSheet(tester);
    expect(find.text('Pairing code'), findsOneWidget);
    await systemBack(tester);
    expect(surface, findsOneWidget);
    expect(home, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    expect(find.text('Enter pairing code'), findsOneWidget);
    await systemBack(tester);
    expect(surface, findsOneWidget);
    expect(home, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.tapAt(const Offset(12, 40));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('clipboard feedback disappears without moving entry controls',
      (tester) async {
    final engine = await openSync(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final keys = [
      const ValueKey('sync_modal_surface'),
      const ValueKey('sync_code_text_field'),
      const ValueKey('sync_paste_code_btn'),
      const ValueKey('sync_code_keypad'),
      const ValueKey('sync_submit_claim_btn'),
    ];
    final before = [for (final key in keys) tester.getRect(find.byKey(key))];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': ''};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.byKey(const ValueKey('sync_paste_code_btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Clipboard is empty'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('sync_submit_claim_btn')),
        matching: find.text('Clipboard is empty')), findsOneWidget);
    for (var i = 0; i < keys.length; i++) {
      expect(tester.getRect(find.byKey(keys[i])), before[i],
          reason: 'feedback must not move ${keys[i]}');
    }
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Clipboard is empty'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('invalid clipboard and typed characters use the connect feedback without moving controls', (tester) async {
    final engine = await openSync(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
    final connect = find.byKey(const ValueKey('sync_submit_claim_btn'));
    final bounds = [tester.getRect(input), tester.getRect(paste), tester.getRect(connect)];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': 'INVALID-000'};
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(paste);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.descendant(of: connect, matching: find.text('Invalid pairing code')), findsOneWidget);
    expect(tester.getRect(input), bounds[0]);
    expect(tester.getRect(paste), bounds[1]);
    expect(tester.getRect(connect), bounds[2]);
    await tester.enterText(input, 'K0');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.widget<TextField>(input).controller!.text, 'K');
    expect(find.descendant(of: connect, matching: find.text('Invalid pairing code')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('entry content shares a center and predictable spacing',
      (tester) async {
    final engine = await openSync(tester);
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final title =
        find.descendant(of: surface, matching: find.text('Progress Sync'));
    final summary =
        find.descendant(of: surface, matching: find.textContaining(' Done'));
    expect(
        tester.getTopLeft(title).dx, closeTo(tester.getTopLeft(summary).dx, 1));
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    final hint = find.text('Find it on your other device.');
    final input = find.byKey(const ValueKey('sync_code_text_field'));
    final paste = find.byKey(const ValueKey('sync_paste_code_btn'));
    final keypad = find.byKey(const ValueKey('sync_code_keypad'));
    final center = tester.getCenter(input).dx;
    for (final finder in [hint, paste, keypad]) {
      expect(tester.getCenter(finder).dx, closeTo(center, 1));
    }
    expect(tester.getTopLeft(input).dy - tester.getBottomLeft(hint).dy,
        closeTo(10, 1));
    expect(tester.getTopLeft(paste).dy - tester.getBottomLeft(input).dy,
        closeTo(8, 1));
    expect(tester.getTopLeft(keypad).dy - tester.getBottomLeft(paste).dy,
        closeTo(12, 1));
    final scan = tester
        .widget<TextButton>(find.byKey(const ValueKey('sync_scan_qr_btn')));
    expect(scan.style!.overlayColor!.resolve({WidgetState.pressed}),
        Colors.transparent);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('downward drags dismiss from the QR and keypad content areas',
      (tester) async {
    final engine = await openSync(tester);
    final pill = find.byKey(const ValueKey('top_right_progress_sync_pill'));
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    final qr = find.byKey(const ValueKey('sync_pairing_qr_widget'));
    expect(qr, findsOneWidget);
    await tester.dragFrom(tester.getCenter(qr), const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.tap(pill);
    await pumpSheet(tester);
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await tester.dragFrom(
        tester.getCenter(find.byKey(const ValueKey('sync_key_2'))),
        const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets(
      'small sheets still scroll upward and ignore horizontal or short drags',
      (tester) async {
    final engine = await openSync(tester, size: const Size(320, 568));
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    final showcase = find.byKey(const ValueKey('sync_showcase'));
    final enter = find.byKey(const ValueKey('sync_enter_code_btn'));
    final beforeY = tester.getTopLeft(enter).dy;
    await tester.dragFrom(tester.getCenter(showcase), const Offset(0, -180));
    await pumpSheet(tester);
    expect(tester.getTopLeft(enter).dy, lessThan(beforeY));
    await tester.dragFrom(tester.getCenter(showcase), const Offset(80, 4));
    await pumpSheet(tester);
    expect(surface, findsOneWidget);
    await tester.dragFrom(
        tester.getTopLeft(surface) + const Offset(50, 20), const Offset(0, 30));
    await pumpSheet(tester);
    expect(surface, findsOneWidget);
    await tester.ensureVisible(enter);
    await tester.tap(enter);
    await pumpSheet(tester);
    await tester.dragFrom(
        tester.getCenter(find.byKey(const ValueKey('sync_key_2'))),
        const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });

  testWidgets('web dialog preserves subview back and outside dismissal',
      (tester) async {
    final engine =
        await openSync(tester, size: const Size(1180, 800), platform: 'web');
    final surface = find.byKey(const ValueKey('sync_modal_surface'));
    await tester.tap(find.byKey(const ValueKey('sync_enter_code_btn')));
    await pumpSheet(tester);
    await systemBack(tester);
    expect(surface, findsOneWidget);
    expect(
        find.byKey(const ValueKey('sync_generate_code_btn')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sync_generate_code_btn')));
    await pumpSheet(tester);
    await tester.tapAt(const Offset(12, 40));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    engine.dispose();
  });
}

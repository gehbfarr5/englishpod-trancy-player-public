import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/widgets/sync/sync_progress_pill.dart';
import 'package:englishpod_trancy/widgets/sync/sync_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _tokens = SyncPaletteTokens.fromColors(
  isDark: false,
  bgWell: Colors.white,
  deckBg: Colors.white,
  deckBorder: Colors.grey,
  surface1: Colors.white,
  surface2: Colors.white,
  surface3: Colors.white,
  surfaceInset: Colors.white,
  border: Colors.grey,
  metroOutline: Colors.grey,
  textPrimary: Colors.black,
  textPassed: Colors.grey,
  textUpcoming: Colors.grey,
  accent: Colors.orange,
  accentFg: Colors.white,
  accentSoft: Colors.orangeAccent,
);

Future<void> _show(WidgetTester tester, int count, SyncStatus status,
        {bool reduced = false}) =>
    tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            SyncProgressPill(
              completedCount: count,
              totalCount: 335,
              syncStatus: status,
              tokens: _tokens,
              onTap: () {},
            ),
          ]),
        ),
      ),
    ));

void main() {
  testWidgets(
      'count rolls in both directions, keeping the suffix and shell still',
      (tester) async {
    await _show(tester, 99, SyncStatus.synced);
    final pill = find.byType(SyncProgressPill);
    final bounds = tester.getRect(pill);
    final suffix = find.text(' / 335 Done');
    final anchor = tester.getCenter(suffix);
    final baseline = tester.getCenter(find.text('99')).dy;
    await _show(tester, 100, SyncStatus.synced);
    await tester.pump(const Duration(milliseconds: 35));
    expect(tester.getCenter(find.text('99')).dy, lessThan(baseline));
    expect(tester.getCenter(find.text('100')).dy, greaterThan(baseline));
    expect(tester.getCenter(suffix), anchor);
    expect(tester.getRect(pill), bounds);
    expect(find.bySemanticsLabel('Progress sync, 100 of 335 done'),
        findsOneWidget);
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.getCenter(find.text('100')).dy, lessThan(baseline));
    await tester.pumpAndSettle();
    expect(find.text('99'), findsNothing);
    await _show(tester, 98, SyncStatus.synced);
    await tester.pump(const Duration(milliseconds: 35));
    expect(tester.getCenter(find.text('98')).dy, lessThan(baseline));
    expect(tester.getCenter(find.text('100')).dy, greaterThan(baseline));
    await _show(tester, 101, SyncStatus.synced);
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('101')).dy, baseline);
    expect(tester.getCenter(suffix), anchor);
    expect(tester.getRect(pill), bounds);
  });

  testWidgets(
      'dot grows and shrinks without moving the header and syncing settles',
      (tester) async {
    await _show(tester, 14, SyncStatus.unlinked);
    final state =
        tester.state<SyncProgressPillState>(find.byType(SyncProgressPill));
    final bounds = state.captureOrigin()!.surface;
    expect(state.captureOrigin()!.dot, isNull);
    await _show(tester, 14, SyncStatus.error);
    await tester.pump(const Duration(milliseconds: 50));
    expect(state.captureOrigin()!.dot!.width, inExclusiveRange(0, 5));
    await tester.pumpAndSettle();
    expect(state.captureOrigin()!.dot!.width, closeTo(5, .01));
    expect(state.captureOrigin()!.dotColor, _tokens.warning);
    await _show(tester, 14, SyncStatus.unlinked);
    await tester.pump(const Duration(milliseconds: 50));
    expect(state.captureOrigin()!.dot!.width, inExclusiveRange(0, 5));
    await _show(tester, 14, SyncStatus.syncing);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(state.captureOrigin()!.surface, bounds);
    expect(state.captureOrigin()!.dot!.width, closeTo(5, .01));
    expect(state.captureOrigin()!.dotColor, _tokens.accent);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('reduced motion applies the current count and status immediately',
      (tester) async {
    await _show(tester, 8, SyncStatus.unlinked, reduced: true);
    await _show(tester, 9, SyncStatus.syncing, reduced: true);
    final state =
        tester.state<SyncProgressPillState>(find.byType(SyncProgressPill));
    expect(state.captureOrigin()!.dot!.width, closeTo(5, .01));
    expect(find.text('8'), findsNothing);
    expect(find.text('9'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });
}

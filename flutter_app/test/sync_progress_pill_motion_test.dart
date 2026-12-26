import 'package:englishpod_trancy/services/sync/sync_models.dart';
import 'package:englishpod_trancy/widgets/optical_capsule.dart';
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
        {bool reduced = false,
        bool visible = true,
        double width = 800,
        double scale = 1}) =>
    tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 800),
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduced,
        ),
        child: Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            TickerMode(
                enabled: visible,
                child: SyncProgressPill(
                  completedCount: count,
                  totalCount: 335,
                  syncStatus: status,
                  tokens: _tokens,
                  onTap: () {},
                )),
          ]),
        ),
      ),
    ));

void main() {
  testWidgets(
      'count rolls both ways in a stable shell, centering the visible digits',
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
    expect(tester.getCenter(suffix).dy, anchor.dy);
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
    expect(tester.getCenter(suffix).dy, anchor.dy);
    expect(tester.getRect(pill), bounds);
  });

  testWidgets('all statuses keep a visible dot and preserve status feedback',
      (tester) async {
    await _show(tester, 14, SyncStatus.unlinked, reduced: true);
    final state =
        tester.state<SyncProgressPillState>(find.byType(SyncProgressPill));
    final initial = state.captureOrigin()!;
    expect(initial.dot?.size, const Size.square(5));
    for (final status in SyncStatus.values) {
      await _show(tester, 14, status, reduced: true);
      final origin = state.captureOrigin()!;
      expect(origin.surface, initial.surface);
      expect(origin.label, initial.label);
      expect(origin.dot, initial.dot);
      expect(
          origin.dotColor,
          switch (status) {
            SyncStatus.pendingOffline => _tokens.textSecondary,
            SyncStatus.error || SyncStatus.revoked => _tokens.warning,
            _ => _tokens.accent,
          });
      final semantics = tester
          .getSemantics(find.bySemanticsLabel('Progress sync, 14 of 335 done'));
      expect(semantics.value, isNotEmpty);
    }
  });

  testWidgets(
      'optical gap follows the leading glyph, with a stable centered group',
      (tester) async {
    final metrics = OpticalCapsuleMetrics.resolve(
        height: 28,
        fontSize: 11.5,
        leading: OpticalCapsuleAdornment.dot,
        leadingSize: 5);
    for (final width in [320.0, 375.0, 440.0, 768.0]) {
      Rect? initial;
      final gaps = <int, double>{};
      for (final count in [0, 1, 9, 10, 14, 88, 99, 100, 111, 335]) {
        await _show(tester, count, SyncStatus.unlinked,
            reduced: true, width: width);
        final state =
            tester.state<SyncProgressPillState>(find.byType(SyncProgressPill));
        final origin = state.captureOrigin()!;
        initial ??= origin.surface;
        expect(origin.surface, initial);
        final dot = origin.dot!;
        final number = tester.getRect(find.text('$count'));
        final suffix = tester.getRect(find.text(' / 335 Done'));
        gaps[count] = number.left - dot.right;
        final scale = dot.width / 5;
        expect(gaps[count]! / scale, greaterThan(metrics.leadingGap));
        expect(dot.center.dy - number.center.dy, inInclusiveRange(0.0, .6));
        expect(number.center.dy, closeTo(origin.surface.center.dy, .01));
        final group = dot.expandToInclude(suffix);
        expect(
            group.center.dx - origin.surface.center.dx,
            closeTo(
                scale * (metrics.paddingLeft - metrics.paddingRight) / 2, .01));
        expect(group.left, greaterThan(origin.surface.left));
        expect(group.right, lessThan(origin.surface.right));
      }
      // A tabular 1 has a larger left side bearing than a 0 or an 8.
      expect(gaps[1]!, lessThan(gaps[0]!));
      for (final count in [10, 14, 100, 111]) {
        expect(gaps[count], closeTo(gaps[1]!, .01));
      }
      for (final count in [9, 88, 99, 335]) {
        expect(gaps[count], closeTo(gaps[0]!, .01));
      }
    }
  });

  testWidgets(
      'large text preserves the full label, dot and tap area on a small screen',
      (tester) async {
    for (final scale in [1.0, 1.3, 2.0]) {
      await _show(tester, 335, SyncStatus.synced,
          reduced: true, width: 320, scale: scale);
      final pill = find.byType(SyncProgressPill);
      final bounds = tester.getRect(pill);
      final origin = tester.state<SyncProgressPillState>(pill).captureOrigin()!;
      expect(bounds.width, lessThanOrEqualTo(320 * .4 + 2));
      expect(bounds.height, greaterThanOrEqualTo(36));
      expect(origin.label.right, lessThan(origin.surface.right));
      expect(origin.dot!.left, greaterThan(origin.surface.left));
      expect(origin.dot!.right, lessThan(origin.label.left));
      expect(find.bySemanticsLabel('Progress sync, 335 of 335 done'),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('the dot breathes repeatedly without disappearing or resizing',
      (tester) async {
    await _show(tester, 14, SyncStatus.unlinked);
    final pill = find.byType(SyncProgressPill);
    final state = tester.state<SyncProgressPillState>(pill);
    final initial = state.captureOrigin()!;
    final fade =
        find.descendant(of: pill, matching: find.byType(FadeTransition));
    double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
    expect(opacity(), 1);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(opacity(), closeTo(.58, .01));
    expect(state.captureOrigin()!.dot, initial.dot);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(opacity(), closeTo(1, .01));
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 1200));
    expect(opacity(), closeTo(.58, .01));
    expect(state.captureOrigin()!.surface, initial.surface);
    await _show(tester, 14, SyncStatus.syncing);
    await tester.pump(const Duration(milliseconds: 900));
    expect(opacity(), closeTo(.58, .01));
    await _show(tester, 14, SyncStatus.syncing, visible: false);
    await tester.pump(const Duration(seconds: 6));
    expect(opacity(), 1);
    expect(tester.hasRunningAnimations, isFalse);
    await _show(tester, 14, SyncStatus.syncing, reduced: true);
    await tester.pump(const Duration(seconds: 6));
    expect(opacity(), 1);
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

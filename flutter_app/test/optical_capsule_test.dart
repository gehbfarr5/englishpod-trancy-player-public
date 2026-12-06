import 'package:englishpod_trancy/widgets/optical_capsule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('OpticalCapsuleMetrics applies asymmetric concentric padding for icon/dot capsules', () {
    // 28px pill with leading 13.5px icon (e.g. Dark/Light toggle)
    final iconPill = OpticalCapsuleMetrics.resolve(
      height: 28,
      fontSize: 11.5,
      leading: OpticalCapsuleAdornment.icon,
      leadingSize: 13.5,
    );
    expect(iconPill.paddingLeft, lessThan(iconPill.paddingRight));
    expect(iconPill.leadingGap, inInclusiveRange(4.0, 6.0));
    expect(iconPill.leadingOpticalOffset.dy, lessThan(0));

    // 28px pill with leading 5px dot (e.g. SyncProgressPill linked state)
    final dotPill = OpticalCapsuleMetrics.resolve(
      height: 28,
      fontSize: 11.5,
      leading: OpticalCapsuleAdornment.dot,
      leadingSize: 5.0,
    );
    expect(dotPill.paddingLeft, lessThan(dotPill.paddingRight));
    expect(dotPill.leadingGap, greaterThanOrEqualTo(5.0));

    // Plain text pill must stay horizontally symmetric
    final textPill = OpticalCapsuleMetrics.resolve(
      height: 28,
      fontSize: 11.5,
    );
    expect(textPill.paddingLeft, equals(textPill.paddingRight));
    expect(textPill.leadingGap, equals(0.0));

    // Compact icon-only pill must be symmetric with zero gap
    final compactIcon = OpticalCapsuleMetrics.resolve(
      height: 36,
      leading: OpticalCapsuleAdornment.icon,
      leadingSize: 16.0,
      hasText: false,
    );
    expect(compactIcon.paddingLeft, equals(compactIcon.paddingRight));
    expect(compactIcon.leadingGap, equals(0.0));
  });

  testWidgets('OpticalCapsuleContent renders icon+label with tight text height', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: OpticalCapsuleContent(
              height: 28,
              fontSize: 11.5,
              leading: Icon(Icons.nightlight_round, size: 13.5),
              leadingKind: OpticalCapsuleAdornment.icon,
              leadingSize: 13.5,
              label: OpticalCapsuleLabel(
                'Dark',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.nightlight_round), findsOneWidget);
    expect(find.text('Dark'), findsOneWidget);
    final textWidget = tester.widget<Text>(find.text('Dark'));
    expect(textWidget.style?.height, equals(1.0));
    expect(textWidget.textHeightBehavior, equals(kOpticalCapsuleTextHeightBehavior));
  });
}

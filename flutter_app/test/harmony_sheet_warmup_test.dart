import 'package:englishpod_trancy/widgets/motion/device_row_motion.dart';
import 'package:englishpod_trancy/widgets/sync/harmony_sheet_warmup.dart';
import 'package:englishpod_trancy/widgets/sync/sync_showcase.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('ArkWeb sheet draws the paths once without input or a live modal',
      (tester) async {
    var taps = 0;
    Widget home(Color color) => MaterialApp(
          home: ColoredBox(
            color: color,
            child: Stack(
              children: [
                Positioned.fill(
                    child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                )),
                Positioned(
                  top: 8,
                  left: 8,
                  width: 104,
                  height: 64,
                  child: HarmonySheetWarmup(background: color),
                ),
              ],
            ),
          ),
        );
    await tester.pumpWidget(home(const Color(0xfff2ede2)));
    expect(find.byType(SyncPlatformMark), findsNWidgets(2));
    expect(find.byType(DeviceTrashIcon), findsOneWidget);
    expect(find.byKey(const ValueKey('sync_modal_surface')), findsNothing);
    await tester.tapAt(const Offset(22, 27));
    expect(taps, 1);
    // A startup frame can finish without reaching the ArkWeb surface.
    await tester.pump();
    expect(find.byType(SyncPlatformMark), findsNWidgets(2));
    await tester.pump();
    expect(find.byType(SyncPlatformMark), findsNothing);
    expect(find.byType(DeviceTrashIcon), findsNothing);
    await tester.pumpWidget(home(Colors.black));
    expect(find.byType(SyncPlatformMark), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });
}

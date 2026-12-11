import 'dart:io';
import 'dart:ui' as ui;

import 'package:englishpod_trancy/widgets/sync/sync_qr_code.dart';
import 'package:englishpod_trancy/widgets/sync/sync_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

SyncPaletteTokens tokens(bool dark) => SyncPaletteTokens.fromColors(
      isDark: dark,
      bgWell: Colors.black,
      deckBg: Colors.black,
      deckBorder: Colors.grey,
      surface1: Colors.white,
      surface2: Colors.white,
      surface3: Colors.grey,
      surfaceInset: Colors.grey,
      border: Colors.grey,
      metroOutline: Colors.grey,
      textPrimary: Colors.black,
      textPassed: Colors.grey,
      textUpcoming: Colors.grey,
      accent: dark ? Colors.green : Colors.deepOrange,
      accentFg: Colors.white,
      accentSoft: Colors.green,
    );

void main() {
  testWidgets('two touch ripples overlap without restarting the first', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Center(child: SyncQrCodeWidget(
      payload: 'epsync://v1/pair?c=K7M9P2XR', tokens: tokens(true), size: 216,
    ))));
    await tester.pumpAndSettle();
    final qr = find.byType(SyncQrCodeWidget);
    final state = tester.state(qr) as dynamic;
    final center = tester.getCenter(qr);
    final first = await tester.startGesture(center + const Offset(-35, -20), pointer: 1);
    final second = await tester.startGesture(center + const Offset(35, 20), pointer: 2);
    await first.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(state.debugActiveWaveCount, 1);
    await second.up();
    await tester.pump();
    expect(state.debugActiveWaveCount, 2);
    await tester.pump(const Duration(milliseconds: 950));
    expect(state.debugActiveWaveCount, 1, reason: 'the earlier wave settles independently');
    await tester.pump(const Duration(milliseconds: 250));
    expect(state.debugActiveWaveCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('brand pixels participate in the same tap wave as the QR', (tester) async {
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(home: Center(child: RepaintBoundary(
      key: boundaryKey,
      child: SyncQrCodeWidget(payload: 'epsync://v1/pair?c=K7M9P2XR',
          tokens: tokens(true), size: 216),
    ))));
    await tester.pumpAndSettle();
    Future<List<int>> badgePixels() async {
      final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      late List<int> result;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final bytes = data.buffer.asUint8List();
        result = [for (var y = 86; y < 130; y++)
          for (var x = 86; x < 130; x++)
            ...bytes.sublist((y * image.width + x) * 4, (y * image.width + x) * 4 + 4)];
        image.dispose();
      });
      return result;
    }
    final before = await badgePixels();
    await tester.tap(find.byType(SyncQrCodeWidget));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 170));
    final during = await badgePixels();
    var changed = 0;
    for (var i = 0; i < before.length; i++) {
      if (before[i] != during[i]) changed++;
    }
    expect(changed, greaterThan(20));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final dark in [false, true]) {
    for (final size in [144.0, 188.0, 216.0]) {
      for (final code in ['K7M9P2XR', '23456789', 'QWERTYUP', 'ZXCVBNM2']) {
        testWidgets('branded QR ${dark ? 'dark' : 'light'} $size $code',
            (tester) async {
          final captureDir = Platform.environment['EP_QR_SNAPSHOTS'];
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(MaterialApp(
            home: MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: Center(
                    child: RepaintBoundary(
                        key: boundaryKey,
                        child: SyncQrCodeWidget(
                          payload: 'epsync://v1/pair?c=$code',
                          tokens: tokens(dark),
                          size: size,
                        )))),
          ));
          await tester.pumpAndSettle();
          final brand = tester
              .widget<Image>(find.byKey(const ValueKey('sync_qr_brand_icon')));
          expect((brand.image as AssetImage).assetName,
              'assets/branding/brand_icon_${dark ? 'dark' : 'light'}.png');
          expect(
              tester
                  .widget<ClipRRect>(
                      find.byKey(const ValueKey('sync_qr_brand_clip')))
                  .borderRadius,
              BorderRadius.circular(14));
          if (captureDir != null) {
            final boundary = boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
            await tester.runAsync(() async {
              final image = await boundary.toImage();
              final data =
                  await image.toByteData(format: ui.ImageByteFormat.png);
              image.dispose();
              File('$captureDir/${dark ? 'dark' : 'light'}-${size.toInt()}-$code.png')
                  .writeAsBytesSync(data!.buffer
                      .asUint8List(data.offsetInBytes, data.lengthInBytes));
            });
          }
        });
      }
    }
  }
}

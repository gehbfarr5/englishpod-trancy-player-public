// Offline preview: flutter run -d chrome -t lib/qr_preview.dart
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'main.dart' show AppPalette;
import 'widgets/sync/sync_pairing_panel.dart';
import 'widgets/sync/sync_theme.dart';

void main() => runApp(const QrPreview());

class QrPreview extends StatefulWidget {
  const QrPreview({super.key});

  @override
  State<QrPreview> createState() => _QrPreviewState();
}

class _QrPreviewState extends State<QrPreview> {
  bool _dark = true;
  int _run = 0;

  @override
  Widget build(BuildContext context) {
    final p = _dark ? AppPalette.dark : AppPalette.paper;
    final t = SyncPaletteTokens.fromColors(
      isDark: p.isDark,
      bgWell: p.bgWell,
      deckBg: p.deckBg,
      deckBorder: p.deckBorder,
      surface1: p.surface1,
      surface2: p.surface2,
      surface3: p.surface3,
      surfaceInset: p.surfaceInset,
      border: p.border,
      metroOutline: p.metroOutline,
      textPrimary: p.textPrimary,
      textPassed: p.textPassed,
      textUpcoming: p.textUpcoming,
      accent: p.accent,
      accentFg: p.accentFg,
      accentSoft: p.accentSoft,
    );

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'EnglishPod • Pairing preview',
      theme: ThemeData(
        brightness: _dark ? Brightness.dark : Brightness.light,
        scaffoldBackgroundColor: p.bgWell,
      ),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Image.asset(
                        _dark
                            ? 'assets/branding/brand_icon_dark.png'
                            : 'assets/branding/brand_icon_light.png',
                        height: 32,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                          child: Text('EnglishPod',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 18))),
                      IconButton(
                        onPressed: () => setState(() => _dark = !_dark),
                        icon: Icon(_dark
                            ? Icons.light_mode_outlined
                            : Icons.dark_mode_outlined),
                        tooltip: _dark ? 'Light mode' : 'Dark mode',
                      ),
                    ]),
                    const SizedBox(height: 22),
                    const Text('Pairing code',
                        style: TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -1)),
                    const SizedBox(height: 6),
                    Text('Offline preview • Sample codes cannot link devices.',
                        style: TextStyle(
                            color: p.textPrimary.withValues(alpha: .72))),
                    const SizedBox(height: 22),
                    LayoutBuilder(builder: (context, bounds) {
                      final width = bounds.maxWidth >= 600
                          ? (bounds.maxWidth - 16) / 2
                          : bounds.maxWidth;
                      return Wrap(spacing: 16, runSpacing: 16, children: [
                        for (final ms in const [250, 2800])
                          SizedBox(
                              width: width,
                              child: _Scenario(
                                key: ValueKey((ms, _run)),
                                tokens: t,
                                delayMs: ms,
                                size: math.min(216.0, width - 36),
                              )),
                      ]);
                    }),
                    const SizedBox(height: 18),
                    Center(
                        child: FilledButton.icon(
                      onPressed: () => setState(() => _run++),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(160, 46),
                          foregroundColor: t.accentFg,
                          backgroundColor: t.accent),
                      icon: const Icon(Icons.replay_rounded, size: 19),
                      label: const Text('Replay both'),
                    )),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Scenario extends StatefulWidget {
  const _Scenario(
      {super.key,
      required this.tokens,
      required this.delayMs,
      required this.size});
  final SyncPaletteTokens tokens;
  final int delayMs;
  final double size;

  @override
  State<_Scenario> createState() => _ScenarioState();
}

class _ScenarioState extends State<_Scenario> {
  Timer? _timer;
  DateTime? _expires;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: widget.delayMs), () {
      setState(() {
        _expires = DateTime.now().add(const Duration(minutes: 5));
      });
    });
  }

  void _replay() {
    setState(() {
      _expires = null;
      _expired = false;
    });
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final fast = widget.delayMs == 250;
    final expires = _expires;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.mobileSheetBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: t.dialogBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 12),
        child: Column(children: [
          Row(children: [
            Expanded(
                child: Text(fast ? 'Fast connection' : 'Slow network',
                    style: TextStyle(
                        color: t.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 16))),
            Text(fast ? '250 ms' : '2.8 s',
                style: TextStyle(
                    color: t.textPrimary.withValues(alpha: .7),
                    fontWeight: FontWeight.w500)),
          ]),
          const SizedBox(height: 24),
          SyncPairingPanel(
            tokens: t,
            size: widget.size,
            loading: expires == null,
            // A genuine QR with a deliberately non-pairable, offline payload.
            payload: 'EnglishPod demo • DEM0-0NLY',
            displayCode: 'DEM0-0NLY',
            status: PairingCountdownText(
              remainingMs: () =>
                  expires?.difference(DateTime.now()).inMilliseconds ?? 0,
              forceExpired: _expired,
              tokens: t,
              onExpired: () => setState(() => _expired = true),
            ),
            retry: _expired
                ? FilledButton(onPressed: _replay, child: const Text('Replay'))
                : null,
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            key: ValueKey('preview_replay_${widget.delayMs}'),
            onPressed: _replay,
            style: TextButton.styleFrom(foregroundColor: t.textPrimary),
            icon: const Icon(Icons.replay_rounded, size: 17),
            label: const Text('Replay'),
          ),
        ]),
      ),
    );
  }
}

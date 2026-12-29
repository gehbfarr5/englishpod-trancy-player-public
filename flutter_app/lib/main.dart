import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/lesson_models.dart';
import 'services/audio_error_policy.dart';
import 'services/button_haptics.dart';
import 'services/native_resume.dart';
import 'services/playback_contract_policy.dart';
import 'services/sentence_audio_handler.dart';
import 'services/transcript_navigation.dart';
import 'services/web_contract_player.dart';
import 'services/launch_stub.dart'
    if (dart.library.js_interop) 'services/launch_web.dart' as launch;
import 'services/web_contract_audio.dart';
import 'services/web_entry_frame_stub.dart'
    if (dart.library.js_interop) 'services/web_entry_frame.dart';
import 'services/playback_platform_web.dart'
    if (dart.library.io) 'services/playback_platform_native.dart' as playback_platform;
import 'services/sync/sync_api_client.dart';
import 'services/sync/sync_engine.dart';
import 'services/sync/sync_models.dart';
import 'services/sync/sync_platform.dart';
import 'services/sync/sync_storage_bridge.dart';
import 'widgets/player_transport_icons.dart';
import 'widgets/motion/floating_notice.dart';
import 'widgets/motion/panel_reveal.dart';
import 'widgets/motion/library_reveal.dart';
import 'widgets/motion/transcript_motion.dart';
import 'widgets/motion/player_motion.dart';
import 'widgets/motion/replay_glyph_motion.dart';
import 'widgets/motion/page_side_by_side.dart';
import 'widgets/optical_capsule.dart';
import 'widgets/sync/harmony_sheet_warmup.dart';
import 'widgets/sync/sync_modal.dart';
import 'widgets/sync/sync_progress_pill.dart';
import 'widgets/sync/sync_theme.dart';

enum AppThemePreference {
  system,
  light,
  dark,
}

late SentenceAudioHandler _audioHandler;
final AudioPlayer _globalPlayer = AudioPlayer();
bool _audioServicesInitStarted = false;

List<LessonSummary> _parseLessonSummaries(String rawIndex) {
  final List<dynamic> decoded = jsonDecode(rawIndex) as List<dynamic>;
  return decoded
      .map((e) => LessonSummary.fromJson(e as Map<String, dynamic>))
      .toList(growable: false);
}

void _ensureAudioServicesInitialized() {
  if (kIsWeb || _audioServicesInitStarted) return;
  _audioServicesInitStarted = true;
  unawaited(_initAudioServicesInBackground());
}

// Used only by the standalone Web entry while the HTML splash is drawing.
typedef WebLaunchData = ({SharedPreferences? prefs, String index});

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) SemanticsBinding.instance.ensureSemantics();
  _audioHandler = SentenceAudioHandler(_globalPlayer);

  // Pre-read stored theme preference synchronously so frame 1 is 100% theme-accurate
  String? savedThemeStr;
  SharedPreferences? prefs;
  try {
    prefs = await SharedPreferences.getInstance();
    savedThemeStr = prefs.getString('user_theme_preference');
  } catch (_) {
    if (!kIsWeb) rethrow;
    // Web can continue with in-memory learning state when storage is blocked.
  }
  final AppThemePreference initialPref;
  if (savedThemeStr == 'dark') {
    initialPref = AppThemePreference.dark;
  } else if (savedThemeStr == 'light') {
    initialPref = AppThemePreference.light;
  } else {
    initialPref = AppThemePreference.system;
  }

  WebLaunchData? launchData;
  if (kIsWeb && !isHarmonyHost && launch.hasSplash) {
    // Avoid rendering an empty library before the cached index resolves.
    try {
      // CachingAssetBundle also caches failed futures. Leave the regular
      // player a fresh read if the speculative Web load fails.
      final index = await rootBundle.loadString(
        'assets/lessons_safe/index.json',
        cache: false,
      );
      launchData = (prefs: prefs, index: index);
    } catch (_) {
      // Let the regular player initialization retry a failed preload.
    }
  }
  runApp(EnglishPodTrancyApp(
    initialPreference: initialPref,
    launchData: launchData,
  ));
}

Future<void> _initAudioServicesInBackground() async {
  try {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
  } catch (_) {}
  try {
    final handler = await AudioService.init(
      builder: () => _audioHandler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.englishpod.trancy.channel.audio',
        androidNotificationChannelName: 'EnglishPod Sentence Playback',
        androidNotificationOngoing: true,
        androidNotificationIcon: 'drawable/ic_stat_smiley',
      ),
    );
    _audioHandler = handler;
  } catch (_) {}
}

/// System-Adaptive Dual Theme Palette (Dark Cocoon & Claude Paper Mode)
/// with Edge-to-Edge Top Deck Elevation, Stage Container Boxes, Pure Accent
/// Vocab Highlights, and Metrolist Player Controls.
class AppPalette {
  final bool isDark;
  final Color bgWell;
  final Color deckBg;
  final List<Color> deckGradientColors;
  final Color deckBorder;
  final Color bottomBg;
  final Color surface1;
  final Color surface2;
  final Color surface3;
  final Color surfaceInset;
  final Color stageBoxBg;
  final Color stageBoxBorder;
  final Color border;
  final Color metroOutline;
  final Color metroBtnBg;
  final Color textPrimary;
  final Color textPassed;
  final Color textUpcoming;
  final Color accent;
  final Color accentText;
  final Color accentFg;
  final Color accentSoft;
  final Color vocabHlUnplayed;
  final Color vocabHlPassed;
  final Color vocabHlActive;
  final Color locateBarBg;
  final Color locateBarBorder;
  final Color scrollbarThumb;

  const AppPalette({
    required this.isDark,
    required this.bgWell,
    required this.deckBg,
    required this.deckGradientColors,
    required this.deckBorder,
    required this.bottomBg,
    required this.surface1,
    required this.surface2,
    required this.surface3,
    required this.surfaceInset,
    required this.stageBoxBg,
    required this.stageBoxBorder,
    required this.border,
    required this.metroOutline,
    required this.metroBtnBg,
    required this.textPrimary,
    required this.textPassed,
    required this.textUpcoming,
    required this.accent,
    required this.accentText,
    required this.accentFg,
    required this.accentSoft,
    required this.vocabHlUnplayed,
    required this.vocabHlPassed,
    required this.vocabHlActive,
    required this.locateBarBg,
    required this.locateBarBorder,
    required this.scrollbarThumb,
  });

  static const dark = AppPalette(
    isDark: true,
    bgWell: Color(0xFF070709),
    deckBg: Color(0xFF13151C),
    deckGradientColors: [
      Color(0xFF1A2E24),
      Color(0xFF141720),
      Color(0xFF121318),
    ],
    deckBorder: Color(0x1FFFFFFF),
    bottomBg: Color(0xFA0A0B0F),
    surface1: Color(0xFF14151B),
    surface2: Color(0xFF1F2029),
    surface3: Color(0xFF282A36),
    surfaceInset: Color(0x0EFFFFFF),
    stageBoxBg: Color(0x0CFFFFFF),
    stageBoxBorder: Color(0x1CFFFFFF),
    border: Color(0x14FFFFFF),
    metroOutline: Color(0x26FFFFFF),
    metroBtnBg: Color(0x08FFFFFF),
    textPrimary: Color(0xFFFFFFFF),
    textPassed: Color(0xADFFFFFF),
    textUpcoming: Color(0x8AFFFFFF),
    accent: Color(0xFF1ED760),
    accentText: Color(0xFF1ED760),
    accentFg: Color(0xFF060608),
    accentSoft: Color(0x291ED760),
    vocabHlUnplayed: Color(0xB31ED760),
    vocabHlPassed: Color(0xBF1ED760),
    vocabHlActive: Color(0xFF1ED760),
    locateBarBg: Color(0xF714261C),
    locateBarBorder: Color(0x731ED760),
    scrollbarThumb: Color(0x2EFFFFFF),
  );

  static const paper = AppPalette(
    isDark: false,
    bgWell: Color(0xFFF2EDE2),
    deckBg: Color(0xFFFAF8F5),
    deckGradientColors: [
      Color(0xFFF5E3DC),
      Color(0xFFFCF9F4),
      Color(0xFFFAF8F5),
    ],
    deckBorder: Color(0x1A141413),
    bottomBg: Color(0xFAFAF8F5),
    surface1: Color(0xFFFAF8F5),
    surface2: Color(0xFFE6E0D4),
    surface3: Color(0xFFDAD2C3),
    surfaceInset: Color(0x0A141413),
    stageBoxBg: Color(0xFFE9E2D4),
    stageBoxBorder: Color(0x40CC785C),
    border: Color(0x14141413),
    metroOutline: Color(0x29141413),
    metroBtnBg: Color(0x08141413),
    textPrimary: Color(0xFF141413),
    textPassed: Color(0xB8141413),
    textUpcoming: Color(0x9E141413),
    accent: Color(0xFFCC785C),
    accentText: Color(0xFFCC785C),
    accentFg: Color(0xFFFFFFFF),
    accentSoft: Color(0x26CC785C),
    vocabHlUnplayed: Color(0x8CCC785C),
    vocabHlPassed: Color(0xCCCC785C),
    vocabHlActive: Color(0xFFCC785C),
    locateBarBg: Color(0xF7F7EBE6),
    locateBarBorder: Color(0x73CC785C),
    scrollbarThumb: Color(0x2E141413),
  );
}

String _fitTextAtWordBoundary(
  String text,
  TextStyle style,
  double maxWidth,
  TextDirection textDirection,
) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || !maxWidth.isFinite || maxWidth <= 0) return trimmed;
  final fullPainter = TextPainter(
    text: TextSpan(text: trimmed, style: style),
    maxLines: 1,
    textDirection: textDirection,
  )..layout();
  if (fullPainter.width <= maxWidth) return trimmed;

  final words = trimmed.split(RegExp(r'\s+'));
  if (words.length <= 1) return trimmed;

  int low = 1;
  int high = words.length - 1;
  String best = '${words.first}…';
  while (low <= high) {
    final mid = (low + high) ~/ 2;
    final candidate = '${words.take(mid).join(' ')}…';
    final painter = TextPainter(
      text: TextSpan(text: candidate, style: style),
      maxLines: 1,
      textDirection: textDirection,
    )..layout();
    if (painter.width <= maxWidth) {
      best = candidate;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return best;
}

class _ColorPairTween extends Tween<({Color base, Color vocab})> {
  _ColorPairTween({super.begin, super.end});

  @override
  ({Color base, Color vocab}) lerp(double t) {
    final b = begin ?? end!;
    final e = end ?? begin!;
    return (
      base: Color.lerp(b.base, e.base, t) ?? e.base,
      vocab: Color.lerp(b.vocab, e.vocab, t) ?? e.vocab,
    );
  }
}

/// Custom Metrolist Vertical Pill Slider Thumb Shape (`|`)
class _MetrolistVerticalThumbShape extends SliderComponentShape {
  final double width;
  final double height;
  final Color borderColor;

  const _MetrolistVerticalThumbShape({
    this.width = 4.0,
    this.height = 18.0,
    required this.borderColor,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => Size(width, height);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final Canvas canvas = context.canvas;
    final RRect outerRRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: width + 4, height: height + 4),
      const Radius.circular(9999),
    );
    canvas.drawRRect(outerRRect, Paint()..color = borderColor);

    final RRect thumbRRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: width, height: height),
      const Radius.circular(9999),
    );
    canvas.drawRRect(
      thumbRRect,
      Paint()..color = sliderTheme.thumbColor ?? Colors.white,
    );
  }
}

enum _TranscriptMove { seek, playback, immediate, scrub, settle }

/// A dialogue or example group shares a frame across indexed transcript rows.
class _StageGroupInfo {
  final int boxGroupId;
  final String kind;
  final String badgeText;
  final bool isFirstInBox;
  final bool isLastInBox;

  bool get isDialogue => kind == 'dialogue';

  const _StageGroupInfo({
    required this.boxGroupId,
    required this.kind,
    required this.badgeText,
    required this.isFirstInBox,
    required this.isLastInBox,
  });
}

/// Material 3 Official Motion + `transitions.dev` Motion Tokens
class _M3Motion {
  /// `transitions.dev` `--ease-smooth-out: cubic-bezier(0.22, 1, 0.36, 1)`
  /// Used for P4 card resize, P8 page slide, P16 sliding tabs, P21 accordion, P22 toast
  static const Cubic easeSmoothOut = Cubic(0.22, 1.0, 0.36, 1.0);

  /// `transitions.dev` `--ease-bounce: cubic-bezier(0.34, 1.36, 0.64, 1)`
  /// Used for tactile spring release, active sentence accent bar, and badge pop
  static const Cubic easeBounce = Cubic(0.34, 1.38, 0.64, 1.0);

  static const Duration durMicro = Duration(milliseconds: 100);
  static const Duration durQuick = Duration(milliseconds: 160);
  static const Duration durFast = Duration(milliseconds: 250);
  static const Duration durMedium = Duration(milliseconds: 320);
}

/// Fixed controls can react on press; draggable areas can wait for a confirmed
/// tap, while reading and list rows remain visually still.
enum _TactileFeedback { onPress, onConfirmedTap, none }

class _M3TactileScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;
  final _TactileFeedback feedback;
  final bool hapticOnTap;

  const _M3TactileScale({
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.94,
    this.feedback = _TactileFeedback.onPress,
    this.hapticOnTap = true,
  });

  @override
  State<_M3TactileScale> createState() => _M3TactileScaleState();
}

class _M3TactileScaleState extends State<_M3TactileScale> {
  bool _pressed = false;
  bool _cancelled = false;
  Timer? _confirmedRelease;

  void _setPressed(bool val, {bool cancelled = false}) {
    if (_pressed == val || !mounted) return;
    setState(() { _pressed = val; _cancelled = cancelled; });
  }

  @override
  void dispose() {
    _confirmedRelease?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool allowTapScale = widget.onTap != null &&
        widget.feedback != _TactileFeedback.none &&
        !MediaQuery.disableAnimationsOf(context);
    final bool scaleOnPress = allowTapScale && widget.feedback == _TactileFeedback.onPress;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: scaleOnPress ? (_) => _setPressed(true) : null,
      onTapUp: scaleOnPress ? (_) => _setPressed(false) : null,
      onTapCancel: scaleOnPress ? () => _setPressed(false, cancelled: true) : null,
      onTap: widget.onTap == null
          ? null
          : () {
              if (allowTapScale && widget.feedback == _TactileFeedback.onConfirmedTap) {
                _confirmedRelease?.cancel();
                _setPressed(true);
                _confirmedRelease = Timer(_M3Motion.durMicro, () => _setPressed(false));
              }
              if (widget.hapticOnTap) buttonHaptic();
              widget.onTap!();
            },
      onLongPressDown: scaleOnPress ? (_) => _setPressed(true) : null,
      onLongPressStart: scaleOnPress ? (_) => _setPressed(true) : null,
      onLongPressEnd: scaleOnPress ? (_) => _setPressed(false) : null,
      onLongPressCancel: scaleOnPress ? () => _setPressed(false, cancelled: true) : null,
      onLongPressUp: scaleOnPress ? () => _setPressed(false) : null,
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              widget.onLongPress!();
            },
      child: allowTapScale
          ? AnimatedScale(
              scale: _pressed ? widget.pressedScale : 1.0,
              duration: _pressed
                  ? _M3Motion.durMicro
                  : _cancelled ? Duration.zero : const Duration(milliseconds: 260),
              curve: _pressed ? Curves.easeOut : _M3Motion.easeBounce,
              child: widget.child,
            )
          : widget.child,
    );
  }
}

enum _HeroHoldStage {
  idle,
  pendingTap,
  inProgress,
  complete,
  confirming,
}

/// Custom chunky rounded Replay icon (`↺`, 21x21, 2.85px stroke + rounded arrow head)
/// matching the visual weight of `Play`/`Pause` icons and `FontWeight.w800` text.
class _ChunkyReplayIconPainter extends CustomPainter {
  final Color color;

  const _ChunkyReplayIconPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 24.0;
    final sy = size.height / 24.0;
    canvas.save();
    canvas.scale(sx, sy);

    // Arc: M12 5.25 A6.75 6.75 0 1 1 5.65 14.3
    final arcPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.85
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    final rect = Rect.fromCircle(center: const Offset(12.0, 12.0), radius: 6.75);
    const startAngle = -math.pi / 2; // 12 o'clock (12, 5.25)
    const sweepAngle = 1.62 * math.pi; // ~292 degrees clockwise to ~8:30 o'clock
    canvas.drawArc(rect, startAngle, sweepAngle, false, arcPaint);

    // Arrowhead at top pointing left: M12.4 1.8 L7.6 5.25 L12.4 8.7 Z
    final arrowPath = Path()
      ..moveTo(12.4, 1.8)
      ..lineTo(7.6, 5.25)
      ..lineTo(12.4, 8.7)
      ..close();

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    canvas.drawPath(arrowPath, fillPaint);
    canvas.drawPath(arrowPath, strokePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ChunkyReplayIconPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Custom chunky rounded Play Triangle icon (`▶`) for `New` unplayed episodes
/// inside the `36x36` Course List index badge.
class _ChunkyPlayTrianglePainter extends CustomPainter {
  final Color color;

  const _ChunkyPlayTrianglePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 24.0;
    final sy = size.height / 24.0;
    canvas.save();
    canvas.scale(sx, sy);

    final path = Path()
      ..moveTo(7.4, 5.5)
      ..lineTo(7.4, 18.5)
      ..lineTo(18.2, 12.0)
      ..close();

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    canvas.drawPath(path, fillPaint);
    canvas.drawPath(path, strokePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ChunkyPlayTrianglePainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Kobra Input-OTP inspired staggered 3D perspective character flip
/// for `"Hold"` ↔ `"Release"`.
/// - When `entryEpoch` increments (entering Hold from Idle), `"Hold"` staggers in as the first
///   4 characters (`charIndices 0..3`) of the full sentence (`Hold to replay` / `Hold to start`).
/// - When `word` changes from `"Hold"` to `"Release"` at 100% (`entryEpoch` unchanged),
///   ONLY `"Hold"` → `"Release"` flips in place while the suffix (`_KobraStaggeredSuffixText`) stays locked!
class _KobraPrefixWordSwitcher extends StatefulWidget {
  final String word;
  final TextStyle style;
  final int entryEpoch;
  final int startCharIndex;

  const _KobraPrefixWordSwitcher({
    required this.word,
    required this.style,
    this.entryEpoch = 0,
    this.startCharIndex = 0,
  });

  @override
  State<_KobraPrefixWordSwitcher> createState() =>
      _KobraPrefixWordSwitcherState();
}

class _KobraPrefixWordSwitcherState extends State<_KobraPrefixWordSwitcher>
    with TickerProviderStateMixin {
  late String _currentWord;
  String? _exitingWord;
  int _activeStartCharIndex = 0;
  late AnimationController _enterCtrl;
  late AnimationController _exitCtrl;

  @override
  void initState() {
    super.initState();
    _currentWord = widget.word;
    _activeStartCharIndex = widget.startCharIndex;
    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..forward();
    _exitCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    );
  }

  @override
  void didUpdateWidget(covariant _KobraPrefixWordSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryEpoch != widget.entryEpoch) {
      // Fresh entry into Hold: whole sentence staggers in from left to right without an exiting ghost
      _exitingWord = null;
      _currentWord = widget.word;
      _activeStartCharIndex = widget.startCharIndex;
      _exitCtrl.value = 1.0;
      _enterCtrl.forward(from: 0.0);
    } else if (oldWidget.word != widget.word) {
      // Reached 100% ("Hold" -> "Release"): flip prefix word in place!
      _exitingWord = _currentWord;
      _currentWord = widget.word;
      _activeStartCharIndex = 0;
      _exitCtrl.forward(from: 0.0);
      _enterCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    _exitCtrl.dispose();
    super.dispose();
  }

  Widget _buildStaggeredWord(
    String text,
    AnimationController ctrl, {
    required bool isEntering,
    required int startIdx,
  }) {
    final chars = text.split('');
    final int n = chars.length;
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        final double rawT = ctrl.value;
        if (!isEntering && rawT >= 0.999) {
          return const SizedBox.shrink();
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(n, (i) {
            final int globalIdx = startIdx + i;
            final double delayFrac =
                (globalIdx * (isEntering ? 0.036 : 0.045)).clamp(0.0, 0.56);
            final double spanFrac = 1.0 - delayFrac;
            final double localLinear =
                ((rawT - delayFrac) / spanFrac).clamp(0.0, 1.0);

            if (isEntering) {
              final double curved =
                  _M3Motion.easeBounce.transform(localLinear);
              final double opacity = localLinear.clamp(0.0, 1.0);
              final double dy = (1.0 - curved) * 6.5;
              final double rotX = (1.0 - curved) * (-40.0 * math.pi / 180.0);
              final double scale = 0.90 + 0.10 * curved;

              final matrix = Matrix4.identity()
                ..setEntry(3, 2, 0.004)
                ..translateByDouble(0.0, dy, 0.0, 1.0)
                ..rotateX(rotX)
                ..scaleByDouble(scale, scale, 1.0, 1.0);

              return Opacity(
                opacity: opacity,
                child: Transform(
                  alignment: Alignment.bottomCenter,
                  transform: matrix,
                  child: Text(
                    chars[i],
                    style: widget.style,
                    textHeightBehavior: const TextHeightBehavior(
                      applyHeightToFirstAscent: false,
                      applyHeightToLastDescent: false,
                    ),
                  ),
                ),
              );
            } else {
              final double curved =
                  _M3Motion.easeSmoothOut.transform(localLinear);
              final double opacity = (1.0 - curved).clamp(0.0, 1.0);
              final double dy = -4.5 * curved;
              final double rotX = curved * (26.0 * math.pi / 180.0);
              final double scale = 1.0 - 0.06 * curved;

              final matrix = Matrix4.identity()
                ..setEntry(3, 2, 0.004)
                ..translateByDouble(0.0, dy, 0.0, 1.0)
                ..rotateX(rotX)
                ..scaleByDouble(scale, scale, 1.0, 1.0);

              return Opacity(
                opacity: opacity,
                child: Transform(
                  alignment: Alignment.bottomCenter,
                  transform: matrix,
                  child: Text(
                    chars[i],
                    style: widget.style,
                    textHeightBehavior: const TextHeightBehavior(
                      applyHeightToFirstAscent: false,
                      applyHeightToLastDescent: false,
                    ),
                  ),
                ),
              );
            }
          }),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return OverflowBox(
      alignment: Alignment.centerRight,
      minWidth: 0.0,
      maxWidth: double.infinity,
      child: Stack(
        alignment: Alignment.centerRight,
        clipBehavior: Clip.none,
        children: [
          if (_exitingWord != null)
            _buildStaggeredWord(
              _exitingWord!,
              _exitCtrl,
              isEntering: false,
              startIdx: 0,
            ),
          _buildStaggeredWord(
            _currentWord,
            _enterCtrl,
            isEntering: true,
            startIdx: _activeStartCharIndex,
          ),
        ],
      ),
    );
  }
}

/// CustomPainter for the Sinja Asymmetric Hold-to-Replay / Hold-to-Start sweep filler:
/// - Driven directly by `Listenable.merge([fillListenable, confirmListenable])` inside a permanent `Positioned.fill`.
/// - Bleeds `2px` past the clip bounds when `conf <= 0.001` (left) or `prog >= 0.999` (right)
///   so `ClipRRect` / `Clip.antiAlias` curved corners on the far right (`最右侧`) and far left
///   are 100% covered with zero subpixel gap.
/// - Draws the `1.5px` leading-edge line while actively sweeping and smoothly dissolves it
///   as the fill reaches `100%`, leaving zero stuck border strip on the far right edge.
class _SinjaHoldFillerPainter extends CustomPainter {
  final Animation<double> fillListenable;
  final Animation<double> confirmListenable;
  final Color fillerBg;
  final Color fillerEdge;

  _SinjaHoldFillerPainter({
    required this.fillListenable,
    required this.confirmListenable,
    required this.fillerBg,
    required this.fillerEdge,
  }) : super(repaint: Listenable.merge([fillListenable, confirmListenable]));

  @override
  void paint(Canvas canvas, Size size) {
    final double prog = fillListenable.value.clamp(0.0, 1.0);
    if (prog <= 0.001 || size.width <= 0.0 || size.height <= 0.0) {
      return;
    }
    final double conf = confirmListenable.value.clamp(0.0, 1.0);
    final double leftX = conf * size.width;
    final double rightX = prog * size.width;
    if (rightX - leftX <= 0.1) {
      return;
    }

    final double drawLeft = conf <= 0.001 ? -2.0 : leftX;
    final double drawRight = prog >= 0.999 ? size.width + 2.0 : rightX;
    final Rect fillRect = Rect.fromLTRB(
      drawLeft,
      -2.0,
      drawRight,
      size.height + 2.0,
    );

    canvas.drawRect(
      fillRect,
      Paint()
        ..color = fillerBg
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );

    if (prog < 0.995) {
      final double edgeFade =
          prog <= 0.955 ? 1.0 : ((0.995 - prog) / 0.04).clamp(0.0, 1.0);
      final double edgeLeft = (rightX - 1.5).clamp(drawLeft, rightX);
      if (rightX > edgeLeft && edgeFade > 0.01) {
        canvas.drawRect(
          Rect.fromLTRB(edgeLeft, -2.0, rightX, size.height + 2.0),
          Paint()
            ..color = fillerEdge.withValues(alpha: fillerEdge.a * edgeFade)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SinjaHoldFillerPainter oldDelegate) {
    return oldDelegate.fillerBg != fillerBg ||
        oldDelegate.fillerEdge != fillerEdge ||
        oldDelegate.fillListenable != fillListenable ||
        oldDelegate.confirmListenable != confirmListenable;
  }
}

/// Companion Kobra staggered character widget for the locked two-word suffix (`"to"` + `"replay"/"start"`):
/// - Uses explicit, identical `SizedBox(width: wordGap)` before `"to"` and before `"replay"/"start"`
///   so the spacing between `Hold/Release` ↔ `to` and `to` ↔ `replay/start` is 100% equal in physical pixels.
/// - Keeps a constant widget tree depth (`Opacity -> Transform -> Text`) across all `rawT` values
///   so Flutter never remounts characters when the entrance animation finishes.
class _KobraStaggeredSuffixText extends StatefulWidget {
  final String word1;
  final String word2;
  final double wordGap;
  final TextStyle style;
  final int entryEpoch;
  final int startCharIndex;

  const _KobraStaggeredSuffixText({
    required this.word1,
    required this.word2,
    required this.wordGap,
    required this.style,
    required this.entryEpoch,
    this.startCharIndex = 4,
  });

  @override
  State<_KobraStaggeredSuffixText> createState() =>
      _KobraStaggeredSuffixTextState();
}

class _KobraStaggeredSuffixTextState extends State<_KobraStaggeredSuffixText>
    with SingleTickerProviderStateMixin {
  late AnimationController _enterCtrl;

  @override
  void initState() {
    super.initState();
    _enterCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..forward();
  }

  @override
  void didUpdateWidget(covariant _KobraStaggeredSuffixText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryEpoch != widget.entryEpoch) {
      _enterCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    super.dispose();
  }

  Widget _buildAnimatedChar(String ch, int globalIdx, double rawT) {
    final double delayFrac = (globalIdx * 0.036).clamp(0.0, 0.56);
    final double spanFrac = 1.0 - delayFrac;
    final double localLinear = ((rawT - delayFrac) / spanFrac).clamp(0.0, 1.0);
    final double curved = _M3Motion.easeBounce.transform(localLinear);
    final double opacity = localLinear.clamp(0.0, 1.0);
    final double dy = (1.0 - curved) * 6.5;
    final double rotX = (1.0 - curved) * (-40.0 * math.pi / 180.0);
    final double scale = 0.90 + 0.10 * curved;

    final matrix = Matrix4.identity()
      ..setEntry(3, 2, 0.004)
      ..translateByDouble(0.0, dy, 0.0, 1.0)
      ..rotateX(rotX)
      ..scaleByDouble(scale, scale, 1.0, 1.0);

    return Opacity(
      opacity: opacity,
      child: Transform(
        alignment: Alignment.bottomCenter,
        transform: matrix,
        child: Text(
          ch,
          style: widget.style,
          textHeightBehavior: const TextHeightBehavior(
            applyHeightToFirstAscent: false,
            applyHeightToLastDescent: false,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chars1 = widget.word1.split('');
    final chars2 = widget.word2.split('');
    return AnimatedBuilder(
      animation: _enterCtrl,
      builder: (context, _) {
        final double rawT = _enterCtrl.value;
        final List<Widget> children = [
          SizedBox(width: widget.wordGap),
        ];
        for (int i = 0; i < chars1.length; i++) {
          children.add(
            _buildAnimatedChar(chars1[i], widget.startCharIndex + i, rawT),
          );
        }
        children.add(SizedBox(width: widget.wordGap));
        final int word2BaseIdx = widget.startCharIndex + chars1.length;
        for (int i = 0; i < chars2.length; i++) {
          children.add(
            _buildAnimatedChar(chars2[i], word2BaseIdx + i, rawT),
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: children,
        );
      },
    );
  }
}

/// Continuous Curvature Squircle Border (iOS Continuous Corners / Figma 60% Corner Smoothing):
/// Eliminates harsh C0 curvature discontinuities at the tangent junctions of standard
/// circular-arc rounded rectangles, delivering G2/C2 smooth continuous corner curves
/// without altering the visual corner curvature or peak radius.
class SmoothSquircleBorder extends OutlinedBorder {
  final double radius;
  final double cornerSmoothing;

  const SmoothSquircleBorder({
    super.side,
    required this.radius,
    this.cornerSmoothing = 0.6,
  });

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);

  @override
  ShapeBorder scale(double t) {
    return SmoothSquircleBorder(
      side: side.scale(t),
      radius: radius * t,
      cornerSmoothing: cornerSmoothing,
    );
  }

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is SmoothSquircleBorder) {
      return SmoothSquircleBorder(
        side: BorderSide.lerp(a.side, side, t),
        radius: ui.lerpDouble(a.radius, radius, t) ?? radius,
        cornerSmoothing:
            ui.lerpDouble(a.cornerSmoothing, cornerSmoothing, t) ?? cornerSmoothing,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is SmoothSquircleBorder) {
      return SmoothSquircleBorder(
        side: BorderSide.lerp(side, b.side, t),
        radius: ui.lerpDouble(radius, b.radius, t) ?? radius,
        cornerSmoothing:
            ui.lerpDouble(cornerSmoothing, b.cornerSmoothing, t) ?? cornerSmoothing,
      );
    }
    return super.lerpTo(b, t);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) {
    return computePath(rect.deflate(side.width));
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    return computePath(rect);
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width == 0.0) return;
    final paint = side.toPaint();
    final path = getOuterPath(rect, textDirection: textDirection);
    canvas.drawPath(path, paint);
  }

  @override
  SmoothSquircleBorder copyWith({
    BorderSide? side,
    double? radius,
    double? cornerSmoothing,
  }) {
    return SmoothSquircleBorder(
      side: side ?? this.side,
      radius: radius ?? this.radius,
      cornerSmoothing: cornerSmoothing ?? this.cornerSmoothing,
    );
  }

  Path computePath(Rect rect) {
    final double width = rect.width;
    final double height = rect.height;
    if (width <= 0 || height <= 0) return Path();

    final double maxR = math.min(width, height) / 2.0;
    final double r = radius.clamp(0.0, maxR);
    if (r <= 0.001) {
      return Path()..addRect(rect);
    }

    // Determine effective smoothing. If (1 + s) * r > maxR, gracefully scale smoothing down.
    double s = cornerSmoothing.clamp(0.0, 1.0);
    final double maxPossibleSmoothing = (maxR / r - 1.0).clamp(0.0, 1.0);
    s = math.min(s, maxPossibleSmoothing);

    if (s <= 0.001) {
      return Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(r)));
    }

    final double p = (1.0 + s) * r;

    final double angleAlpha = 45.0 * s;
    final double angleBeta = 90.0 * (1.0 - s);
    final double angleTheta = (90.0 - angleBeta) / 2.0;

    final double alphaRad = angleAlpha * math.pi / 180.0;
    final double betaRad = angleBeta * math.pi / 180.0;
    final double thetaRad = angleTheta * math.pi / 180.0;

    final double dDivC = math.tan(alphaRad);
    final double hLongest = r * math.tan(thetaRad / 2.0);

    final double l = math.sin(betaRad / 2.0) * r * math.sqrt(2.0);
    final double c = hLongest * math.cos(alphaRad);
    final double d = c * dDivC;
    final double b = ((p - l) - (1.0 + dDivC) * c) / 3.0;
    final double a = 2.0 * b;

    final double left = rect.left;
    final double top = rect.top;
    final double right = rect.right;
    final double bottom = rect.bottom;

    final path = Path();
    path.moveTo(left + width / 2.0, top);

    // Top-Right corner
    path.lineTo(right - p, top);
    path.cubicTo(
      right - (p - a),
      top,
      right - (p - a - b),
      top,
      right - (p - a - b - c),
      top + d,
    );
    path.arcTo(
      Rect.fromCircle(center: Offset(right - r, top + r), radius: r),
      (270.0 + angleTheta) * math.pi / 180.0,
      angleBeta * math.pi / 180.0,
      false,
    );
    path.cubicTo(
      right,
      top + (p - a - b),
      right,
      top + (p - a),
      right,
      top + p,
    );

    // Bottom-Right corner
    path.lineTo(right, bottom - p);
    path.cubicTo(
      right,
      bottom - (p - a),
      right,
      bottom - (p - a - b),
      right - d,
      bottom - (p - a - b - c),
    );
    path.arcTo(
      Rect.fromCircle(center: Offset(right - r, bottom - r), radius: r),
      (0.0 + angleTheta) * math.pi / 180.0,
      angleBeta * math.pi / 180.0,
      false,
    );
    path.cubicTo(
      right - (p - a - b),
      bottom,
      right - (p - a),
      bottom,
      right - p,
      bottom,
    );

    // Bottom-Left corner
    path.lineTo(left + p, bottom);
    path.cubicTo(
      left + (p - a),
      bottom,
      left + (p - a - b),
      bottom,
      left + (p - a - b - c),
      bottom - d,
    );
    path.arcTo(
      Rect.fromCircle(center: Offset(left + r, bottom - r), radius: r),
      (90.0 + angleTheta) * math.pi / 180.0,
      angleBeta * math.pi / 180.0,
      false,
    );
    path.cubicTo(
      left,
      bottom - (p - a - b),
      left,
      bottom - (p - a),
      left,
      bottom - p,
    );

    // Top-Left corner
    path.lineTo(left, top + p);
    path.cubicTo(
      left,
      top + (p - a),
      left,
      top + (p - a - b),
      left + d,
      top + (p - a - b - c),
    );
    path.arcTo(
      Rect.fromCircle(center: Offset(left + r, top + r), radius: r),
      (180.0 + angleTheta) * math.pi / 180.0,
      angleBeta * math.pi / 180.0,
      false,
    );
    path.cubicTo(
      left + (p - a - b),
      top,
      left + (p - a),
      top,
      left + p,
      top,
    );

    path.close();
    return path;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other.runtimeType != runtimeType) return false;
    return other is SmoothSquircleBorder &&
        other.side == side &&
        other.radius == radius &&
        other.cornerSmoothing == cornerSmoothing;
  }

  @override
  int get hashCode => Object.hash(side, radius, cornerSmoothing);
}

/// Hero Play/Pause Button with Hold-to-Replay (`sinja.io` Asymmetric Filler + Kobra 3D Flip
/// with whole-sentence `"Hold to replay"` entry, Mode 2 locked `" to replay"` on `"Release"`,
/// Option B chunky `↺` icon, explicit equal `4.5px` word spacing, and zero vibration on finger release).
class _HoldToReplayHeroButton extends StatefulWidget {
  final bool isPlaying;
  final AppPalette palette;
  final VoidCallback onTap;
  final VoidCallback onConfirmReplay;
  final bool isEnded;
  final bool isLoading;
  final bool fitHoldContent;

  const _HoldToReplayHeroButton({
    this.isEnded = false,
    this.isLoading = false,
    this.fitHoldContent = false,
    required this.isPlaying,
    required this.palette,
    required this.onTap,
    required this.onConfirmReplay,
  });

  @override
  State<_HoldToReplayHeroButton> createState() =>
      _HoldToReplayHeroButtonState();
}

class _HoldToReplayHeroButtonState extends State<_HoldToReplayHeroButton>
    with TickerProviderStateMixin {
  static const double _kHeroWordGap = 4.5;

  _HeroHoldStage _stage = _HeroHoldStage.idle;
  bool _isPressing = false;
  int? _activePointerId;
  Offset _tapOrigin = Offset.zero;
  Timer? _tapThresholdTimer;
  int _holdEntryEpoch = 0;

  // 1) Filler progress (0.0 -> 1.0 over 900ms, or retract to 0.0 over 200ms)
  late AnimationController _fillCtrl;
  // 2) Confirm forward exit sweep (left: 0% -> 100% over 200ms)
  late AnimationController _confirmCtrl;
  // 3) Stage transition between Idle ("Play"/"Pause") and Hold ("↺ Hold/Release to replay")
  late AnimationController _stageSwitchCtrl;
  bool _showingHoldContent = false;
  int _stageDirection = 1; // +1 forward (enter hold / confirm), -1 back (cancel)
  // 4) Counter-clockwise 360° spin on the chunky `↺` icon when reaching Complete
  late AnimationController _iconSpinCtrl;

  @override
  void initState() {
    super.initState();
    _fillCtrl = AnimationController(vsync: this, value: 0.0)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            _stage == _HeroHoldStage.inProgress) {
          _onHoldReachedComplete();
        }
      });
    _confirmCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 0.0,
    );
    _stageSwitchCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      value: 1.0,
    );
    _iconSpinCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 0.0,
    );
  }

  @override
  void dispose() {
    _tapThresholdTimer?.cancel();
    _fillCtrl.dispose();
    _confirmCtrl.dispose();
    _stageSwitchCtrl.dispose();
    _iconSpinCtrl.dispose();
    super.dispose();
  }

  double _measureStaggeredWordWidth(
    BuildContext context,
    String word,
    TextStyle style,
  ) {
    TextStyle effectiveStyle = style;
    if (style.inherit) {
      effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    }
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle =
          effectiveStyle.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final scaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    double total = 0.0;
    for (final ch in word.split('')) {
      final tp = TextPainter(
        text: TextSpan(text: ch, style: effectiveStyle),
        maxLines: 1,
        textDirection: dir,
        textScaler: scaler,
        locale: locale,
        textHeightBehavior: const TextHeightBehavior(
          applyHeightToFirstAscent: false,
          applyHeightToLastDescent: false,
        ),
      )..layout();
      total += tp.width;
    }
    return total;
  }

  void _startHoldCountdown() {
    if (!mounted || _stage != _HeroHoldStage.pendingTap) return;
    _iconSpinCtrl.value = 0.0;
    setState(() {
      _stage = _HeroHoldStage.inProgress;
      _showingHoldContent = true;
      _stageDirection = 1;
      _holdEntryEpoch++;
    });
    _confirmCtrl.value = 0.0;
    _stageSwitchCtrl.forward(from: 0.0);
    _fillCtrl.animateTo(
      1.0,
      duration: const Duration(milliseconds: 900),
      curve: Curves.linear,
    );
  }

  void _onHoldReachedComplete() {
    if (!mounted || _stage != _HeroHoldStage.inProgress) return;
    // Only haptic anchor during hold (while finger is still pressed down)
    buttonHaptic();
    setState(() {
      _stage = _HeroHoldStage.complete;
    });
    _iconSpinCtrl.forward(from: 0.0);
  }

  void _cancelHold() {
    _tapThresholdTimer?.cancel();
    _tapThresholdTimer = null;
    if (_stage == _HeroHoldStage.idle) return;

    final bool wasHoldVisible = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;

    setState(() {
      _stage = _HeroHoldStage.idle;
      _isPressing = false;
      _activePointerId = null;
      if (wasHoldVisible) {
        _showingHoldContent = false;
        _stageDirection = -1;
      }
    });

    if (wasHoldVisible) {
      _stageSwitchCtrl.forward(from: 0.0);
    }

    _fillCtrl.animateTo(
      0.0,
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
    );
  }

  void _confirmHold() {
    _tapThresholdTimer?.cancel();
    _tapThresholdTimer = null;
    // Zero vibration on finger release!
    setState(() {
      _stage = _HeroHoldStage.confirming;
      _isPressing = false;
      _activePointerId = null;
      _showingHoldContent = false;
      _stageDirection = 1;
    });

    _stageSwitchCtrl.forward(from: 0.0);
    widget.onConfirmReplay();

    _confirmCtrl
        .animateTo(
          1.0,
          duration: const Duration(milliseconds: 280),
          curve: _M3Motion.easeSmoothOut,
        )
        .then((_) {
      if (!mounted) return;
      _fillCtrl.value = 0.0;
      _confirmCtrl.value = 0.0;
      if (_stage == _HeroHoldStage.confirming) {
        setState(() {
          _stage = _HeroHoldStage.idle;
        });
      }
    });
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _tapOrigin = event.position;
    _tapThresholdTimer?.cancel();

    if (_stage == _HeroHoldStage.confirming) {
      _fillCtrl.value = 0.0;
      _confirmCtrl.value = 0.0;
    }

    setState(() {
      _isPressing = true;
      _stage = _HeroHoldStage.pendingTap;
    });

    // 150ms Tap-Hold threshold so normal Play/Pause taps never flash Hold UI
    _tapThresholdTimer = Timer(const Duration(milliseconds: 150), () {
      _tapThresholdTimer = null;
      _startHoldCountdown();
    });
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_stage == _HeroHoldStage.pendingTap &&
        (event.position - _tapOrigin).distance > kTouchSlop) {
      _cancelHold();
      return;
    }
    if (_stage != _HeroHoldStage.pendingTap &&
        _stage != _HeroHoldStage.inProgress &&
        _stage != _HeroHoldStage.complete) {
      return;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final pos = event.localPosition;
    final inside = pos.dx >= 0 &&
        pos.dx <= box.size.width &&
        pos.dy >= 0 &&
        pos.dy <= box.size.height;
    if (!inside) {
      _cancelHold();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_stage == _HeroHoldStage.pendingTap) {
      // The player confirms a short tap once the requested action takes effect.
      _tapThresholdTimer?.cancel();
      _tapThresholdTimer = null;
      setState(() {
        _isPressing = false;
        _activePointerId = null;
        _stage = _HeroHoldStage.idle;
      });
      widget.onTap();
    } else if (_stage == _HeroHoldStage.inProgress) {
      // Released before 100% -> cancel hold, do NOT toggle Play/Pause
      _cancelHold();
    } else if (_stage == _HeroHoldStage.complete) {
      // Released at 100% inside button -> confirm replay!
      _confirmHold();
    } else {
      setState(() {
        _isPressing = false;
        _activePointerId = null;
      });
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _cancelHold();
  }

  bool get _usesIOSHeroTypography =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Widget _buildIdleContent(AppPalette p) {
    final label = widget.isLoading
        ? 'Loading'
        : widget.isEnded
            ? 'Replay'
            : widget.isPlaying
                ? 'Pause'
                : 'Play';
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero : const Duration(milliseconds: 400);
    final useIOS = _usesIOSHeroTypography;
    // The 30 pt painter already includes ~8 pt of whitespace on each side
    // (~5 for loading/replay). Move that part of the gap to the trailing edge
    // so the visible glyphs stay centered as the label changes width.
    final opticalInset = useIOS
        ? (widget.isLoading || widget.isEnded ? 5.0 : 8.0)
        : 0.0;
    return Row(
      key: const ValueKey('hero_idle_content'),
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          switchInCurve: _M3Motion.easeBounce,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, anim) => ScaleTransition(
            scale: Tween<double>(begin: 0.35, end: 1.0).animate(anim),
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: widget.isLoading
              ? EpHeroLoadingIcon(
                  key: const ValueKey('hero_audio_loading'),
                  color: p.accentFg,
                  size: 30,
                )
              : widget.isEnded
                  ? EpReplayIcon(
                      key: ValueKey('hero_icon_${widget.isPlaying}_${widget.isEnded}'),
                      color: p.accentFg,
                      size: 30,
                    )
                  : EpMorphingPlayPauseIcon(
                      key: const ValueKey('hero_play_pause_morph'),
                      isPlaying: widget.isPlaying, size: 30, color: p.accentFg,
                    ),
        ),
        SizedBox(width: 8 - opticalInset),
        capsuleLabelSize(
          duration: duration,
          curve: _M3Motion.easeSmoothOut,
          alignment: Alignment.centerLeft,
          child: AnimatedSwitcher(
            duration: duration,
            switchInCurve: _M3Motion.easeSmoothOut,
            switchOutCurve: Curves.easeIn,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: [
                for (final child in previous)
                  Positioned(left: 0, top: 0, bottom: 0, child: ExcludeSemantics(child: child)),
                if (current != null) current,
              ],
            ),
            child: Text(
              label,
              key: ValueKey('hero_label_$label'),
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              textHeightBehavior: kOpticalCapsuleTextHeightBehavior,
              style: TextStyle(
                // EpCjkFallback also covers Latin, but only at Regular.
                // Keep these English labels on iOS's weight-aware text face.
                fontFamily: useIOS ? 'CupertinoSystemText' : null,
                fontFamilyFallback: useIOS ? const <String>[] : null,
                fontSize: 16,
                height: 1,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
                color: p.accentFg,
              ),
            ),
          ),
        ),
        if (useIOS) SizedBox(width: opticalInset),
      ],
    );
  }

  Widget _buildHoldContent(BuildContext context, AppPalette p) {
    final holdTextStyle = TextStyle(
      fontSize: 14.5,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.2,
      color: p.accentFg,
    );
    final double holdW =
        _measureStaggeredWordWidth(context, 'Hold', holdTextStyle);
    final double releaseW =
        _measureStaggeredWordWidth(context, 'Release', holdTextStyle);
    const double iconSize = 21.0;
    const double iconGap = 8.0;
    // Fixed outer reserve width on the left of " to replay" so " to replay" NEVER moves!
    final double reserveW = iconSize + iconGap + releaseW;
    final bool isComplete = _stage == _HeroHoldStage.complete;
    final double balanceOffsetPx = isComplete ? 0 : (releaseW - holdW) / 2;
    final String activePrefix = isComplete ? 'Release' : 'Hold';

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: -balanceOffsetPx),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero : const Duration(milliseconds: 280),
      curve: _M3Motion.easeSmoothOut,
      builder: (context, offset, child) =>
          Transform.translate(offset: Offset(offset, 0), child: child),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: reserveW,
            height: 24,
            child: Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedBuilder(
                    animation: Listenable.merge([_stageSwitchCtrl, _iconSpinCtrl]),
                    builder: (context, child) {
                      // 1) Smooth 3D entrance flip when entering Hold
                      final double enterT = _showingHoldContent
                          ? _M3Motion.easeSmoothOut
                              .transform(_stageSwitchCtrl.value.clamp(0.0, 1.0))
                          : 1.0;
                      final double enterDy = (1.0 - enterT) * 6.0;
                      final double enterRotX =
                          (1.0 - enterT) * (-35.0 * math.pi / 180.0);
                      final double enterScale = 0.86 + 0.14 * enterT;

                      // 2) Single continuous 360° CCW spin + sine scale swell at 100%
                      final double spinRaw = _iconSpinCtrl.value.clamp(0.0, 1.0);
                      final double spinEased =
                          _M3Motion.easeSmoothOut.transform(spinRaw);
                      final double spinAngle = -2.0 * math.pi * spinEased;
                      final double spinScale =
                          1.0 + 0.12 * math.sin(math.pi * spinEased);
                      final double totalScale = enterScale * spinScale;

                      final matrix = Matrix4.identity()
                        ..setEntry(3, 2, 0.004)
                        ..translateByDouble(0.0, enterDy, 0.0, 1.0)
                        ..rotateX(enterRotX)
                        ..rotateZ(spinAngle)
                        ..scaleByDouble(totalScale, totalScale, 1.0, 1.0);

                      return Opacity(
                        opacity: enterT.clamp(0.0, 1.0),
                        child: Transform(
                          alignment: Alignment.center,
                          transform: matrix,
                          child: child,
                        ),
                      );
                    },
                    child: SizedBox(
                      key: const ValueKey('hero_hold_icon'),
                      width: iconSize,
                      height: iconSize,
                      child: CustomPaint(
                        painter: _ChunkyReplayIconPainter(color: p.accentFg),
                      ),
                    ),
                  ),
                  const SizedBox(width: iconGap),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 280),
                    curve: _M3Motion.easeSmoothOut,
                    width: isComplete ? releaseW : holdW,
                    height: 24,
                    alignment: Alignment.centerRight,
                    child: _KobraPrefixWordSwitcher(
                      word: activePrefix,
                      style: holdTextStyle,
                      entryEpoch: _holdEntryEpoch,
                      startCharIndex: 0,
                    ),
                  ),
                ],
              ),
            ),
          ),
          _KobraStaggeredSuffixText(
            word1: 'to',
            word2: 'replay',
            wordGap: _kHeroWordGap,
            style: holdTextStyle,
            entryEpoch: _holdEntryEpoch,
            startCharIndex: 4,
          ),
        ],
      ),
    );
  }

  /// Constant-depth `Stack` transition between `idleChild` and `holdChild`:
  /// Never removes the `Stack` or changes the widget tree depth at `rawT >= 0.999`,
  /// completely preventing subtree remounts (no double-flash and reliable retries!).
  Widget _buildKobraStageTransition({
    required Widget idleChild,
    required Widget holdChild,
  }) {
    return AnimatedBuilder(
      animation: _stageSwitchCtrl,
      builder: (context, _) {
        final double rawT = _stageSwitchCtrl.value.clamp(0.0, 1.0);
        final double exitLinear = (rawT / 0.72).clamp(0.0, 1.0);
        final double exitCurved = _M3Motion.easeSmoothOut.transform(exitLinear);
        final double exitDy = exitCurved * (-5.0 * _stageDirection);
        final double exitRotX =
            exitCurved * (22.0 * _stageDirection * math.pi / 180.0);
        final double exitScale = 1.0 - 0.04 * exitCurved;
        final exitMatrix = Matrix4.identity()
          ..setEntry(3, 2, 0.004)
          ..translateByDouble(0.0, exitDy, 0.0, 1.0)
          ..rotateX(exitRotX)
          ..scaleByDouble(exitScale, exitScale, 1.0, 1.0);

        final double enterCurved = _M3Motion.easeBounce.transform(rawT);
        final double enterDy = (1.0 - enterCurved) * (8.0 * _stageDirection);
        final double enterRotX =
            (1.0 - enterCurved) * (-36.0 * _stageDirection * math.pi / 180.0);
        final double enterScale = 0.94 + 0.06 * enterCurved;
        final enterMatrix = Matrix4.identity()
          ..setEntry(3, 2, 0.004)
          ..translateByDouble(0.0, enterDy, 0.0, 1.0)
          ..rotateX(enterRotX)
          ..scaleByDouble(enterScale, enterScale, 1.0, 1.0);

        final double idleOpacity = _showingHoldContent
            ? (1.0 - exitCurved).clamp(0.0, 1.0)
            : rawT.clamp(0.0, 1.0);
        final Matrix4 idleMatrix =
            _showingHoldContent ? exitMatrix : enterMatrix;

        final double holdOpacity = _showingHoldContent
            ? 1.0
            : (1.0 - exitCurved).clamp(0.0, 1.0);
        final Matrix4 holdMatrix =
            _showingHoldContent ? Matrix4.identity() : exitMatrix;

        return Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            KeyedSubtree(
              key: const ValueKey('hero_slot_idle'),
              child: Offstage(
                offstage: _showingHoldContent && exitLinear >= 0.999,
                child: IgnorePointer(
                  ignoring: _showingHoldContent,
                  child: Opacity(
                    opacity: idleOpacity,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: idleMatrix,
                      child: idleChild,
                    ),
                  ),
                ),
              ),
            ),
            KeyedSubtree(
              key: const ValueKey('hero_slot_hold'),
              child: Offstage(
                offstage: !_showingHoldContent && exitLinear >= 0.999,
                child: IgnorePointer(
                  ignoring: !_showingHoldContent,
                  child: Opacity(
                    opacity: holdOpacity,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: holdMatrix,
                      child: holdChild,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final double radius = widget.isPlaying ? 18.0 : 30.0;
    final fitContent = widget.fitHoldContent || _usesIOSHeroTypography;
    final Color fillerBg =
        p.isDark ? const Color(0x38060608) : const Color(0x33141413);
    final Color fillerEdge =
        p.isDark ? const Color(0x61060608) : const Color(0x52141413);

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: AnimatedScale(
        scale: _isPressing ? 0.975 : 1.0,
        duration: _isPressing
            ? const Duration(milliseconds: 110)
            : const Duration(milliseconds: 240),
        curve: _isPressing ? Curves.easeOut : _M3Motion.easeSmoothOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 320),
          curve: _M3Motion.easeSmoothOut,
          width: double.infinity,
          height: 60,
          clipBehavior: Clip.antiAlias,
          decoration: ShapeDecoration(
            color: p.accent,
            shape: SmoothSquircleBorder(
              radius: radius,
              cornerSmoothing: 0.6,
            ),
            shadows: [
              BoxShadow(
                color: p.accentSoft,
                blurRadius: widget.isPlaying ? 24 : 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Stack(
            fit: StackFit.expand,
            alignment: Alignment.center,
            children: [
              // Asymmetric Hold-to-Replay Filler Layer (sinja.io)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _SinjaHoldFillerPainter(
                      fillListenable: _fillCtrl,
                      confirmListenable: _confirmCtrl,
                      fillerBg: fillerBg,
                      fillerEdge: fillerEdge,
                    ),
                  ),
                ),
              ),

              // Foreground Stage (Idle Play/Pause ↔ Mode 2 + Option B Hold/Release to replay)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: _buildKobraStageTransition(
                    idleChild: fitContent
                        ? FittedBox(fit: BoxFit.scaleDown, child: _buildIdleContent(p))
                        : _buildIdleContent(p),
                    holdChild: fitContent
                        ? FittedBox(fit: BoxFit.scaleDown, child: _buildHoldContent(context, p))
                        : _buildHoldContent(context, p),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _libraryRowHeight = 88.0;
const _libraryHeaderHeight = 24.0;
const _libraryTopPadding = 14.0;

/// Track the first full row by lesson. PageStorage's pixel offset alone would
/// double the lesson number when the list gains its second column.
class _WebLibraryController extends ScrollController {
  _WebLibraryController() : super(keepScrollOffset: false) {
    addListener(() {
      final pixels = positions.last.pixels;
      _atEnd = maxOffset > 0 && pixels >= maxOffset - .5;
      final row = ((pixels - _libraryTopPadding - _libraryHeaderHeight) /
              _libraryRowHeight)
          .ceil();
      _lesson = row * columns;
      _offsetInRow = pixels - row * _libraryRowHeight;
    });
  }

  int columns = 1;
  double maxOffset = 0;
  bool _atEnd = false;
  int _lesson = 0;
  double _offsetInRow = 0;

  @override
  double get initialScrollOffset => _atEnd
      ? maxOffset
      : ((_lesson ~/ columns) * _libraryRowHeight + _offsetInRow)
          .clamp(0.0, maxOffset);
}

/// Course List Card with Hold-to-Replay (Scheme A1 Refined):
/// - Option 1: No press-down shrink (`scale = 1.0`) so normal taps open the Player screen crisply
///   and scrolling the list never causes card jitter.
/// - `150ms` silent tap/scroll observation window + `8px` scroll slop guard + `900ms` linear Sinja sweep fill.
/// - Left `36x36` Index Squircle flips in 3D from `'01'`/`'✓'` to the custom chunky `↺` icon
///   (and spins `360°` CCW + lights up solid `p.accent` upon reaching `100%`).
/// - Right Status Pill smoothly morphs from `statusLabel` (`New` / `Resume 42%` / `Done 100%`)
///   to `Hold to replay` → `Release to replay`, maintaining 100% symmetric `7.0px` left & right
///   inner margins while locking `" to replay"` at `0.0px` horizontal shift.
class _HoldToReplayCourseCard extends StatefulWidget {
  final LessonSummary item;
  final AppPalette palette;
  final bool isDone;
  final bool isCurrent;
  final bool highlightStatusPill;
  final String statusLabel;
  final double displayBarValue;
  final VoidCallback onTap;
  final VoidCallback onConfirmReplay;

  const _HoldToReplayCourseCard({
    super.key,
    required this.item,
    required this.palette,
    required this.isDone,
    required this.isCurrent,
    required this.highlightStatusPill,
    required this.statusLabel,
    required this.displayBarValue,
    required this.onTap,
    required this.onConfirmReplay,
  });

  @override
  State<_HoldToReplayCourseCard> createState() =>
      _HoldToReplayCourseCardState();
}

class _HoldToReplayCourseCardState extends State<_HoldToReplayCourseCard>
    with TickerProviderStateMixin {
  static const double _kPillWordGap = 3.5;

  _HeroHoldStage _stage = _HeroHoldStage.idle;
  int? _activePointerId;
  Offset _downGlobalPos = Offset.zero;
  Timer? _tapThresholdTimer;
  int _holdEntryEpoch = 0;
  bool _holdPlayedSnapshot = false;

  // 1) Card Sweep Filler progress (0.0 -> 1.0 over 900ms, or retract to 0.0 over 200ms)
  late AnimationController _fillCtrl;
  // 2) Confirm forward exit sweep (left: 0% -> 100% over 200ms)
  late AnimationController _confirmCtrl;
  // 3) Stage transition for Left Badge ('01'/'✓' ↔ '↺'/'▶') & Right Pill (statusLabel ↔ 'Hold/Release to replay/start')
  late AnimationController _stageSwitchCtrl;
  bool _showingHoldContent = false;
  int _stageDirection = 1;
  // 4) Action animation on the left 36x36 badge icon at 100% (360° CCW spin for `↺`, spring pop for `▶`)
  late AnimationController _iconSpinCtrl;

  bool get _isCurrentlyPlayed =>
      widget.isDone || widget.displayBarValue > 0.001;

  // Most cards only pass through the viewport. Allocate the hold machinery
  // after the scroll-slop window, and unmount its character runs on retraction.
  bool _prepared = false;
  bool get _paintHold =>
      _showingHoldContent || (_prepared && _stageSwitchCtrl.isAnimating);

  void _prepareHold() {
    if (_prepared) return;
    _prepared = true;
    _fillCtrl = AnimationController(vsync: this, value: 0.0)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            _stage == _HeroHoldStage.inProgress) {
          _onHoldReachedComplete();
        }
      });
    _confirmCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 0.0,
    );
    _stageSwitchCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && !_showingHoldContent) {
          setState(() {});
        }
      });
    _iconSpinCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant _HoldToReplayCourseCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_stage == _HeroHoldStage.idle && !_showingHoldContent) {
      _holdPlayedSnapshot = _isCurrentlyPlayed;
    }
  }

  @override
  void dispose() {
    _tapThresholdTimer?.cancel();
    if (_prepared) {
      _fillCtrl.dispose();
      _confirmCtrl.dispose();
      _stageSwitchCtrl.dispose();
      _iconSpinCtrl.dispose();
    }
    super.dispose();
  }

  TextStyle _resolveEffectiveTextStyle(BuildContext context, TextStyle style) {
    TextStyle effective = style;
    if (style.inherit) {
      effective = DefaultTextStyle.of(context).style.merge(style);
    }
    if (MediaQuery.boldTextOf(context)) {
      effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return effective;
  }

  /// Measures the exact width of a single `Text` widget with the current `TextScaler` and `DefaultTextStyle`.
  double _measureSingleTextWidth(
    BuildContext context,
    String text,
    TextStyle style,
  ) {
    final effectiveStyle = _resolveEffectiveTextStyle(context, style);
    final tp = TextPainter(
      text: TextSpan(text: text, style: effectiveStyle),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior: const TextHeightBehavior(
        applyHeightToFirstAscent: false,
        applyHeightToLastDescent: false,
      ),
    )..layout();
    final width = tp.width;
    tp.dispose();
    return width;
  }

  /// Measures the exact width of `_KobraPrefixWordSwitcher` / `_KobraStaggeredSuffixText`
  /// (which lay out individual character `Text` widgets in a `Row(mainAxisSize: MainAxisSize.min)`).
  double _measureStaggeredWordWidth(
    BuildContext context,
    String word,
    TextStyle style,
  ) {
    final effectiveStyle = _resolveEffectiveTextStyle(context, style);
    final scaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    double total = 0.0;
    for (final ch in word.split('')) {
      final tp = TextPainter(
        text: TextSpan(text: ch, style: effectiveStyle),
        maxLines: 1,
        textDirection: dir,
        textScaler: scaler,
        locale: locale,
        textHeightBehavior: const TextHeightBehavior(
          applyHeightToFirstAscent: false,
          applyHeightToLastDescent: false,
        ),
      )..layout();
      total += tp.width;
      tp.dispose();
    }
    return total;
  }

  void _startHoldCountdown() {
    if (!mounted || _stage != _HeroHoldStage.pendingTap) return;
    _prepareHold();
    _iconSpinCtrl.value = 0.0;
    setState(() {
      _holdPlayedSnapshot = _isCurrentlyPlayed;
      _stage = _HeroHoldStage.inProgress;
      _showingHoldContent = true;
      _stageDirection = 1;
      _holdEntryEpoch++;
    });
    _confirmCtrl.value = 0.0;
    _stageSwitchCtrl.forward(from: 0.0);
    _fillCtrl.animateTo(
      1.0,
      duration: const Duration(milliseconds: 900),
      curve: Curves.linear,
    );
  }

  void _onHoldReachedComplete() {
    if (!mounted || _stage != _HeroHoldStage.inProgress) return;
    // Only haptic anchor during hold (while finger is still pressed down)
    buttonHaptic();
    setState(() {
      _stage = _HeroHoldStage.complete;
    });
    _iconSpinCtrl.forward(from: 0.0);
  }

  void _cancelHold() {
    _tapThresholdTimer?.cancel();
    _tapThresholdTimer = null;
    if (_stage == _HeroHoldStage.idle) return;
    if (_stage == _HeroHoldStage.pendingTap) {
      _stage = _HeroHoldStage.idle;
      _activePointerId = null;
      return;
    }

    final bool wasHoldVisible = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;

    setState(() {
      _stage = _HeroHoldStage.idle;
      _activePointerId = null;
      if (wasHoldVisible) {
        _showingHoldContent = false;
        _stageDirection = -1;
      }
    });

    if (wasHoldVisible) {
      _stageSwitchCtrl.forward(from: 0.0);
    }

    _iconSpinCtrl.stop();
    _fillCtrl.animateTo(
      0.0,
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
    );
  }

  void _confirmHold() {
    _tapThresholdTimer?.cancel();
    _tapThresholdTimer = null;
    // Zero vibration on finger release!
    // Directly reset card filler and state (no post-release sweep animation since we navigate immediately to Player screen).
    _fillCtrl.value = 0.0;
    _confirmCtrl.value = 0.0;
    _stageSwitchCtrl.value = 1.0;
    _iconSpinCtrl.stop();
    setState(() {
      _stage = _HeroHoldStage.idle;
      _activePointerId = null;
      _showingHoldContent = false;
      _stageDirection = 1;
      _holdPlayedSnapshot = _isCurrentlyPlayed;
    });

    widget.onConfirmReplay();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _downGlobalPos = event.position;
    _tapThresholdTimer?.cancel();

    _stage = _HeroHoldStage.pendingTap;

    // 150ms Tap/Scroll observation threshold (same as Hero Play Button)
    _tapThresholdTimer = Timer(const Duration(milliseconds: 150), () {
      _tapThresholdTimer = null;
      _startHoldCountdown();
    });
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_stage == _HeroHoldStage.idle || _stage == _HeroHoldStage.confirming) {
      return;
    }

    // 8px Scroll Slop Guard during the initial 150ms observation window
    final double moveDist = (event.position - _downGlobalPos).distance;
    if (_stage == _HeroHoldStage.pendingTap && moveDist > 8.0) {
      _cancelHold();
      return;
    }

    // If already holding, cancel if user scrolls vertically or slides finger outside card bounds
    if ((event.position.dy - _downGlobalPos.dy).abs() > 14.0) {
      _cancelHold();
      return;
    }

    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final pos = event.localPosition;
    final inside = pos.dx >= -8.0 &&
        pos.dx <= box.size.width + 8.0 &&
        pos.dy >= -8.0 &&
        pos.dy <= box.size.height + 8.0;
    if (!inside) {
      _cancelHold();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_stage == _HeroHoldStage.pendingTap) {
      // Short tap (<150ms) -> zero vibration on release
      _tapThresholdTimer?.cancel();
      _tapThresholdTimer = null;
      _activePointerId = null;
      _stage = _HeroHoldStage.idle;
      widget.onTap();
    } else if (_stage == _HeroHoldStage.inProgress) {
      _cancelHold();
    } else if (_stage == _HeroHoldStage.complete) {
      _confirmHold();
    } else {
      setState(() {
        _activePointerId = null;
      });
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _cancelHold();
  }

  /// Constant-depth `Stack` 3D transition:
  /// Keeps both `idleChild` and `holdChild` mounted at fixed `KeyedSubtree` slots
  /// across all `rawT` values (`0.0 .. 1.0`), eliminating subtree remounts (no double-flash!)
  /// and avoiding offscreen blur surface teardown stutter on vector icons.
  Widget _buildKobra3DTransition({
    required Widget idleChild,
    required Widget holdChild,
    required Alignment alignment,
    bool holdUsesOwnCharacterStagger = false,
  }) {
    return AnimatedBuilder(
      animation: _stageSwitchCtrl,
      builder: (context, _) {
        final double rawT = _stageSwitchCtrl.value.clamp(0.0, 1.0);
        final double exitLinear = (rawT / 0.72).clamp(0.0, 1.0);
        final double exitCurved = _M3Motion.easeSmoothOut.transform(exitLinear);
        final double exitDy = exitCurved * (-5.0 * _stageDirection);
        final double exitRotX =
            exitCurved * (30.0 * _stageDirection * math.pi / 180.0);
        final double exitScale = 1.0 - 0.08 * exitCurved;
        final exitMatrix = Matrix4.identity()
          ..setEntry(3, 2, 0.004)
          ..translateByDouble(0.0, exitDy, 0.0, 1.0)
          ..rotateX(exitRotX)
          ..scaleByDouble(exitScale, exitScale, 1.0, 1.0);

        final double enterCurved = _M3Motion.easeSmoothOut.transform(rawT);
        final double enterDy = (1.0 - enterCurved) * (6.0 * _stageDirection);
        final double enterRotX =
            (1.0 - enterCurved) * (-35.0 * _stageDirection * math.pi / 180.0);
        final double enterScale = 0.86 + 0.14 * enterCurved;
        final enterMatrix = Matrix4.identity()
          ..setEntry(3, 2, 0.004)
          ..translateByDouble(0.0, enterDy, 0.0, 1.0)
          ..rotateX(enterRotX)
          ..scaleByDouble(enterScale, enterScale, 1.0, 1.0);

        final double idleOpacity = _showingHoldContent
            ? (1.0 - exitCurved).clamp(0.0, 1.0)
            : rawT.clamp(0.0, 1.0);
        final Matrix4 idleMatrix =
            _showingHoldContent ? exitMatrix : enterMatrix;

        final double holdOpacity = _showingHoldContent
            ? (holdUsesOwnCharacterStagger ? 1.0 : rawT.clamp(0.0, 1.0))
            : (1.0 - exitCurved).clamp(0.0, 1.0);
        final Matrix4 holdMatrix = _showingHoldContent
            ? (holdUsesOwnCharacterStagger ? Matrix4.identity() : enterMatrix)
            : exitMatrix;

        return Stack(
          alignment: alignment,
          clipBehavior: Clip.none,
          children: [
            KeyedSubtree(
              key: const ValueKey('card_slot_idle'),
              child: Offstage(
                offstage: _showingHoldContent && exitLinear >= 0.999,
                child: IgnorePointer(
                  ignoring: _showingHoldContent,
                  child: Opacity(
                    opacity: idleOpacity,
                    child: Transform(
                      alignment: alignment,
                      transform: idleMatrix,
                      child: idleChild,
                    ),
                  ),
                ),
              ),
            ),
            KeyedSubtree(
              key: const ValueKey('card_slot_hold'),
              child: Offstage(
                offstage: !_showingHoldContent && exitLinear >= 0.999,
                child: IgnorePointer(
                  ignoring: !_showingHoldContent,
                  child: Opacity(
                    opacity: holdOpacity,
                    child: Transform(
                      alignment: alignment,
                      transform: holdMatrix,
                      child: holdChild,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLeftIndexBadge(AppPalette p) {
    final bool isHoldActive = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;
    final bool isComplete = _stage == _HeroHoldStage.complete;
    final bool isPlayedBefore =
        _showingHoldContent ? _holdPlayedSnapshot : _isCurrentlyPlayed;

    final Color badgeBg = isComplete
        ? p.accent
        : ((isHoldActive || widget.isDone || widget.isCurrent)
            ? p.accentSoft
            : p.surface2);
    final Color badgeFg = isComplete
        ? p.accentFg
        : ((isHoldActive || widget.isDone || widget.isCurrent)
            ? p.accent
            : p.textPassed);

    final Widget idleBadgeText = Text(
      widget.isDone ? '✓' : widget.item.lessonNumber.toString().padLeft(2, '0'),
      maxLines: 1,
      softWrap: false,
      style: TextStyle(
        fontSize: widget.item.lessonNumber >= 100 ? 11.5 : 13,
        fontWeight: FontWeight.w800,
        color: badgeFg,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    if (!_paintHold) {
      return Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: badgeBg,
          borderRadius: BorderRadius.circular(widget.isCurrent ? 12 : 10),
        ),
        child: idleBadgeText,
      );
    }
    final Widget holdBadgeIcon = AnimatedBuilder(
      animation: _iconSpinCtrl,
      builder: (context, child) {
        final double raw = _iconSpinCtrl.value.clamp(0.0, 1.0);
        final double eased = _M3Motion.easeSmoothOut.transform(raw);
        if (isPlayedBefore) {
          // Played episode (`↺`): single continuous 360° CCW spin + smooth sine scale swell
          final double spinAngle = -2.0 * math.pi * eased;
          final double spinScale = 1.0 + 0.12 * math.sin(math.pi * eased);
          final matrix = Matrix4.identity()
            ..rotateZ(spinAngle)
            ..scaleByDouble(spinScale, spinScale, 1.0, 1.0);
          return Transform(
            alignment: Alignment.center,
            transform: matrix,
            child: child,
          );
        } else {
          // Unplayed episode (`▶`): smooth continuous sine scale pop (1.0 -> 1.24 -> 1.0)
          final double pulseScale = 1.0 + 0.24 * math.sin(math.pi * eased);
          return Transform.scale(
            scale: pulseScale,
            child: child,
          );
        }
      },
      child: SizedBox(
        width: isPlayedBefore ? 17.5 : 16.5,
        height: isPlayedBefore ? 17.5 : 16.5,
        child: CustomPaint(
          painter: isPlayedBefore
              ? _ChunkyReplayIconPainter(color: badgeFg)
              : _ChunkyPlayTrianglePainter(color: badgeFg),
        ),
      ),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: badgeBg,
        borderRadius: BorderRadius.circular(widget.isCurrent ? 12 : 10),
      ),
      alignment: Alignment.center,
      child: _buildKobra3DTransition(
        idleChild: idleBadgeText,
        holdChild: holdBadgeIcon,
        alignment: Alignment.center,
      ),
    );
  }

  Widget _buildRightStatusPill(BuildContext context, AppPalette p) {
    final bool isHoldActive = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;
    final bool isComplete = _stage == _HeroHoldStage.complete;
    final bool isPlayedBefore =
        _showingHoldContent ? _holdPlayedSnapshot : _isCurrentlyPlayed;
    final String actionWord = isPlayedBefore ? 'replay' : 'start';

    final Color pillBg = isComplete
        ? p.accent
        : ((isHoldActive || widget.highlightStatusPill)
            ? p.accentSoft
            : p.surface2);
    final Color pillFg = isComplete
        ? p.accentFg
        : ((isHoldActive || widget.highlightStatusPill)
            ? p.accent
            : p.textPassed);

    final TextStyle pillTextStyle = TextStyle(
      fontSize: 10,
      height: 1.15,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.0,
      color: pillFg,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final Widget idlePillChild = Text(
      widget.statusLabel,
      maxLines: 1,
      softWrap: false,
      style: pillTextStyle,
      textHeightBehavior: const TextHeightBehavior(
        applyHeightToFirstAscent: false,
        applyHeightToLastDescent: false,
      ),
    );

    final double statusPadH = OpticalCapsuleMetrics.resolve(
      height: 17.0,
      fontSize: 10.5,
    ).paddingLeft;

    if (!_paintHold) {
      return Container(
        padding: EdgeInsets.symmetric(horizontal: statusPadH, vertical: 2),
        decoration: BoxDecoration(
          color: pillBg,
          borderRadius: BorderRadius.circular(9999),
        ),
        child: SizedBox(
            height: 13,
            child: Center(
              widthFactor: 1,
              child: idlePillChild,
            )),
      );
    }

    final double idleW =
        _measureSingleTextWidth(context, widget.statusLabel, pillTextStyle);
    final double holdWordW =
        _measureStaggeredWordWidth(context, 'Hold', pillTextStyle);
    final double releaseWordW =
        _measureStaggeredWordWidth(context, 'Release', pillTextStyle);
    final double toWordW =
        _measureStaggeredWordWidth(context, 'to', pillTextStyle);
    final double actionWordW =
        _measureStaggeredWordWidth(context, actionWord, pillTextStyle);
    // Exact width with two identical explicit `_kPillWordGap` (3.5px == 3.5px) boxes!
    final double suffixW =
        _kPillWordGap + toWordW + _kPillWordGap + actionWordW;

    final String activePrefix = isComplete ? 'Release' : 'Hold';
    final double activePrefixW = isComplete ? releaseWordW : holdWordW;
    final double targetContentW =
        _showingHoldContent ? (activePrefixW + suffixW) : idleW;

    final Widget holdPillChild = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: _M3Motion.easeSmoothOut,
          width: activePrefixW,
          alignment: Alignment.centerRight,
          child: _KobraPrefixWordSwitcher(
            word: activePrefix,
            style: pillTextStyle,
            entryEpoch: _holdEntryEpoch,
            startCharIndex: 0,
          ),
        ),
        _KobraStaggeredSuffixText(
          word1: 'to',
          word2: actionWord,
          wordGap: _kPillWordGap,
          style: pillTextStyle,
          entryEpoch: _holdEntryEpoch,
          startCharIndex: 4,
        ),
      ],
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
      padding: EdgeInsets.symmetric(horizontal: statusPadH, vertical: 2.0),
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(9999),
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: _M3Motion.easeSmoothOut,
        width: targetContentW,
        height: 13.0,
        alignment: Alignment.centerRight,
        child: OverflowBox(
          alignment: Alignment.centerRight,
          minWidth: 0.0,
          maxWidth: double.infinity,
          child: _buildKobra3DTransition(
            idleChild: idlePillChild,
            holdChild: holdPillChild,
            alignment: Alignment.centerRight,
            holdUsesOwnCharacterStagger: true,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final bool isHoldActive = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;
    final bool isComplete = _stage == _HeroHoldStage.complete;
    final double cardRadius = widget.isCurrent ? 18.0 : 15.0;

    final Color fillerBg = p.accent.withValues(alpha: isComplete ? 0.24 : 0.16);
    final Color fillerEdge = p.accent.withValues(alpha: 0.55);

    return SizedBox(
      height: _libraryRowHeight,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _handlePointerDown,
        onPointerMove: _handlePointerMove,
        onPointerUp: _handlePointerUp,
        onPointerCancel: _handlePointerCancel,
        child: AnimatedContainer(
          duration: _M3Motion.durFast,
          curve: _M3Motion.easeSmoothOut,
          margin: const EdgeInsets.only(bottom: 9),
          decoration: BoxDecoration(
            color: p.surface1,
            borderRadius: BorderRadius.circular(cardRadius),
            border: Border.all(
              color: (widget.isCurrent || isHoldActive) ? p.accent : p.border,
              width: 1,
            ),
            boxShadow: isComplete
                ? [
                    BoxShadow(
                      color: p.accentSoft,
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: ClipRRect(
            clipBehavior: _paintHold ? Clip.antiAlias : Clip.none,
            borderRadius: BorderRadius.circular(cardRadius - 1.0),
            child: Stack(
              fit: StackFit.expand,
              alignment: Alignment.center,
              children: [
                // Sinja Asymmetric Card Sweep Filler
                if (_paintHold)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _SinjaHoldFillerPainter(
                          fillListenable: _fillCtrl,
                          confirmListenable: _confirmCtrl,
                          fillerBg: fillerBg,
                          fillerEdge: fillerEdge,
                        ),
                      ),
                    ),
                  ),

                // Card Content Row
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  child: Row(
                    children: [
                      _buildLeftIndexBadge(p),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              widget.item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Flexible(
                                  child: Text(
                                    '${widget.item.level} · ${widget.item.code}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: p.textPassed,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _buildRightStatusPill(context, p),
                              ],
                            ),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(
                              value: widget.displayBarValue,
                              minHeight: 3.5,
                              borderRadius: BorderRadius.circular(9999),
                              backgroundColor: p.surface2,
                              color: p.accent,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-phrase Kobra staggered character switcher (`"Hold to replay"` → `"Release to replay"` /
/// `"Hold to start"` → `"Release to start"`) for the Top Now-Playing Card's top-left badge:
/// - Animates EVERY character across all three words (`[prefixWord]` + `wordGap` + `["to"]` + `wordGap` + `[actionWord]`)
///   with a sequential left-to-right 3D wave both when entering Hold (`entryEpoch` increments)
///   AND when flipping from `"Hold"` to `"Release"` at `100%` completion!
/// - Uses explicit `SizedBox(width: wordGap)` (`3.5px == 3.5px`) between words and aligns left (`Alignment.centerLeft`).
class _KobraFullPhraseSwitcher extends StatefulWidget {
  final String prefixWord;
  final String middleWord;
  final String actionWord;
  final double wordGap;
  final TextStyle style;
  final int entryEpoch;

  const _KobraFullPhraseSwitcher({
    required this.prefixWord,
    required this.middleWord,
    required this.actionWord,
    required this.wordGap,
    required this.style,
    required this.entryEpoch,
  });

  @override
  State<_KobraFullPhraseSwitcher> createState() =>
      _KobraFullPhraseSwitcherState();
}

class _KobraFullPhraseSwitcherState extends State<_KobraFullPhraseSwitcher>
    with TickerProviderStateMixin {
  late String _currentPrefix;
  late String _currentMiddle;
  late String _currentAction;
  String? _exitingPrefix;
  String? _exitingMiddle;
  String? _exitingAction;

  late AnimationController _enterCtrl;
  late AnimationController _exitCtrl;

  @override
  void initState() {
    super.initState();
    _currentPrefix = widget.prefixWord;
    _currentMiddle = widget.middleWord;
    _currentAction = widget.actionWord;
    _enterCtrl = AnimationController(
      vsync: this,
      duration: ReplayGlyphMotion.enter,
    )..forward();
    _exitCtrl = AnimationController(
      vsync: this,
      duration: ReplayGlyphMotion.exit,
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant _KobraFullPhraseSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryEpoch != widget.entryEpoch) {
      // Fresh entry into Hold: whole 3-word phrase staggers in from left to right without an exiting ghost
      _exitingPrefix = null;
      _exitingMiddle = null;
      _exitingAction = null;
      _currentPrefix = widget.prefixWord;
      _currentMiddle = widget.middleWord;
      _currentAction = widget.actionWord;
      _exitCtrl.value = 1.0;
      _enterCtrl.forward(from: 0.0);
    } else if (oldWidget.prefixWord != widget.prefixWord ||
        oldWidget.middleWord != widget.middleWord ||
        oldWidget.actionWord != widget.actionWord) {
      // Reached 100% ("Hold to replay" -> "Release to replay"):
      // Exit ALL characters of the old 3-word phrase and enter ALL characters of the new 3-word phrase!
      _exitingPrefix = _currentPrefix;
      _exitingMiddle = _currentMiddle;
      _exitingAction = _currentAction;
      _currentPrefix = widget.prefixWord;
      _currentMiddle = widget.middleWord;
      _currentAction = widget.actionWord;
      _exitCtrl.forward(from: 0.0);
      _enterCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _enterCtrl.dispose();
    _exitCtrl.dispose();
    super.dispose();
  }

  Widget _buildAnimatedChar(
    String ch,
    int globalIdx,
    double rawT, {
    required bool isEntering,
  }) =>
      ReplayGlyphMotion.build(
        index: globalIdx,
        progress: rawT,
        entering: isEntering,
        child: Text(ch, style: widget.style,
            textHeightBehavior: kOpticalCapsuleTextHeightBehavior),
      );

  Widget _buildFullPhraseRow(
    String w1,
    String w2,
    String w3,
    AnimationController ctrl, {
    required bool isEntering,
  }) {
    final chars1 = w1.split('');
    final chars2 = w2.split('');
    final chars3 = w3.split('');
    return AnimatedBuilder(
      animation: ctrl,
      builder: (context, _) {
        final double rawT = ctrl.value;
        if (!isEntering && rawT >= 0.999) {
          return const SizedBox.shrink();
        }
        final List<Widget> children = [];
        int charIdx = 0;
        for (final ch in chars1) {
          children.add(
            _buildAnimatedChar(ch, charIdx++, rawT, isEntering: isEntering),
          );
        }
        children.add(SizedBox(width: widget.wordGap));
        for (final ch in chars2) {
          children.add(
            _buildAnimatedChar(ch, charIdx++, rawT, isEntering: isEntering),
          );
        }
        children.add(SizedBox(width: widget.wordGap));
        for (final ch in chars3) {
          children.add(
            _buildAnimatedChar(ch, charIdx++, rawT, isEntering: isEntering),
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: children,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return OverflowBox(
      alignment: Alignment.centerLeft,
      minWidth: 0.0,
      maxWidth: double.infinity,
      child: Stack(
        alignment: Alignment.centerLeft,
        clipBehavior: Clip.none,
        children: [
          if (_exitingPrefix != null &&
              _exitingMiddle != null &&
              _exitingAction != null)
            _buildFullPhraseRow(
              _exitingPrefix!,
              _exitingMiddle!,
              _exitingAction!,
              _exitCtrl,
              isEntering: false,
            ),
          _buildFullPhraseRow(
            _currentPrefix,
            _currentMiddle,
            _currentAction,
            _enterCtrl,
            isEntering: true,
          ),
        ],
      ),
    );
  }
}

/// Top Pinned Now-Playing Card with Hold-to-Replay / Hold-to-Start:
/// - Full-bleed Sinja sweep filler (`0% → 100%` over `900ms`, `150ms` tap/scroll threshold, zero right-edge gap).
/// - Top-left status pill smoothly morphs from `liveHeaderBadge` (`CONTINUE LISTENING` / `START LISTENING` / `LESSON COMPLETED`)
///   to full-phrase staggered 3D character animation (`Hold to replay` → `Release to replay` for played lessons;
///   `Hold to start` → `Release to start` for unplayed `0%` lessons) on a single unified line.
/// - Right `40x40` Play/Pause button morphs in 3D to `↺` (with `360°` CCW spin at `100%`) or `▶` (with spring scale pulse at `100%`).
/// - Short tap (`<150ms`) on the right `40x40` button toggles Play/Pause; short tap elsewhere on the card opens the Player screen.
/// - Releasing at `100%` anywhere on the card (including on the right `40x40` button) triggers `onConfirmReplay` with zero release vibration.
class _HoldToReplayTopLiveCard extends StatefulWidget {
  final AppPalette palette;
  final int lessonNum;
  final String lessonTitle;
  final String trackTimeLabel;
  final String liveHeaderBadge;
  final String liveSentence;
  final double liveProgress;
  final Listenable? audioPulse;
  final bool isPlaying;
  final bool playActionOnly;
  final bool isPlayedBefore;
  final VoidCallback onCardTap;
  final VoidCallback onPlayPauseTap;
  final VoidCallback onConfirmReplay;

  const _HoldToReplayTopLiveCard({
    this.playActionOnly = false,
    super.key,
    required this.palette,
    required this.lessonNum,
    required this.lessonTitle,
    required this.trackTimeLabel,
    required this.liveHeaderBadge,
    required this.liveSentence,
    required this.liveProgress,
    required this.audioPulse,
    required this.isPlaying,
    required this.isPlayedBefore,
    required this.onCardTap,
    required this.onPlayPauseTap,
    required this.onConfirmReplay,
  });

  @override
  State<_HoldToReplayTopLiveCard> createState() =>
      _HoldToReplayTopLiveCardState();
}

class _HoldToReplayTopLiveCardState extends State<_HoldToReplayTopLiveCard>
    with TickerProviderStateMixin {
  static const double _kPillWordGap = 3.5;

  final GlobalKey _rightBtnKey = GlobalKey();

  _HeroHoldStage _stage = _HeroHoldStage.idle;
  int? _activePointerId;
  Offset _downGlobalPos = Offset.zero;
  bool _downOnRightButton = false;
  Timer? _tapThresholdTimer;
  int _holdEntryEpoch = 0;
  bool _holdPlayedSnapshot = false;

  late AnimationController _fillCtrl;
  late AnimationController _confirmCtrl;
  late AnimationController _stageSwitchCtrl;
  bool _showingHoldContent = false;
  int _stageDirection = 1;
  late AnimationController _iconSpinCtrl;

  @override
  void initState() {
    super.initState();
    _holdPlayedSnapshot = widget.isPlayedBefore;
    _fillCtrl = AnimationController(vsync: this, value: 0.0)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            _stage == _HeroHoldStage.inProgress) {
          _onHoldReachedComplete();
        }
      });
    _confirmCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 0.0,
    );
    _stageSwitchCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1.0,
    );
    _iconSpinCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant _HoldToReplayTopLiveCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_stage == _HeroHoldStage.idle && !_showingHoldContent) {
      _holdPlayedSnapshot = widget.isPlayedBefore;
    }
  }

  @override
  void dispose() {
    _tapThresholdTimer?.cancel();
    _fillCtrl.dispose();
    _confirmCtrl.dispose();
    _stageSwitchCtrl.dispose();
    _iconSpinCtrl.dispose();
    super.dispose();
  }

  TextStyle _resolveEffectiveTextStyle(BuildContext context, TextStyle style) {
    TextStyle effective = style;
    if (style.inherit) {
      effective = DefaultTextStyle.of(context).style.merge(style);
    }
    if (MediaQuery.boldTextOf(context)) {
      effective =
          effective.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return effective;
  }

  // Only the fixed badge vocabulary is measured. Reuse those widths across
  // progress ticks, and invalidate when the inherited text metrics change.
  final _pillWidths = <String, double>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pillWidths.clear();
  }

  double _measureSingleTextWidth(BuildContext context, String text, TextStyle style) =>
      _pillWidths.putIfAbsent(text, () => TextPainter.computeWidth(
        text: TextSpan(text: text, style: _resolveEffectiveTextStyle(context, style)),
        maxLines: 1,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
        textHeightBehavior: const TextHeightBehavior(
          applyHeightToFirstAscent: false,
          applyHeightToLastDescent: false,
        ),
      ));

  double _measureStaggeredWordWidth(BuildContext context, String word, TextStyle style) =>
      _pillWidths.putIfAbsent('word:$word', () => word.split('').fold<double>(
        0, (width, ch) => width + _measureSingleTextWidth(context, ch, style),
      ));

  bool _isPointInsideRightButton(Offset globalPos) {
    final btnCtx = _rightBtnKey.currentContext;
    if (btnCtx == null) return false;
    final box = btnCtx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final local = box.globalToLocal(globalPos);
    return local.dx >= -6.0 &&
        local.dx <= box.size.width + 6.0 &&
        local.dy >= -6.0 &&
        local.dy <= box.size.height + 6.0;
  }

  void _startHoldCountdown() {
    if (!mounted || _stage != _HeroHoldStage.pendingTap) return;
    _iconSpinCtrl.value = 0.0;
    setState(() {
      _holdPlayedSnapshot = widget.isPlayedBefore;
      _stage = _HeroHoldStage.inProgress;
      _showingHoldContent = true;
      _stageDirection = 1;
      _holdEntryEpoch++;
    });
    _confirmCtrl.value = 0.0;
    _stageSwitchCtrl.forward(from: 0.0);
    _fillCtrl.animateTo(
      1.0,
      duration: const Duration(milliseconds: 900),
      curve: Curves.linear,
    );
  }

  void _onHoldReachedComplete() {
    if (!mounted || _stage != _HeroHoldStage.inProgress) return;
    // Only haptic anchor during hold (while finger is still pressed down)
    buttonHaptic();
    setState(() {
      _stage = _HeroHoldStage.complete;
    });
    _iconSpinCtrl.forward(from: 0.0);
  }

  void _cancelHold() {
    _tapThresholdTimer?.cancel();
    _tapThresholdTimer = null;
    if (_stage == _HeroHoldStage.idle) return;

    final bool wasHoldVisible = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;

    setState(() {
      _stage = _HeroHoldStage.idle;
      _activePointerId = null;
      _downOnRightButton = false;
      if (wasHoldVisible) {
        _showingHoldContent = false;
        _stageDirection = -1;
      }
    });

    if (wasHoldVisible) {
      _stageSwitchCtrl.forward(from: 0.0);
    }

    _fillCtrl.animateTo(
      0.0,
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
    );
  }

  void _confirmHold() {
    _tapThresholdTimer?.cancel();
    _tapThresholdTimer = null;
    // Zero vibration on finger release!
    // Directly reset card filler and state (no post-release sweep animation since we navigate immediately to Player screen).
    _fillCtrl.value = 0.0;
    _confirmCtrl.value = 0.0;
    _stageSwitchCtrl.value = 1.0;
    setState(() {
      _stage = _HeroHoldStage.idle;
      _activePointerId = null;
      _downOnRightButton = false;
      _showingHoldContent = false;
      _stageDirection = 1;
      _holdPlayedSnapshot = widget.isPlayedBefore;
    });

    widget.onConfirmReplay();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointerId != null) return;
    _activePointerId = event.pointer;
    _downGlobalPos = event.position;
    _downOnRightButton = _isPointInsideRightButton(event.position);
    _tapThresholdTimer?.cancel();

    if (_stage == _HeroHoldStage.confirming) {
      _fillCtrl.value = 0.0;
      _confirmCtrl.value = 0.0;
    }

    setState(() {
      _stage = _HeroHoldStage.pendingTap;
    });

    _tapThresholdTimer = Timer(const Duration(milliseconds: 150), () {
      _tapThresholdTimer = null;
      _startHoldCountdown();
    });
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_stage == _HeroHoldStage.idle || _stage == _HeroHoldStage.confirming) {
      return;
    }

    final double moveDist = (event.position - _downGlobalPos).distance;
    if (_stage == _HeroHoldStage.pendingTap && moveDist > 8.0) {
      _cancelHold();
      return;
    }

    if ((event.position.dy - _downGlobalPos.dy).abs() > 18.0) {
      _cancelHold();
      return;
    }

    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final pos = event.localPosition;
    final inside = pos.dx >= -8.0 &&
        pos.dx <= box.size.width + 8.0 &&
        pos.dy >= -8.0 &&
        pos.dy <= box.size.height + 8.0;
    if (!inside) {
      _cancelHold();
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointerId) return;
    if (_stage == _HeroHoldStage.pendingTap) {
      _tapThresholdTimer?.cancel();
      _tapThresholdTimer = null;
      final bool tappedRightBtn = _downOnRightButton;
      setState(() {
        _activePointerId = null;
        _downOnRightButton = false;
        _stage = _HeroHoldStage.idle;
      });
      if (tappedRightBtn) {
        widget.onPlayPauseTap();
      } else {
        widget.onCardTap();
      }
    } else if (_stage == _HeroHoldStage.inProgress) {
      _cancelHold();
    } else if (_stage == _HeroHoldStage.complete) {
      _confirmHold();
    } else {
      setState(() {
        _activePointerId = null;
        _downOnRightButton = false;
      });
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointerId) return;
    _cancelHold();
  }

  Widget _buildKobra3DTransition({
    required Widget idleChild,
    required Widget holdChild,
    required Alignment alignment,
    required String slotKeyPrefix,
    bool holdUsesOwnCharacterStagger = false,
  }) {
    return AnimatedBuilder(
      animation: _stageSwitchCtrl,
      builder: (context, _) {
        final double rawT = _stageSwitchCtrl.value.clamp(0.0, 1.0);
        final double exitLinear = (rawT / 0.72).clamp(0.0, 1.0);
        final double exitCurved = _M3Motion.easeSmoothOut.transform(exitLinear);
        final double exitDy = exitCurved * (-5.0 * _stageDirection);
        final double exitRotX =
            exitCurved * (30.0 * _stageDirection * math.pi / 180.0);
        final double exitScale = 1.0 - 0.08 * exitCurved;
        final exitMatrix = Matrix4.identity()
          ..setEntry(3, 2, 0.004)
          ..translateByDouble(0.0, exitDy, 0.0, 1.0)
          ..rotateX(exitRotX)
          ..scaleByDouble(exitScale, exitScale, 1.0, 1.0);

        final double enterCurved = _M3Motion.easeSmoothOut.transform(rawT);
        final double enterDy = (1.0 - enterCurved) * (6.0 * _stageDirection);
        final double enterRotX =
            (1.0 - enterCurved) * (-35.0 * _stageDirection * math.pi / 180.0);
        final double enterScale = 0.86 + 0.14 * enterCurved;
        final enterMatrix = Matrix4.identity()
          ..setEntry(3, 2, 0.004)
          ..translateByDouble(0.0, enterDy, 0.0, 1.0)
          ..rotateX(enterRotX)
          ..scaleByDouble(enterScale, enterScale, 1.0, 1.0);

        final double idleOpacity = _showingHoldContent
            ? (1.0 - exitCurved).clamp(0.0, 1.0)
            : rawT.clamp(0.0, 1.0);
        final Matrix4 idleMatrix =
            _showingHoldContent ? exitMatrix : enterMatrix;

        final double holdOpacity = _showingHoldContent
            ? (holdUsesOwnCharacterStagger ? 1.0 : rawT.clamp(0.0, 1.0))
            : (1.0 - exitCurved).clamp(0.0, 1.0);
        final Matrix4 holdMatrix = _showingHoldContent
            ? (holdUsesOwnCharacterStagger ? Matrix4.identity() : enterMatrix)
            : exitMatrix;

        return Stack(
          alignment: alignment,
          clipBehavior: Clip.none,
          children: [
            KeyedSubtree(
              key: ValueKey('${slotKeyPrefix}_idle'),
              child: Offstage(
                offstage: _showingHoldContent && exitLinear >= 0.999,
                child: IgnorePointer(
                  ignoring: _showingHoldContent,
                  child: Opacity(
                    opacity: idleOpacity,
                    child: Transform(
                      alignment: alignment,
                      transform: idleMatrix,
                      child: idleChild,
                    ),
                  ),
                ),
              ),
            ),
            KeyedSubtree(
              key: ValueKey('${slotKeyPrefix}_hold'),
              child: Offstage(
                offstage: !_showingHoldContent && exitLinear >= 0.999,
                child: IgnorePointer(
                  ignoring: !_showingHoldContent,
                  child: Opacity(
                    opacity: holdOpacity,
                    child: Transform(
                      alignment: alignment,
                      transform: holdMatrix,
                      child: holdChild,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTopLeftPill(BuildContext context, AppPalette p) {
    final bool isComplete = _stage == _HeroHoldStage.complete;
    final bool isPlayedBefore =
        _showingHoldContent ? _holdPlayedSnapshot : widget.isPlayedBefore;
    final String actionWord = isPlayedBefore ? 'REPLAY' : 'START';

    final Color pillBg = isComplete ? p.accent : p.accentSoft;
    final Color pillFg = isComplete ? p.accentFg : p.accent;

    final TextStyle idleBadgeStyle = TextStyle(
      fontSize: 10,
      height: 1.0,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.6,
      color: pillFg,
    );

    final TextStyle holdPillStyle = idleBadgeStyle;

    // Reserve the same slot when paused so play/pause does not move the label.
    final double idleW = 17.0 +
        _measureSingleTextWidth(
          context,
          widget.liveHeaderBadge,
          idleBadgeStyle,
        );
    final double holdWordW =
        _measureStaggeredWordWidth(context, 'HOLD', holdPillStyle);
    final double releaseWordW =
        _measureStaggeredWordWidth(context, 'RELEASE', holdPillStyle);
    final double toWordW =
        _measureStaggeredWordWidth(context, 'TO', holdPillStyle);
    final double actionWordW =
        _measureStaggeredWordWidth(context, actionWord, holdPillStyle);
    final double suffixW =
        _kPillWordGap + toWordW + _kPillWordGap + actionWordW;

    final String activePrefix = isComplete ? 'RELEASE' : 'HOLD';
    final double activePhraseW =
        (isComplete ? releaseWordW : holdWordW) + suffixW;
    final double targetContentW = _showingHoldContent ? activePhraseW : idleW;

    final Widget idlePillChild = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 11,
          child: widget.audioPulse != null && !_showingHoldContent
              ? EpLiveEqualizer(pulse: widget.audioPulse!, color: pillFg)
              : Center(
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: pillFg.withValues(alpha: .55),
                    ),
                  ),
                ),
        ),
        const SizedBox(width: 6),
        Padding(
          padding: const EdgeInsets.only(top: 0.5),
          child: Text(
            widget.liveHeaderBadge,
            maxLines: 1,
            softWrap: false,
            style: idleBadgeStyle,
            textHeightBehavior: const TextHeightBehavior(
              applyHeightToFirstAscent: false,
              applyHeightToLastDescent: false,
            ),
          ),
        ),
      ],
    );

    final Widget holdPillChild = AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: _M3Motion.easeSmoothOut,
      width: activePhraseW,
      height: 14.0,
      alignment: Alignment.centerLeft,
      child: _KobraFullPhraseSwitcher(
        prefixWord: activePrefix,
        middleWord: 'TO',
        actionWord: actionWord,
        wordGap: _kPillWordGap,
        style: holdPillStyle,
        entryEpoch: _holdEntryEpoch,
      ),
    );

    final topLiveMetrics = OpticalCapsuleMetrics.resolve(
      height: 20.0,
      fontSize: 9.5,
      leading: _showingHoldContent
          ? OpticalCapsuleAdornment.none
          : OpticalCapsuleAdornment.dot,
      leadingSize: 6.0,
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
      height: 20,
      padding: topLiveMetrics.padding,
      decoration: BoxDecoration(
        color: pillBg,
        borderRadius: BorderRadius.circular(9999),
      ),
      alignment: Alignment.centerLeft,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: _M3Motion.easeSmoothOut,
        width: targetContentW,
        height: 14.0,
        alignment: Alignment.centerLeft,
        child: OverflowBox(
          alignment: Alignment.centerLeft,
          minWidth: 0.0,
          maxWidth: double.infinity,
          child: _buildKobra3DTransition(
            idleChild: idlePillChild,
            holdChild: holdPillChild,
            alignment: Alignment.centerLeft,
            slotKeyPrefix: 'top_live_pill',
            holdUsesOwnCharacterStagger: true,
          ),
        ),
      ),
    );
  }

  Widget _buildRightPlayButton(AppPalette p) {
    final bool isHoldActive = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;
    final bool isComplete = _stage == _HeroHoldStage.complete;
    final bool isPlayedBefore =
        _showingHoldContent ? _holdPlayedSnapshot : widget.isPlayedBefore;

    final Color btnBg = isComplete
        ? p.accent
        : (isHoldActive ? p.accentSoft : p.accent);
    final Color btnFg = isComplete
        ? p.accentFg
        : (isHoldActive ? p.accent : p.accentFg);
    final double btnRadius = (widget.isPlaying || isHoldActive) ? 13.0 : 20.0;

    final Widget idleIconChild = EpMorphingPlayPauseIcon(
      isPlaying: widget.isPlaying && !widget.playActionOnly,
      size: 24, color: btnFg,
    );

    final Widget holdIconChild = AnimatedBuilder(
      animation: _iconSpinCtrl,
      builder: (context, child) {
        final double raw = _iconSpinCtrl.value.clamp(0.0, 1.0);
        final double eased = _M3Motion.easeSmoothOut.transform(raw);
        if (isPlayedBefore) {
          final double spinAngle = -2.0 * math.pi * eased;
          final double spinScale = 1.0 + 0.14 * math.sin(math.pi * eased);
          final matrix = Matrix4.identity()
            ..rotateZ(spinAngle)
            ..scaleByDouble(spinScale, spinScale, 1.0, 1.0);
          return Transform(
            alignment: Alignment.center,
            transform: matrix,
            child: child,
          );
        } else {
          final double pulseScale = 1.0 + 0.24 * math.sin(math.pi * eased);
          return Transform.scale(
            scale: pulseScale,
            child: child,
          );
        }
      },
      child: SizedBox(
        width: isPlayedBefore ? 19.0 : 18.0,
        height: isPlayedBefore ? 19.0 : 18.0,
        child: CustomPaint(
          painter: isPlayedBefore
              ? _ChunkyReplayIconPainter(color: btnFg)
              : _ChunkyPlayTrianglePainter(color: btnFg),
        ),
      ),
    );

    return AnimatedContainer(
      key: _rightBtnKey,
      duration: const Duration(milliseconds: 260),
      curve: _M3Motion.easeSmoothOut,
      width: 40,
      height: 40,
      decoration: ShapeDecoration(
        color: btnBg,
        shape: SmoothSquircleBorder(
          radius: btnRadius,
          cornerSmoothing: 0.6,
        ),
        shadows: isComplete
            ? [
                BoxShadow(
                  color: p.accentSoft,
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      alignment: Alignment.center,
      child: _buildKobra3DTransition(
        idleChild: idleIconChild,
        holdChild: holdIconChild,
        alignment: Alignment.center,
        slotKeyPrefix: 'top_live_btn',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final bool isHoldActive = _stage == _HeroHoldStage.inProgress ||
        _stage == _HeroHoldStage.complete;
    final bool isComplete = _stage == _HeroHoldStage.complete;
    const double cardRadius = 18.0;

    final Color fillerBg =
        p.accent.withValues(alpha: isComplete ? 0.24 : 0.16);
    final Color fillerEdge = p.accent.withValues(alpha: 0.55);

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: AnimatedContainer(
        duration: _M3Motion.durFast,
        curve: _M3Motion.easeSmoothOut,
        decoration: BoxDecoration(
          color: p.surfaceInset,
          borderRadius: BorderRadius.circular(cardRadius),
          border: Border.all(
            color: isHoldActive ? p.accent : p.locateBarBorder,
            width: 1.0,
          ),
          boxShadow: isComplete
              ? [
                  BoxShadow(
                    color: p.accentSoft,
                    blurRadius: 18,
                    offset: const Offset(0, 4),
                  ),
                ]
              : null,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(cardRadius - 1.0),
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Sinja Asymmetric Sweep Filler Layer (full right-edge coverage)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _SinjaHoldFillerPainter(
                      fillListenable: _fillCtrl,
                      confirmListenable: _confirmCtrl,
                      fillerBg: fillerBg,
                      fillerEdge: fillerEdge,
                    ),
                  ),
                ),
              ),

              // Card Foreground Content
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 20,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _buildTopLeftPill(context, p),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                            widget.trackTimeLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: p.textPassed,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 42,
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  '${widget.lessonNum.toString().padLeft(2, '0')} · ${widget.lessonTitle}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    height: 1.2,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.2,
                                    color: p.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                ClipRect(
                                  child: AnimatedSwitcher(
                                    duration: _M3Motion.durQuick,
                                    switchInCurve: _M3Motion.easeSmoothOut,
                                    switchOutCurve: Curves.easeIn,
                                    layoutBuilder:
                                        (currentChild, previousChildren) {
                                      return Stack(
                                        alignment: Alignment.centerLeft,
                                        children: [
                                          ...previousChildren,
                                          if (currentChild != null)
                                            currentChild,
                                        ],
                                      );
                                    },
                                    transitionBuilder: (child, anim) {
                                      return FadeTransition(
                                        opacity: anim,
                                        child: SlideTransition(
                                          position: Tween<Offset>(
                                            begin: const Offset(0.0, 0.28),
                                            end: Offset.zero,
                                          ).animate(anim),
                                          child: child,
                                        ),
                                      );
                                    },
                                    child: LayoutBuilder(
                                      builder: (context, quoteConstraints) {
                                        final quoteStyle = TextStyle(
                                          fontSize: 12.5,
                                          height: 1.2,
                                          fontWeight: FontWeight.w600,
                                          color: p.accent,
                                        );
                                        final quoteText = _fitTextAtWordBoundary(
                                          widget.liveSentence,
                                          quoteStyle,
                                          quoteConstraints.maxWidth,
                                          Directionality.of(context),
                                        );
                                        return Text(
                                          quoteText,
                                          key: ValueKey(
                                            'home_quote_${widget.liveSentence}',
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: quoteStyle,
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          _buildRightPlayButton(p),
                        ],
                      ),
                    ),
                    const SizedBox(height: 9),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9999),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(
                          begin: widget.liveProgress,
                          end: widget.liveProgress,
                        ),
                        duration: const Duration(milliseconds: 300),
                        curve: _M3Motion.easeSmoothOut,
                        builder: (context, animatedProgress, _) {
                          return LinearProgressIndicator(
                            value: animatedProgress,
                            minHeight: 3.0,
                            backgroundColor: p.surface2,
                            valueColor: AlwaysStoppedAnimation<Color>(p.accent),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// `transitions.dev` P21 Accordion Chevron (`https://transitions.dev/detail.html?t=accordion`):
/// Flips vertically (`scaleY: 1.0 ↔ -1.0`) about its center over `250ms` using `easeSmoothOut`,
/// passing cleanly through a flat horizontal line at midpoint.
class _P21AnimatedChevron extends StatelessWidget {
  final bool isOpen;
  final Color color;
  final double size;

  const _P21AnimatedChevron({
    required this.isOpen,
    required this.color,
    this.size = 18.0,
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 1.0, end: isOpen ? -1.0 : 1.0),
      duration: _M3Motion.durFast,
      curve: _M3Motion.easeSmoothOut,
      builder: (context, scaleY, child) {
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(1.0, scaleY, 1.0),
          child: child,
        );
      },
      child: Icon(
        Icons.keyboard_arrow_down_rounded,
        size: size,
        color: color,
      ),
    );
  }
}

/// Dual-Track Independent Progress Record per Lesson:
/// - `isCompleted`: permanent completion badge (`true` once Podcast `pb` has ever reached >= 95% or finished)
/// - `hasStarted`: `true` once the user has ever opened/played this lesson (so restarting to 0% shows `Resume 0%` / `Replay 0%` instead of reverting to `New`)
/// - `progressPct`: 0..100 real-time current playback percentage bound strictly to Podcast (`pb`)
/// - `lastTrack`: 'pb' or 'dg'
/// - `pbPosSec`, `pbSegIdx`: exact saved position & sentence index for Podcast
/// - `dgPosSec`, `dgSegIdx`: exact saved position & sentence index for Dialogue
/// - `pbDurSec`, `dgDurSec`: cached track durations
class LessonProgressRecord {
  final bool isCompleted;
  final bool hasStarted;
  final int progressPct; // 0..100 real-time current position of Podcast 'pb'
  final String lastTrack; // 'pb' or 'dg'
  final double pbPosSec;
  final int pbSegIdx;
  final double pbDurSec;
  final double dgPosSec;
  final int dgSegIdx;
  final double dgDurSec;
  final int updatedAtMs;

  const LessonProgressRecord({
    this.isCompleted = false,
    this.hasStarted = false,
    this.progressPct = 0,
    this.lastTrack = 'pb',
    this.pbPosSec = 0.0,
    this.pbSegIdx = 0,
    this.pbDurSec = 0.0,
    this.dgPosSec = 0.0,
    this.dgSegIdx = 0,
    this.dgDurSec = 0.0,
    this.updatedAtMs = 0,
  });

  /// Zero means unknown. Don't reuse a one-second placeholder or a total
  /// shorter than the playhead. Podcast and Dialogue have separate clocks.
  double cachedDurationFor(String track, double position) {
    final seconds = switch (track) {
      'pb' => pbDurSec,
      'dg' => dgDurSec,
      _ => 0.0,
    };
    return seconds.isFinite && seconds > 1 && seconds >= position ? seconds : 0;
  }

  LessonProgressRecord copyWith({
    bool? isCompleted,
    bool? hasStarted,
    int? progressPct,
    String? lastTrack,
    double? pbPosSec,
    int? pbSegIdx,
    double? pbDurSec,
    double? dgPosSec,
    int? dgSegIdx,
    double? dgDurSec,
    int? updatedAtMs,
  }) {
    return LessonProgressRecord(
      isCompleted: isCompleted ?? this.isCompleted,
      hasStarted: hasStarted ?? this.hasStarted,
      progressPct: progressPct ?? this.progressPct,
      lastTrack: lastTrack ?? this.lastTrack,
      pbPosSec: pbPosSec ?? this.pbPosSec,
      pbSegIdx: pbSegIdx ?? this.pbSegIdx,
      pbDurSec: pbDurSec ?? this.pbDurSec,
      dgPosSec: dgPosSec ?? this.dgPosSec,
      dgSegIdx: dgSegIdx ?? this.dgSegIdx,
      dgDurSec: dgDurSec ?? this.dgDurSec,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'isCompleted': isCompleted,
        'hasStarted': hasStarted,
        'progressPct': progressPct,
        'lastTrack': lastTrack,
        'pbPosSec': pbPosSec,
        'pbSegIdx': pbSegIdx,
        'pbDurSec': pbDurSec,
        'dgPosSec': dgPosSec,
        'dgSegIdx': dgSegIdx,
        'dgDurSec': dgDurSec,
        'updatedAtMs': updatedAtMs,
      };

  factory LessonProgressRecord.fromJson(Map<String, dynamic> json) {
    final int rawPct = (json['progressPct'] as num?)?.toInt() ?? 0;
    final double rawPbPos = ((json['pbPosSec'] as num?) ?? 0.0).toDouble();
    final double rawDgPos = ((json['dgPosSec'] as num?) ?? 0.0).toDouble();
    final int rawUpdated = (json['updatedAtMs'] as num?)?.toInt() ?? 0;
    final bool completed = (json['isCompleted'] as bool?) ?? (rawPct >= 95);
    final bool started = (json['hasStarted'] as bool?) ??
        (completed || rawPct > 0 || rawPbPos > 0.5 || rawDgPos > 0.5);
    return LessonProgressRecord(
      isCompleted: completed,
      hasStarted: started,
      progressPct: rawPct,
      lastTrack: (json['lastTrack'] as String?) ?? 'pb',
      pbPosSec: rawPbPos,
      pbSegIdx: (json['pbSegIdx'] as num?)?.toInt() ?? 0,
      pbDurSec: ((json['pbDurSec'] as num?) ?? 0.0).toDouble(),
      dgPosSec: rawDgPos,
      dgSegIdx: (json['dgSegIdx'] as num?)?.toInt() ?? 0,
      dgDurSec: ((json['dgDurSec'] as num?) ?? 0.0).toDouble(),
      updatedAtMs: rawUpdated,
    );
  }
}


/// Merge the accepted positions, independently of the decoder's current
/// session. A backwards seek and an explicit zero are both valid checkpoints.
LessonProgressRecord mergeRemoteLesson(
  LessonProgressRecord previous,
  SyncLessonDelta delta, {
  double? pbDuration,
}) {
  final pb = delta.pb;
  final dg = delta.dg;
  final pbSec = pb == null ? previous.pbPosSec : pb.positionMs / 1000;
  final dgSec = dg == null ? previous.dgPosSec : dg.positionMs / 1000;
  final duration = (pb?.durationMs ?? 0) > 0
      ? pb!.durationMs! / 1000
      : (pbDuration ?? previous.pbDurSec);
  final completed = previous.isCompleted || delta.lessonCompleted;
  final pct = libraryPodcastPercent(
    savedPercent: completed && duration <= 1 ? 100 : previous.progressPct,
    liveSeconds: pb == null ? null : pbSec,
    durationSeconds: duration,
  );
  return previous.copyWith(
    isCompleted: completed,
    hasStarted: previous.hasStarted || completed || pbSec > .5 || dgSec > .5,
    progressPct: pct,
    pbPosSec: pbSec,
    pbSegIdx: pb?.segmentIndex,
    pbDurSec: duration,
    dgPosSec: dgSec,
    dgSegIdx: dg?.segmentIndex,
    dgDurSec: (dg?.durationMs ?? 0) > 0 ? dg!.durationMs! / 1000 : null,
    updatedAtMs: math.max(previous.updatedAtMs, math.max(delta.completedAtMs,
        math.max(pb?.updatedAtMs ?? 0, dg?.updatedAtMs ?? 0))),
  );
}

/// Pure regression seam for the real player's in-memory PB/DG progress updates.
/// Keeps the existing persisted ep_study_progress_v1 wire format unchanged.
LessonProgressRecord nextLessonProgressSnapshot({
  required LessonProgressRecord prev,
  required String track,
  required double currentPositionSec,
  required int currentSegmentIndex,
  required double durationSec,
  required bool playing,
  required bool viewingPlayer,
  required bool markPbComplete,
  required int nowMs,
  bool isSeeking = false,
}) {
  final evaluated = PlaybackContractPolicy.evaluateProgress(
    wasPreviouslyCompleted: prev.isCompleted,
    wasPreviouslyStarted: prev.hasStarted,
    previousPct: prev.progressPct,
    track: track,
    currentPositionSec: currentPositionSec,
    durationSec: durationSec,
    naturalEnded: markPbComplete,
    isSeeking: isSeeking,
  );

  return prev.copyWith(
    isCompleted: evaluated.isCompleted,
    hasStarted: evaluated.hasStarted || viewingPlayer || playing,
    progressPct: evaluated.progressPct,
    lastTrack: track,
    pbPosSec: track == 'pb' ? currentPositionSec : prev.pbPosSec,
    pbSegIdx: track == 'pb' ? currentSegmentIndex : prev.pbSegIdx,
    pbDurSec: track == 'pb' && durationSec > 1.0
        ? durationSec
        : prev.pbDurSec,
    dgPosSec: track == 'dg' ? currentPositionSec : prev.dgPosSec,
    dgSegIdx: track == 'dg' ? currentSegmentIndex : prev.dgSegIdx,
    dgDurSec: track == 'dg' && durationSec > 1.0
        ? durationSec
        : prev.dgDurSec,
    updatedAtMs: nowMs,
  );
}

/// Platform-adaptive scroll behavior tailored for Web and in-car Chromium (Tesla OS / Linux):
/// - Enforces [BouncingScrollPhysics] across all platforms so Tesla Linux Chromium retains natural
///   momentum and bounce animations instead of abruptly halting on boundaries.
/// - Returns child directly in [buildScrollbar], preventing Flutter from auto-injecting
///   a duplicate desktop scrollbar on Linux that collides with the app's custom [RawScrollbar].
/// - Expands [dragDevices] to accept touch, mouse, stylus, and trackpad inputs.
class TeslaWebScrollBehavior extends MaterialScrollBehavior {
  const TeslaWebScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    // Rely exclusively on the custom RawScrollbar in the application layer
    // to avoid overlapping double scrollbars on Linux/Tesla Web.
    return child;
  }

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const BouncingScrollPhysics(
      parent: AlwaysScrollableScrollPhysics(),
    );
  }

  @override
  Set<PointerDeviceKind> get dragDevices => const <PointerDeviceKind>{
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
    PointerDeviceKind.trackpad,
  };
}

class EnglishPodTrancyApp extends StatelessWidget {
  final AppThemePreference initialPreference;
  final WebLaunchData? launchData;

  const EnglishPodTrancyApp({
    super.key,
    this.initialPreference = AppThemePreference.system,
    this.launchData,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EnglishPod Player',
      scrollBehavior: const TeslaWebScrollBehavior(),
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: AppPalette.paper.bgWell,
        fontFamily: '.SF Pro Display',
        fontFamilyFallback: const ['EpCjkFallback'],
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppPalette.dark.bgWell,
        fontFamily: '.SF Pro Display',
        fontFamilyFallback: const ['EpCjkFallback'],
      ),
      builder: (ctx, child) {
        if (child == null) return const SizedBox.shrink();
        return ValueListenableBuilder<HostSafeInsets>(
          valueListenable: hostSafeAreaInsets,
          builder: (context, insets, content) {
            if (insets.top <= 0.0 && insets.bottom <= 0.0) {
              return content!;
            }
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(
                padding: mq.padding.copyWith(
                  top: math.max(mq.padding.top, insets.top),
                  bottom: math.max(mq.padding.bottom, insets.bottom),
                ),
                viewPadding: mq.viewPadding.copyWith(
                  top: math.max(mq.viewPadding.top, insets.top),
                  bottom: math.max(mq.viewPadding.bottom, insets.bottom),
                ),
              ),
              child: content!,
            );
          },
          child: child,
        );
      },
      home: ImmersivePlayerScreen(
        initialPreference: initialPreference,
        launchData: launchData,
      ),
    );
  }
}

/// Custom iOS Full-Screen Rightward Pop Gesture Recognizer (`interactiveContentPopGestureRecognizer`):
/// - Sets `onlyAcceptDragOnThreshold = true` so tapping a `Listener`-based widget
///   (with no competing `GestureRecognizer` in the arena) NEVER prematurely triggers `onStart`!
/// - Immediately yields the `GestureArena` (`GestureDisposition.rejected`) on leftward movement
///   (`dx < -8px`) or vertical movement (`dy > 10px && dy > dx * 0.75`) so `ScrollablePositionedList`
///   vertical transcript scrolling is 100% unaffected.
/// - Requires strictly rightward movement (`globalDistanceMoved > slop`) AND horizontal dominance
///   (`globalDistanceMoved > _maxVerticalDeviation * 1.6`) before accepting.
class _RightwardPopDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  _RightwardPopDragGestureRecognizer({super.debugOwner}) {
    onlyAcceptDragOnThreshold = true;
  }

  Offset _downGlobalPos = Offset.zero;
  double _maxVerticalDeviation = 0.0;
  bool _disqualified = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downGlobalPos = event.position;
    _maxVerticalDeviation = 0.0;
    _disqualified = false;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && !_disqualified) {
      final double dx = event.position.dx - _downGlobalPos.dx;
      final double dy = (event.position.dy - _downGlobalPos.dy).abs();
      if (dy > _maxVerticalDeviation) {
        _maxVerticalDeviation = dy;
      }
      if (dx < -8.0 || (dy > 10.0 && dy > dx * 0.75)) {
        _disqualified = true;
        resolve(GestureDisposition.rejected);
        return;
      }
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    if (_disqualified) return false;
    final double slop = computeHitSlop(pointerDeviceKind, gestureSettings);
    return globalDistanceMoved > slop &&
        globalDistanceMoved > _maxVerticalDeviation * 1.6;
  }
}

/// Custom Painter for EnglishPod Hand-Drawn Smiley Brand Mark:
/// Strict drawing order per authentic sketch flow:
/// 1. Head loop: Drawn counter-clockwise (Top -> Left -> Bottom -> Right -> Top)
/// 2. Left eye: Drawn from top to bottom
/// 3. Right eye: Drawn from top to bottom
/// 4. Smile curve: Drawn from left to right
class _HandDrawnSmileyPainter extends CustomPainter {
  final double progress; // 0.0 to 1.0 (relative to drawing phase 0.0 to 0.80)
  final Color color;
  final bool isDark;
  final double bloom; // 0.0 to 1.0 (ambient illumination glow)

  _HandDrawnSmileyPainter({
    required this.progress,
    required this.color,
    required this.isDark,
    this.bloom = 0.0,
  });

  // Canonical AppIcon Vector Paths (Exact 1:1 match to home screen brand icon)
  static final Path _canonicalHead = Path()
    ..fillType = PathFillType.evenOdd
    ..moveTo(47.21, 27.11)
    ..cubicTo(48.52, 26.86, 49.60, 27.00, 50.59, 27.41)
    ..cubicTo(51.59, 27.81, 52.21, 29.30, 53.18, 29.54)
    ..cubicTo(54.15, 29.77, 55.18, 28.88, 56.41, 28.81)
    ..cubicTo(57.64, 28.74, 58.93, 28.68, 60.56, 29.14)
    ..cubicTo(62.19, 29.61, 64.62, 30.63, 66.19, 31.61)
    ..cubicTo(67.76, 32.59, 68.82, 33.73, 69.97, 35.03)
    ..cubicTo(71.12, 36.33, 72.01, 37.29, 73.09, 39.41)
    ..cubicTo(74.17, 41.53, 75.74, 45.46, 76.46, 47.74)
    ..cubicTo(77.17, 50.03, 77.23, 51.52, 77.39, 53.11)
    ..cubicTo(77.54, 54.70, 77.54, 55.75, 77.39, 57.29)
    ..cubicTo(77.23, 58.83, 76.96, 60.61, 76.46, 62.36)
    ..cubicTo(75.96, 64.11, 75.23, 66.13, 74.40, 67.80)
    ..cubicTo(73.57, 69.47, 72.55, 71.00, 71.47, 72.37)
    ..cubicTo(70.38, 73.73, 69.71, 74.71, 67.87, 75.97)
    ..cubicTo(66.02, 77.22, 63.02, 79.07, 60.41, 79.91)
    ..cubicTo(57.80, 80.75, 54.61, 81.03, 52.21, 80.99)
    ..cubicTo(49.81, 80.95, 47.79, 80.26, 46.01, 79.69)
    ..cubicTo(44.23, 79.12, 42.61, 78.19, 41.51, 77.59)
    ..cubicTo(40.40, 77.00, 40.48, 77.17, 39.38, 76.12)
    ..cubicTo(38.28, 75.07, 36.10, 72.95, 34.91, 71.29)
    ..cubicTo(33.71, 69.64, 32.82, 67.58, 32.21, 66.19)
    ..cubicTo(31.60, 64.80, 31.56, 64.39, 31.24, 62.96)
    ..cubicTo(30.93, 61.52, 30.47, 59.23, 30.31, 57.59)
    ..cubicTo(30.16, 55.95, 30.21, 54.60, 30.31, 53.11)
    ..cubicTo(30.42, 51.62, 30.48, 50.63, 30.94, 48.64)
    ..cubicTo(31.41, 46.66, 32.25, 43.40, 33.11, 41.21)
    ..cubicTo(33.97, 39.02, 35.19, 36.99, 36.11, 35.51)
    ..cubicTo(37.03, 34.03, 37.52, 33.42, 38.62, 32.32)
    ..cubicTo(39.73, 31.22, 41.28, 29.78, 42.71, 28.91)
    ..cubicTo(44.14, 28.04, 45.90, 27.36, 47.21, 27.11)
    ..close()
    ..moveTo(50.57, 30.50)
    ..cubicTo(50.42, 30.30, 47.82, 31.03, 46.31, 31.91)
    ..cubicTo(44.79, 32.79, 42.78, 34.48, 41.48, 35.78)
    ..cubicTo(40.18, 37.08, 39.50, 38.00, 38.51, 39.71)
    ..cubicTo(37.51, 41.41, 36.27, 43.97, 35.51, 46.01)
    ..cubicTo(34.75, 48.05, 34.31, 49.96, 33.94, 51.94)
    ..cubicTo(33.58, 53.93, 33.32, 55.96, 33.32, 57.90)
    ..cubicTo(33.32, 59.84, 33.50, 61.66, 33.94, 63.56)
    ..cubicTo(34.39, 65.46, 35.10, 67.65, 36.00, 69.30)
    ..cubicTo(36.91, 70.94, 38.19, 72.36, 39.38, 73.42)
    ..cubicTo(40.56, 74.49, 41.46, 75.04, 43.10, 75.70)
    ..cubicTo(44.75, 76.35, 47.48, 77.07, 49.24, 77.36)
    ..cubicTo(51.01, 77.64, 51.95, 77.64, 53.69, 77.39)
    ..cubicTo(55.43, 77.14, 58.13, 76.38, 59.67, 75.87)
    ..cubicTo(61.20, 75.35, 61.55, 75.25, 62.89, 74.29)
    ..cubicTo(64.23, 73.33, 66.51, 71.41, 67.72, 70.12)
    ..cubicTo(68.94, 68.84, 69.25, 68.45, 70.20, 66.60)
    ..cubicTo(71.16, 64.76, 72.81, 60.86, 73.46, 59.06)
    ..cubicTo(74.10, 57.25, 73.98, 57.43, 74.09, 55.79)
    ..cubicTo(74.19, 54.15, 74.44, 51.56, 74.09, 49.21)
    ..cubicTo(73.74, 46.86, 72.69, 43.56, 72.00, 41.70)
    ..cubicTo(71.31, 39.84, 70.78, 39.17, 69.97, 38.03)
    ..cubicTo(69.15, 36.90, 67.97, 35.68, 67.09, 34.91)
    ..cubicTo(66.21, 34.14, 65.68, 33.82, 64.69, 33.41)
    ..cubicTo(63.70, 33.00, 62.67, 32.49, 61.16, 32.44)
    ..cubicTo(59.64, 32.39, 57.46, 32.48, 55.61, 33.11)
    ..cubicTo(53.76, 33.74, 52.52, 34.22, 50.03, 36.23)
    ..cubicTo(47.55, 38.25, 42.40, 43.72, 40.72, 45.22)
    ..cubicTo(39.04, 46.73, 39.92, 45.91, 39.95, 45.24)
    ..cubicTo(39.98, 44.57, 40.43, 42.46, 40.91, 41.21)
    ..cubicTo(41.39, 39.96, 41.79, 39.09, 42.83, 37.73)
    ..cubicTo(43.88, 36.38, 45.89, 34.28, 47.18, 33.08)
    ..cubicTo(48.47, 31.87, 50.71, 30.69, 50.57, 30.50)
    ..close();

  static final Path _canonicalLeftEye = Path()
    ..moveTo(46.36, 47.86)
    ..cubicTo(46.53, 47.65, 46.88, 47.58, 47.28, 47.82)
    ..cubicTo(47.68, 48.06, 48.00, 47.71, 48.79, 49.31)
    ..cubicTo(49.58, 50.91, 51.75, 56.12, 52.04, 57.44)
    ..cubicTo(52.32, 58.75, 50.96, 57.48, 50.51, 57.19)
    ..cubicTo(50.05, 56.90, 50.01, 57.04, 49.31, 55.69)
    ..cubicTo(48.61, 54.34, 46.80, 50.39, 46.31, 49.09)
    ..cubicTo(45.82, 47.79, 46.20, 48.08, 46.36, 47.86)
    ..close();

  static final Path _canonicalRightEye = Path()
    ..moveTo(51.77, 45.16)
    ..cubicTo(51.56, 43.92, 52.91, 45.09, 53.47, 45.53)
    ..cubicTo(54.02, 45.98, 54.39, 46.24, 55.09, 47.81)
    ..cubicTo(55.79, 49.38, 57.47, 53.79, 57.65, 54.96)
    ..cubicTo(57.84, 56.12, 56.70, 55.12, 56.21, 54.79)
    ..cubicTo(55.72, 54.46, 55.46, 54.59, 54.72, 52.98)
    ..cubicTo(53.98, 51.38, 51.97, 46.40, 51.77, 45.16)
    ..close();

  static final Path _canonicalSmile = Path()
    ..moveTo(66.75, 51.17)
    ..cubicTo(67.12, 50.52, 68.00, 51.56, 68.47, 52.13)
    ..cubicTo(68.93, 52.71, 69.49, 53.30, 69.56, 54.64)
    ..cubicTo(69.63, 55.99, 69.55, 58.36, 68.89, 60.19)
    ..cubicTo(68.24, 62.02, 66.69, 64.24, 65.62, 65.62)
    ..cubicTo(64.55, 67.00, 63.57, 67.67, 62.47, 68.47)
    ..cubicTo(61.36, 69.26, 60.55, 69.85, 58.99, 70.39)
    ..cubicTo(57.43, 70.93, 55.00, 71.71, 53.10, 71.70)
    ..cubicTo(51.20, 71.68, 49.21, 71.14, 47.60, 70.30)
    ..cubicTo(45.99, 69.46, 44.57, 68.08, 43.43, 66.67)
    ..cubicTo(42.30, 65.25, 41.39, 63.16, 40.80, 61.80)
    ..cubicTo(40.21, 60.44, 39.98, 59.42, 39.91, 58.49)
    ..cubicTo(39.84, 57.56, 40.13, 56.40, 40.39, 56.23)
    ..cubicTo(40.66, 56.07, 40.88, 56.12, 41.50, 57.50)
    ..cubicTo(42.12, 58.88, 43.30, 62.95, 44.10, 64.50)
    ..cubicTo(44.90, 66.05, 45.31, 66.19, 46.31, 66.79)
    ..cubicTo(47.31, 67.39, 48.98, 67.89, 50.10, 68.10)
    ..cubicTo(51.23, 68.31, 52.02, 68.22, 53.06, 68.06)
    ..cubicTo(54.09, 67.89, 54.97, 67.72, 56.29, 67.09)
    ..cubicTo(57.61, 66.46, 59.67, 65.32, 60.97, 64.27)
    ..cubicTo(62.27, 63.22, 63.21, 62.16, 64.09, 60.79)
    ..cubicTo(64.97, 59.42, 65.81, 57.66, 66.26, 56.06)
    ..cubicTo(66.70, 54.46, 66.39, 51.83, 66.75, 51.17)
    ..close();

  // Dynamic Reveal Clipping Helpers
  // Gap midline knots (deltaAngleCCW from _headStartAngle, radius) separating
  // the outer starting stroke (r > gapR) from the inner ending tail (r < gapR)
  // so the ending hook never appears prematurely during the opening stroke.
  static const double _headCx = 53.5;
  static const double _headCy = 54.0;
  static final double _headStartAngle = math.atan2(29.54 - _headCy, 53.18 - _headCx);
  static const List<(double, double)> _headGapKnots = [
    (0.0000, 24.46),
    (0.1110, 23.68),
    (0.2911, 22.53),
    (0.5689, 20.65),
    (0.7818, 19.33),
    (1.0764, 17.71),
  ];
  static const double _headTailEndDa = 1.0764;
  static const double _headTotalSweep = 2 * math.pi + _headTailEndDa;

  static double _gapRadiusAt(double da) {
    if (da <= _headGapKnots.first.$1) return _headGapKnots.first.$2;
    for (int i = 0; i < _headGapKnots.length - 1; i++) {
      final (a0, r0) = _headGapKnots[i];
      final (a1, r1) = _headGapKnots[i + 1];
      if (da >= a0 && da <= a1) {
        return r0 + ((da - a0) / (a1 - a0)) * (r1 - r0);
      }
    }
    return 0.0;
  }

  static Path _createHeadOuterLoopClip(double sweepRad) {
    if (sweepRad <= 0.0) return Path();
    const double rOut = 45.0;
    final path = Path();
    final int steps = math.max(8, (64 * sweepRad / (2 * math.pi)).round());
    for (int i = 0; i <= steps; i++) {
      final double da = sweepRad * i / steps;
      final double a = _headStartAngle - da;
      final double x = _headCx + rOut * math.cos(a);
      final double y = _headCy + rOut * math.sin(a);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    if (sweepRad > _headTailEndDa) {
      path.lineTo(_headCx, _headCy);
      for (int i = _headGapKnots.length - 1; i >= 0; i--) {
        final (da, r) = _headGapKnots[i];
        final double a = _headStartAngle - da;
        path.lineTo(_headCx + r * math.cos(a), _headCy + r * math.sin(a));
      }
    } else {
      final double aEnd = _headStartAngle - sweepRad;
      final double rEnd = _gapRadiusAt(sweepRad);
      path.lineTo(_headCx + rEnd * math.cos(aEnd), _headCy + rEnd * math.sin(aEnd));
      for (int i = _headGapKnots.length - 1; i >= 0; i--) {
        final (da, r) = _headGapKnots[i];
        if (da < sweepRad) {
          final double a = _headStartAngle - da;
          path.lineTo(_headCx + r * math.cos(a), _headCy + r * math.sin(a));
        }
      }
    }
    path.close();
    return path;
  }

  static Path _createHeadInnerTailClip(double tailSweep) {
    if (tailSweep <= 0.0) return Path();
    final path = Path()..moveTo(_headCx, _headCy);
    // Slight -0.05 rad overlap inside the already-drawn top-right neck avoids any AA seam.
    final double aPre = _headStartAngle + 0.05;
    final double rPre = _headGapKnots.first.$2;
    path.lineTo(_headCx + rPre * math.cos(aPre), _headCy + rPre * math.sin(aPre));
    for (final (da, r) in _headGapKnots) {
      if (da <= tailSweep) {
        final double a = _headStartAngle - da;
        path.lineTo(_headCx + r * math.cos(a), _headCy + r * math.sin(a));
      }
    }
    final double aEnd = _headStartAngle - tailSweep;
    final double rEnd = _gapRadiusAt(tailSweep);
    path.lineTo(_headCx + rEnd * math.cos(aEnd), _headCy + rEnd * math.sin(aEnd));
    path.close();
    return path;
  }

  static Path _createLeftEyeClip(double t) {
    if (t <= 0.0) return Path();
    if (t >= 1.0) return Path()..addRect(const Rect.fromLTWH(0, 0, 108, 108));
    final double yCut = 47.0 + t * (59.0 - 47.0);
    return Path()..addRect(Rect.fromLTRB(40.0, 46.0, 56.0, yCut));
  }

  static Path _createRightEyeClip(double t) {
    if (t <= 0.0) return Path();
    if (t >= 1.0) return Path()..addRect(const Rect.fromLTWH(0, 0, 108, 108));
    final double yCut = 43.0 + t * (57.0 - 43.0);
    return Path()..addRect(Rect.fromLTRB(50.0, 42.0, 62.0, yCut));
  }

  static Path _createSmileClip(double t) {
    if (t <= 0.0) return Path();
    if (t >= 1.0) return Path()..addRect(const Rect.fromLTWH(0, 0, 108, 108));
    const double cx = 53.5;
    const double cy = 45.0;
    const double r = 38.0;
    const double startAngle = 2.53; // ~145 deg (left corner of smile)
    const double endAngle = 0.35;   // ~20 deg (right corner of smile)
    final path = Path()..moveTo(cx, cy);
    final int steps = math.max(3, (24 * t).round());
    for (int i = 0; i <= steps; i++) {
      final double a = startAngle - (t * (startAngle - endAngle) * i / steps);
      path.lineTo(cx + r * math.cos(a), cy + r * math.sin(a));
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final double scale = size.width / 108.0;
    canvas.save();
    canvas.scale(scale, scale);

    // Clean canvas without any gray background lines per user request!
    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    // Staggered sequence strictly in order:
    // 1. Head loop counter-clockwise (0.00 ~ 0.44) - immediate positive velocity on frame 1!
    // 2. Left eye top-to-bottom (0.44 ~ 0.58)
    // 3. Right eye top-to-bottom (0.58 ~ 0.72)
    // 4. Smile curve left-to-right (0.72 ~ 1.00)
    final double tHead = (progress / 0.44).clamp(0.0, 1.0);
    final double pHead = Curves.easeInOutQuad.transform(tHead);
    // Start cleanly from empty canvas so the OS launch handoff never freezes on a static dot.
    final double drawPHead = tHead > 0.0 ? pHead : 0.0;

    final double tLE = ((progress - 0.44) / 0.14).clamp(0.0, 1.0);
    final double pLE = Curves.easeOutCubic.transform(tLE);

    final double tRE = ((progress - 0.58) / 0.14).clamp(0.0, 1.0);
    final double pRE = Curves.easeOutCubic.transform(tRE);

    final double tSmile = ((progress - 0.72) / 0.28).clamp(0.0, 1.0);
    final double pSmile = Curves.easeOutCubic.transform(tSmile);

    // 1. Draw head as a single continuous counter-clockwise spiral (outer loop -> inner tail)
    if (drawPHead > 0.001) {
      if (drawPHead >= 0.999) {
        canvas.drawPath(_canonicalHead, fillPaint);
      } else {
        final double sweep = drawPHead * _headTotalSweep;
        final double outerSweep = math.min(2 * math.pi, sweep);
        canvas.save();
        canvas.clipPath(_createHeadOuterLoopClip(outerSweep));
        canvas.drawPath(_canonicalHead, fillPaint);
        canvas.restore();

        if (sweep > 2 * math.pi) {
          final double tailSweep = math.min(_headTailEndDa, sweep - 2 * math.pi);
          canvas.save();
          canvas.clipPath(_createHeadInnerTailClip(tailSweep));
          canvas.drawPath(_canonicalHead, fillPaint);
          canvas.restore();
        }
      }
    }

    // 2. Draw left eye (top to bottom)
    if (tLE > 0.0) {
      canvas.save();
      canvas.clipPath(_createLeftEyeClip(pLE));
      canvas.drawPath(_canonicalLeftEye, fillPaint);
      canvas.restore();
    }

    // 3. Draw right eye (top to bottom)
    if (tRE > 0.0) {
      canvas.save();
      canvas.clipPath(_createRightEyeClip(pRE));
      canvas.drawPath(_canonicalRightEye, fillPaint);
      canvas.restore();
    }

    // 4. Draw smile (left to right)
    if (tSmile > 0.0) {
      canvas.save();
      canvas.clipPath(_createSmileClip(pSmile));
      canvas.drawPath(_canonicalSmile, fillPaint);
      canvas.restore();
    }

    // Bloom glow underneath when drawing is completed
    if (bloom > 0.01) {
      final glowPaint = Paint()
        ..color = color.withValues(alpha: (0.35 * bloom).clamp(0.0, 1.0))
        ..style = PaintingStyle.fill
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8.0);

      canvas.drawPath(_canonicalHead, glowPaint);
      canvas.drawPath(_canonicalLeftEye, glowPaint);
      canvas.drawPath(_canonicalRightEye, glowPaint);
      canvas.drawPath(_canonicalSmile, glowPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HandDrawnSmileyPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.color != color ||
        oldDelegate.isDark != isDark ||
        oldDelegate.bloom != bloom;
  }
}

/// Animated Hand-Drawn Splash Overlay:
/// 1. Draws the EnglishPod hand-drawn smiley stroke-by-stroke (0.00 ~ 0.80):
///    - Head loop counter-clockwise (0.00 ~ 0.35)
///    - Left eye (0.35 ~ 0.46)
///    - Right eye (0.46 ~ 0.58)
///    - Smile curve (0.58 ~ 0.80)
/// 2. Joyful pulse & light bloom anticipation upon smile completion (0.80 ~ 0.85)
/// 3. Camera Zoom (Scale 1.0 -> 3.8) & seamless dissolve reveal (0.85 ~ 1.00)
class _EnglishPodAnimatedSplashOverlay extends StatelessWidget {
  final AnimationController controller;
  final AppPalette palette;
  final VoidCallback? onSkip;

  const _EnglishPodAnimatedSplashOverlay({
    required this.controller,
    required this.palette,
    this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    final double v = controller.value.clamp(0.0, 1.0);

    // The OS chooses its launch palette before the app can read a manual
    // theme. Ease toward that preference during the first part of the stroke.
    final launch = MediaQuery.platformBrightnessOf(context) == Brightness.dark
        ? AppPalette.dark
        : AppPalette.paper;
    final handoff = Curves.easeInOut.transform((v / .18).clamp(0.0, 1.0));
    final paper = Color.lerp(launch.bgWell, palette.bgWell, handoff)!;
    final ink = Color.lerp(launch.accent, palette.accent, handoff)!;

    // Phase 1: Hand-drawn stroke progress (0.00 ~ 0.80)
    final double drawProgress = (v / 0.80).clamp(0.0, 1.0);

    // Overlap soft light bloom with the end of the smile (0.72 ~ 0.80) so there
    // is zero dead-stop pause before zooming out.
    final double bloom = ((v - 0.72) / 0.08).clamp(0.0, 1.0);

    // Phase 2: Immediate monotonic Camera Zoom (Scale 1.0 -> 3.8, 0.80 ~ 1.00)
    // using easeOutQuad for brisk, continuous momentum straight out of the smile.
    final double zoomT = ((v - 0.80) / 0.20).clamp(0.0, 1.0);
    final double curvedZoom = Curves.easeOutQuad.transform(zoomT);
    final double totalScale = 1.0 + 2.8 * curvedZoom; // 1.0 -> 3.8

    // Splash background and content opacities
    final double bgOpacity = (1.0 - 1.25 * curvedZoom).clamp(0.0, 1.0);
    final double contentOpacity = (1.0 - 1.25 * curvedZoom).clamp(0.0, 1.0);

    return IgnorePointer(
      ignoring: v >= 0.99,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSkip,
        child: ColoredBox(
          color: paper.withValues(alpha: bgOpacity),
          child: Center(
            child: Opacity(
              opacity: contentOpacity,
              child: Transform.scale(
                scale: totalScale,
                child: CustomPaint(
                  size: const Size(160, 160),
                  painter: _HandDrawnSmileyPainter(
                    progress: drawProgress,
                    color: ink,
                    isDark: palette.isDark,
                    bloom: bloom,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

bool shouldShowPlayerBuffering(PlayerState state) {
  final processing = transportProcessingState(state);
  return processing == ProcessingState.loading ||
      processing == ProcessingState.buffering;
}

class ImmersivePlayerScreen extends StatefulWidget {
  final ContractPlayer? webPlayer;
  final AppThemePreference initialPreference;
  final WebLaunchData? launchData;
  final SyncEngine? syncEngine;
  final QrScannerCallback? qrScanner;

  const ImmersivePlayerScreen({
    this.webPlayer,
    super.key,
    this.initialPreference = AppThemePreference.system,
    this.launchData,
    this.syncEngine,
    this.qrScanner,
  });

  @override
  State<ImmersivePlayerScreen> createState() => _ImmersivePlayerScreenState();
}

class _ImmersivePlayerScreenState extends State<ImmersivePlayerScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const MethodChannel _wakelockChannel =
      MethodChannel('com.englishpod.trancy/wakelock');
  AppLifecycleState _appLifecycleState = AppLifecycleState.resumed;
  bool _lastKeepScreenOnApplied = false;

  ItemScrollController _itemScrollController = ItemScrollController();
  ItemPositionsListener _itemPositionsListener =
      ItemPositionsListener.create();
  late final _libraryControllers = {
    for (final filter in ['all', 'in_progress', 'completed'])
      filter: _useWeb ? _WebLibraryController() : ScrollController(),
  };
  ScrollController get _libraryScrollController =>
      _libraryControllers[_libraryFilter]!;
  double _lastLibraryViewportHeight = 520.0;
  int _lastLibraryColumns = 1;
  final ScrollController _vocabScrollController = ScrollController();

  // Two main screens: 'library' (Screen 1) and 'player' (Screen 2)
  String _activeScreen = 'library';
  final _selectedFilter = ValueNotifier<String>('all');
  String get _libraryFilter => _selectedFilter.value;

  // Unified 2-Layer Navigation Controller (0.0 = Library Screen 1, 1.0 = Player Screen 2)
  // Drives both full-screen interactive right-swipe pop and button push/pop transitions
  // while keeping both screens permanently mounted in the Stack (zero unmount/remount flash!).
  late final AnimationController _screenTransitionController;
  bool _isInteractivePopActive = false;
  bool _pointerInSliderZone = false;

  // Screen 2 inline view tab: 'pb' (Podcast), 'dg' (Dialogue), or 'vocab' (Inline Vocab)
  String _playerTab = 'pb';
  // Currently active audio source track ('pb' or 'dg')
  String _currentTrack = 'pb';

  // Directional slide state for P8 Page Slide transitions (+1 = forward/right, -1 = backward/left)
  int _tabSlideDirection = 1;

  // P21 Accordion state (`transitions.dev/detail.html?t=accordion`)
  final Set<String> _expandedVocabWords = {};
  final Set<int> _collapsedStageBoxIds = {};
  int _stageLayoutRevision = 0;

  List<LessonSummary> _lessons = [];
  LessonDetail? _currentLesson;
  RegExp? _vocabHighlightRegex;

  Map<String, LessonProgressRecord> _progressMap = {};
  // Preloading a library card is not a learning event. Until a lesson was
  // opened locally or restored, there is no last-opened value to persist or send.
  String? _lastOpenedLessonId;
  String get _libraryLessonId =>
      _lastOpenedLessonId ?? _lessons.firstOrNull?.lessonId ?? '0001';

  int _activeSegIndex = 0;
  double _currentPositionSec = 0.0;
  double _durationSec = 0.0;
  bool _isPlaying = false;
  // Extend the indicator locally without rebuilding the transcript on each tick.
  final _audioPulse = ValueNotifier<int>(0);
  bool get _showAudioPulse => _isPlaying &&
      (_useWeb ? !(_web?.loading ?? true) : !_isAudioLoading && !_isAudioBuffering);

  // Audio loading guard: prevents transient 0.0s emissions during setFilePath/setAsset
  // from ever resetting _currentPositionSec, _activeSegIndex, or saved progress!
  bool _isAudioLoading = false;
  bool _isAudioBuffering = false;
  Timer? _nativeLoadingIndicatorTimer;
  bool _nativeShowAudioLoading = false;
  // Keep the preview separate from playback, checkpoints and the host bridge.
  ({double seconds, int? index})? _scrubPreview;
  bool get _isDraggingSlider => _scrubPreview != null;
  double get _displayPosition => _scrubPreview?.seconds ?? _currentPositionSec;
  int get _displaySegment => _scrubPreview?.index ?? _activeSegIndex;
  int _audioLoadToken = 0;
  final _resume = NativeResume();
  Completer<void>? _loadingAudio;
  Future<void>? _startingSync;
  int _seekRequest = 0;
  bool _userSeeking = false;
  bool _audioLoadFailed = false;
  int _transportTap = 0;
  ({int source, double position})? _pendingPlayTap;

  // EP-PBC-001: progress snapshots are serialised in the order they were taken.
  // A failed write must not poison the queue — the next snapshot rewrites the
  // whole state, so a transient storage failure self-heals instead of dropping
  // everything that follows it.
  Future<void> _progressWrites = Future<void>.value();
  int _progressRevision = 0;
  bool _progressSaved = true;
  final _playbackNotice = FloatingNotice();
  SyncEngine? _syncEngine;
  final _pillSyncStatus = ValueNotifier(SyncStatus.unlinked);
  final _syncProgressPillKey=GlobalKey<SyncProgressPillState>();
  bool _syncModalOpening=false;
  bool _ownsSyncEngine = false;

  /// Whether the last progress snapshot actually reached disk. Kept for the
  /// existing status surface; no layout depends on it.
  bool get progressSaved => _progressSaved;

  /// Audio load timeout: a stalled request must fail like any other failure
  /// instead of leaving the player half-loaded forever.
  static const Duration _audioLoadTimeout = Duration(seconds: 20);

  bool get _idleLibrary => mounted && !_useWeb && _activeScreen == 'library' &&
      !_isPlaying && !_globalPlayer.playing && !_isAudioLoading &&
      !_isDraggingSlider && !_userSeeking && !_audioLoadFailed;

  void _showNativePosition(int millis) {
    final seconds = millis / 1000;
    final index = _findSegmentIndexForSec(_activeSegments, seconds);
    setState(() {
      _currentPositionSec = seconds;
      _activeSegIndex = index;
    });
  }

  Future<bool> _alignLibrary() async {
    if (_resume.pendingMs == null && !_resume.aligning) return true;
    if (!_idleLibrary) return false;
    try {
      return await _resume.align(
        canSeek: () => _idleLibrary,
        seek: (ms) async {
          if (_globalPlayer.position.inMilliseconds != ms) {
            await _globalPlayer.seek(Duration(milliseconds: ms));
          }
        },
        onAligned: _showNativePosition,
      );
    } catch (error) {
      debugPrint('Could not apply playback checkpoint: $error');
      if (mounted) {
        _playbackNotice.show(context, 'Could not resume. Tap play to retry.',
            dark: _isDarkTheme);
      }
      return false;
    }
  }

  // Wait for an existing pull only. A tap should never start a network round
  // trip or prevent offline listening once a failed pull has finished.
  Future<bool> _libraryReady({String? lessonId}) async {
    if (_activeScreen != 'library' || _isPlaying) return true;
    try {
      await _startingSync;
      await _syncEngine?.pendingSync;
    } catch (error) {
      // The engine reports offline/error to the sync pill and retains edits.
      debugPrint('Resuming from the last saved checkpoint (${error.runtimeType}).');
    }
    if (!mounted || _activeScreen != 'library') return false;
    // A different lesson can start its own load, even if the old source failed.
    if (lessonId != null && lessonId != _currentLesson?.lessonId) return true;
    if (_audioLoadFailed && _currentLesson != null) {
      await _loadLesson(_currentLesson!.lessonId);
    }
    while (mounted && _loadingAudio != null) {
      await _loadingAudio!.future;
    }
    if (!_idleLibrary || _currentLesson == null) return false;
    return _alignLibrary();
  }

  Future<void> _flushPendingSync() async {
    try {
      await _syncEngine?.flushPending();
    } catch (error) {
      debugPrint('Progress queued for retry (${error.runtimeType}).');
    }
  }

  Future<void> _systemPlay() async {
    final tap = ++_transportTap;
    if (await _libraryReady() && mounted && tap == _transportTap) {
      await _safePlay();
    }
  }

  Future<void> _systemPause() async {
    ++_transportTap;
    _pendingPlayTap = null;
    await _globalPlayer.pause();
  }

  Future<void> _seekFromUser(Duration position) async {
    if (_isAudioLoading || _currentLesson == null) return;
    final token = _audioLoadToken;
    final request = ++_seekRequest;
    if (_resume.aligning) await _alignLibrary();
    if (!mounted || token != _audioLoadToken || request != _seekRequest) return;
    _userSeeking = true;
    final ms = _durationSec > 0
        ? position.inMilliseconds.clamp(0, (_durationSec * 1000).round())
        : math.max(0, position.inMilliseconds);
    try {
      await _globalPlayer.seek(Duration(milliseconds: ms));
      if (!mounted || token != _audioLoadToken || request != _seekRequest) return;
      _showNativePosition(ms);
      await _saveProgressSnapshot(forceDiskFlush: true, userSeek: true);
    } finally {
      if (request == _seekRequest) _userSeeking = false;
    }
  }

  /// Starts playback and swallows the rejection.
  ///
  /// Browsers reject `play()` when no user gesture is present. Awaiting it
  /// unguarded turns that expected state into an uncaught async error, which
  /// also trips the Web boot smoke test. The player stream stays paused, so
  /// the UI needs no extra state for the blocked case.
  Future<void> _safePlay() async {
    try {
      await _globalPlayer.play();
    } catch (error) {
      final blocked = isAutoplayBlocked(error);
      debugPrint(
        blocked
            ? 'Playback waits for user gesture: $error'
            : 'Playback start failed: $error',
      );
    }
  }

  void _confirmTransportTap() {
    if (!mounted || _appLifecycleState != AppLifecycleState.resumed) return;
    buttonHaptic();
  }

  // Both players report play intent before the audio has started. Use their
  // existing position callbacks, once, and never arm this for autoplay or hold.
  void _confirmPlaybackAdvance(int source, double position) {
    final tap = _pendingPlayTap;
    if (tap == null || tap.source != source || position <= tap.position) return;
    _pendingPlayTap = null;
    _confirmTransportTap();
  }

  Future<void> _onTransportTap({String? webResumeId}) async {
    final w = _web;
    if (_useWeb && w == null) return;
    final tap = ++_transportTap;
    _pendingPlayTap = null;
    if (webResumeId == null && (w?.wantsPlay ?? _isPlaying)) {
      final source = w?.generation ?? _audioLoadToken;
      final wasPlaying = w?.playing ?? _globalPlayer.playing;
      final paused = w?.setPlaying(false) ?? _globalPlayer.pause();
      await paused;
      if (mounted && wasPlaying && tap == _transportTap &&
          source == (w?.generation ?? _audioLoadToken) &&
          !(w?.wantsPlay ?? _globalPlayer.playing)) {
        _confirmTransportTap();
      }
    } else if (w != null) {
      final alreadyPlaying = w.playing && w.track == 'pb' &&
          w.lesson?.lessonId == webResumeId;
      final pending = webResumeId == null
          ? w.setPlaying(true)
          : _openLessonFromLibrary(webResumeId, autoPlayIfPaused: true, resume: true);
      if (!alreadyPlaying) {
        _pendingPlayTap = (source: w.generation, position: w.position);
      }
      await pending;
    } else if (!_globalPlayer.playing) {
      if (!await _libraryReady() || !mounted || tap != _transportTap ||
          _globalPlayer.playing) {
        return;
      }
      if (_activeScreen == 'library' && _currentTrack == 'dg') {
        final record = _progressMap[_currentLesson!.lessonId];
        _currentTrack = _playerTab = 'pb';
        await _loadTrackAudio('pb', autoPlay: false,
            initialSeekSec: record?.pbPosSec ?? 0, initialSegIndex: record?.pbSegIdx ?? 0);
        if (!mounted || tap != _transportTap || _audioLoadFailed) return;
      }
      _pendingPlayTap = (
        source: _audioLoadToken,
        position: _globalPlayer.position.inMilliseconds / 1000,
      );
      // just_audio's play future ends on pause, completion or failure.
      await _safePlay();
      if (tap == _transportTap) _pendingPlayTap = null;
    }
  }

  // Loop 1: Single-sentence loop
  bool _singleSentenceLoop = false;
  // Course completion mode: false = Auto-Next Episode (default), true = Repeat Current Episode
  bool _repeatCurrentEpisode = false;
  bool _handlingCompletion = false;

  static const List<(double, String)> _speedOptions = [
    (0.8, '0.8x · Slow & Clear'),
    (0.9, '0.9x · Slightly Slower'),
    (1.0, '1.0x · Normal Speed (Default)'),
    (1.1, '1.1x · Brisk'),
    (1.25, '1.25x · Fast Review'),
  ];
  double _currentSpeed = 1.0;

  ContractPlayer? _web;
  static const _webProgressKey = 'ep_web_learning_v2';
  bool _webChromeHidden = false;
  Timer? _webIdleTimer;
  Timer? _webLoadingIndicatorTimer;
  bool _webShowAudioLoading = false;
  static const _webLoadingIndicatorDelay = Duration(milliseconds: 400);
  GlobalKey _webTranscriptKey = GlobalKey();
  String? _webEntryLessonId;
  double _webTextSize = 22;

  // Smart 5s Return Banner state
  bool _showReturnBanner = false;
  int _returnCountdown = 5;
  Timer? _returnCountdownTimer;
  bool _manualTranscriptScroll = false;
  int _scrollRevision = 0;
  int _lastDiskFlushMs = 0;

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  StreamSubscription<PlayerState>? _stateSub;

  int _tabIndexFor(String tabKey) {
    if (tabKey == 'pb') return 0;
    if (tabKey == 'dg') return 1;
    return 2;
  }

  int _filterIndexFor(String filterKey) {
    if (filterKey == 'all') return 0;
    if (filterKey == 'in_progress') return 1;
    return 2;
  }

  static const String _kThemePrefKey = 'user_theme_preference';
  AppThemePreference _themePreference = AppThemePreference.system;
  bool _systemIsDark =
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
  bool _isDarkTheme =
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
  Uri? _darkBrandArtUri;
  Uri? _lightBrandArtUri;

  // Theme Circular Reveal Animation State
  final GlobalKey _appRepaintKey = GlobalKey();
  final GlobalKey _libraryThemeSwitchKey = GlobalKey();
  late final AnimationController _themeRevealController;
  late final Animation<double> _themeRevealAnimation;
  ui.Image? _themeSnapshot;
  Offset _themeRevealCenter = Offset.zero;
  double _themeRevealMaxRadius = 1.0;
  bool _themeRevealIsForward = true;
  bool _isThemeRevealing = false;
  String? _pendingNativeThemePref;

  Future<ui.Image?> _captureThemeSnapshot(
    RenderRepaintBoundary boundary,
    double devicePixelRatio,
  ) async {
    // Cap snapshot pixelRatio to keep first-time GPU texture allocation fast on
    // cold start (especially 3x mobile screens and HarmonyOS/Web CanvasKit).
    final double targetRatio = math.min(
      devicePixelRatio,
      kIsWeb ? 1.5 : 2.0,
    ).clamp(1.0, 2.0);

    if (boundary.debugNeedsPaint) {
      await WidgetsBinding.instance.endOfFrame;
    }

    try {
      return await boundary.toImage(pixelRatio: targetRatio);
    } catch (e) {
      debugPrint('Theme reveal snapshot first attempt failed: $e');
    }

    // Retry once after next frame at 1.0x so cold-start first toggle never drops animation.
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
      return await boundary.toImage(pixelRatio: 1.0);
    } catch (e) {
      debugPrint('Theme reveal snapshot retry failed: $e');
      return null;
    }
  }

  void _syncNativeThemePreference(String prefName) {
    try {
      unawaited(_wakelockChannel.invokeMethod('syncThemeOverride', {
        'preference': prefName,
      }).catchError((_) {}));
    } catch (_) {}
  }

  // Hand-Drawn Splash Screen Animation State
  late final AnimationController _splashAnimationController;
  bool _isSplashActive = true;
  bool _deferPlayer = false;
  bool _splashHapticFired = false;
  late bool _shellMounted = !_isSplashActive;
  late final ValueNotifier<double> _splashRevealProgress =
      ValueNotifier<double>(_isSplashActive ? 0.0 : 1.0);
  bool _postSplashBootstrapStarted = false;
  bool _initialIndexReady = false;
  SharedPreferences? _deferredInitialPrefs;
  String? _deferredInitialLessonId;
  bool? _lastOverlayStyleDark;

  void _startSplashAnimation() {
    // Start on the frame immediately after frame 1 paints so OS LaunchScreen
    // handoff and shader warmup never swallow the opening strokes of the head.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_isSplashActive ||
          _splashAnimationController.isAnimating ||
          _splashAnimationController.value != 0.0) {
        return;
      }
      if (MediaQuery.disableAnimationsOf(context)) {
        _splashAnimationController.duration = const Duration(milliseconds: 120);
      }
      _splashAnimationController.forward();
    });
  }

  void _ensureShellMounted() {
    if (_shellMounted || !mounted) return;
    setState(() {
      _shellMounted = true;
    });
    if (_lessons.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _centerActiveLessonInLibrary(animate: false);
      });
    }
  }

  void _runPostSplashBootstrap() {
    if (_postSplashBootstrapStarted || _useWeb || !mounted) return;
    _postSplashBootstrapStarted = true;
    Future.microtask(() {
      if (!mounted || _useWeb) return;
      _ensureAudioServicesInitialized();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _useWeb) return;
        unawaited(_prepareBrandArtUris());
        if (_initialIndexReady) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_useWeb) _finishNativeInitialBootstrap();
          });
        }
      });
    });
  }

  void _finishNativeInitialBootstrap() {
    if (!mounted || _useWeb) return;
    if (_startingSync == null && _syncEngine == null) {
      _startingSync = _initSyncEngine(prefs: _deferredInitialPrefs);
    }
    final targetId = _deferredInitialLessonId;
    _deferredInitialLessonId = null;
    if (targetId != null && _currentLesson == null) {
      unawaited(() async {
        await _loadLesson(targetId);
        if (mounted && _activeScreen == 'library') {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _centerActiveLessonInLibrary(animate: false);
          });
        }
      }());
    }
  }

  AppPalette _paletteFor(BuildContext context) {
    return _isDarkTheme ? AppPalette.dark : AppPalette.paper;
  }

  Uri? get _currentBrandArtUri {
    return _isDarkTheme ? _darkBrandArtUri : _lightBrandArtUri;
  }

  void _applyConfirmedBrightness(bool isDark) {
    _systemIsDark = isDark;
    if (_themePreference != AppThemePreference.system) {
      // User manual override has precedence over system changes
      return;
    }
    if (_isDarkTheme == isDark) {
      _audioHandler.setDefaultArtUri(_currentBrandArtUri);
      return;
    }
    _isDarkTheme = isDark;
    _audioHandler.setDefaultArtUri(_currentBrandArtUri);
    if (mounted) {
      setState(() {});
    }
  }


  double _computeMaxRadius(Offset center, Size size) {
    final double dx = math.max(center.dx, size.width - center.dx);
    final double dy = math.max(center.dy, size.height - center.dy);
    return math.sqrt(dx * dx + dy * dy) + 2.0;
  }

  Future<void> _toggleThemeWithCircularReveal(BuildContext buttonContext) async {
    if (_isThemeRevealing) return;
    _isThemeRevealing = true;
    buttonHaptic();

    // Extract screen metrics and button coordinates BEFORE any async gaps
    final Size screenSize = MediaQuery.sizeOf(context);
    final double pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final RenderBox? box = buttonContext.findRenderObject() as RenderBox?;
    final Offset center = box != null
        ? box.localToGlobal(box.size.center(Offset.zero))
        : screenSize.center(Offset.zero);
    final double maxRadius = _computeMaxRadius(center, screenSize);

    final bool currentDark = _isDarkTheme;
    final bool nextDark = !currentDark;

    // Single tap always sets explicit manual preference:
    // If next is dark -> AppThemePreference.dark (Button label: Dark)
    // If next is light -> AppThemePreference.light (Button label: Light)
    final AppThemePreference nextPref =
        nextDark ? AppThemePreference.dark : AppThemePreference.light;

    // Forward vs Reverse animation physics:
    // When expanding to Dark -> Forward (0.0 -> 1.0, dark circle expands outward)
    // When retracting to Light -> Reverse (1.0 -> 0.0, dark circle shrinks back into switch)
    final bool isForward = nextDark;

    // Persist preference locally first; defer native window theme override until
    // AFTER the circular reveal completes so Android/iOS uiMode change never
    // interrupts or tears the cold-start reveal snapshot.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemePrefKey, nextPref.name);
    } catch (_) {}

    // Capture snapshot of current screen BEFORE mutating theme state
    final boundary = _appRepaintKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;

    if (boundary == null) {
      if (mounted) {
        setState(() {
          _themePreference = nextPref;
          _isDarkTheme = nextDark;
        });
      }
      _audioHandler.setDefaultArtUri(_currentBrandArtUri);
      _syncNativeThemePreference(nextPref.name);
      _isThemeRevealing = false;
      return;
    }

    final ui.Image? image = await _captureThemeSnapshot(boundary, pixelRatio);

    if (image == null || !mounted) {
      if (mounted) {
        setState(() {
          _themePreference = nextPref;
          _isDarkTheme = nextDark;
        });
      }
      _audioHandler.setDefaultArtUri(_currentBrandArtUri);
      _syncNativeThemePreference(nextPref.name);
      _isThemeRevealing = false;
      return;
    }

    _themeSnapshot?.dispose();
    _themeSnapshot = image;
    _themeRevealCenter = center;
    _themeRevealMaxRadius = maxRadius;
    _themeRevealIsForward = isForward;
    _pendingNativeThemePref = nextPref.name;
    _themePreference = nextPref;
    _isDarkTheme = nextDark;
    _audioHandler.setDefaultArtUri(_currentBrandArtUri);

    // Prime controller to the exact starting value BEFORE setState so frame 0
    // of the new theme is 100% masked by the old snapshot (fixes cold-start
    // dark->light first toggle flashing straight to light with radius 0).
    _themeRevealController.stop();
    _themeRevealController.value = isForward ? 0.0 : 1.0;

    setState(() {});

    if (isForward) {
      unawaited(_themeRevealController.forward(from: 0.0));
    } else {
      unawaited(_themeRevealController.reverse(from: 1.0));
    }
  }

  Future<void> _resetThemeToSystem(BuildContext buttonContext) async {
    if (_isThemeRevealing) return;
    buttonHaptic();
    if (_themePreference == AppThemePreference.system) return;

    // Extract screen metrics and button coordinates BEFORE any async gaps
    final Size screenSize = MediaQuery.sizeOf(context);
    final double pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final RenderBox? box = buttonContext.findRenderObject() as RenderBox?;
    final Offset center = box != null
        ? box.localToGlobal(box.size.center(Offset.zero))
        : screenSize.center(Offset.zero);
    final double maxRadius = _computeMaxRadius(center, screenSize);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kThemePrefKey, 'system');
    } catch (_) {}

    final bool targetDark = _systemIsDark;
    if (_isDarkTheme == targetDark) {
      if (mounted) {
        setState(() {
          _themePreference = AppThemePreference.system;
        });
      }
      _syncNativeThemePreference('system');
      return;
    }

    final boundary = _appRepaintKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null) {
      if (mounted) {
        setState(() {
          _themePreference = AppThemePreference.system;
          _isDarkTheme = targetDark;
        });
      }
      _audioHandler.setDefaultArtUri(_currentBrandArtUri);
      _syncNativeThemePreference('system');
      return;
    }

    final ui.Image? image = await _captureThemeSnapshot(boundary, pixelRatio);

    if (image == null || !mounted) {
      if (mounted) {
        setState(() {
          _themePreference = AppThemePreference.system;
          _isDarkTheme = targetDark;
        });
      }
      _audioHandler.setDefaultArtUri(_currentBrandArtUri);
      _syncNativeThemePreference('system');
      return;
    }

    final bool isForward = targetDark;

    _isThemeRevealing = true;
    _themeSnapshot?.dispose();
    _themeSnapshot = image;
    _themeRevealCenter = center;
    _themeRevealMaxRadius = maxRadius;
    _themeRevealIsForward = isForward;
    _pendingNativeThemePref = 'system';
    _themePreference = AppThemePreference.system;
    _isDarkTheme = targetDark;
    _audioHandler.setDefaultArtUri(_currentBrandArtUri);

    _themeRevealController.stop();
    _themeRevealController.value = isForward ? 0.0 : 1.0;

    setState(() {});
    if (isForward) {
      unawaited(_themeRevealController.forward(from: 0.0));
    } else {
      unawaited(_themeRevealController.reverse(from: 1.0));
    }
  }

  Widget _buildThemeToggleButton(AppPalette p) {
    final String label;
    if (_themePreference == AppThemePreference.system) {
      label = 'Auto';
    } else if (_isDarkTheme) {
      label = 'Dark';
    } else {
      label = 'Light';
    }

    final button = Builder(
      builder: (btnContext) {
        return _M3TactileScale(
          pressedScale: 0.93,
          hapticOnTap: false, // The theme handler checks for an ongoing reveal.
          onTap: () => _toggleThemeWithCircularReveal(btnContext),
          onLongPress: () => _resetThemeToSystem(btnContext),
          child: Container(
            key: _libraryThemeSwitchKey,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: p.surfaceInset,
              borderRadius: BorderRadius.circular(9999),
              border: Border.all(
                color: _themePreference == AppThemePreference.system
                    ? p.border
                    : p.accent.withValues(alpha: 0.45),
                width: 1.0,
              ),
            ),
            child: OpticalCapsuleContent(
              height: 28,
              fontSize: 11.5,
              leading: AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                transitionBuilder: (child, anim) {
                  return ScaleTransition(
                    scale: anim,
                    child: RotationTransition(
                      turns: anim.drive(
                        Tween<double>(
                          begin: _isDarkTheme ? -0.2 : 0.2,
                          end: 0.0,
                        ),
                      ),
                      child: child,
                    ),
                  );
                },
                child: Icon(
                  _isDarkTheme
                      ? Icons.nightlight_round
                      : Icons.wb_sunny_rounded,
                  key: ValueKey('theme_icon_$_isDarkTheme'),
                  size: 13.5,
                  color: p.accent,
                ),
              ),
              leadingKind: OpticalCapsuleAdornment.icon,
              leadingSize: 13.5,
              label: OpticalCapsuleLabel(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: _themePreference == AppThemePreference.system
                      ? FontWeight.w600
                      : FontWeight.w700,
                  color: _themePreference == AppThemePreference.system
                      ? p.textPassed
                      : p.textPrimary,
                ),
              ),
            ),
          ),
        );
      },
    );
    return _useWeb
        ? ExcludeSemantics(excluding: _activeScreen != 'library',
            child: Semantics(button: true, label: 'Change appearance',
              hint: 'Current appearance: $label. Long press to follow system.',
              onTap: () => _toggleThemeWithCircularReveal(_libraryThemeSwitchKey.currentContext ?? context),
              onLongPress: () => _resetThemeToSystem(_libraryThemeSwitchKey.currentContext ?? context),
              excludeSemantics: true, child: button))
        : button;
  }

  Future<void> _syncSystemAppearanceFromPlatform() async {
    if (playback_platform.isIOS) {
      try {
        final confirmedDark =
            await _wakelockChannel.invokeMethod<bool>('getSystemIsDark');
        if (confirmedDark != null) {
          _applyConfirmedBrightness(confirmedDark);
        }
      } catch (_) {}
    } else {
      final isDark =
          WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark;
      _applyConfirmedBrightness(isDark);
    }
  }

  Future<void> _prepareBrandArtUris() async {
    try {
      final artwork = await playback_platform.prepareBrandArtwork();
      _darkBrandArtUri = artwork.$1;
      _lightBrandArtUri = artwork.$2;
      if (playback_platform.isIOS) {
        try {
          final confirmedDark = await _wakelockChannel.invokeMethod<bool>(
            'configureBrandArtwork',
            {
              'darkPath': artwork.$1.toFilePath(),
              'lightPath': artwork.$2.toFilePath(),
            },
          );
          if (confirmedDark != null) {
            _systemIsDark = confirmedDark;
            if (_themePreference == AppThemePreference.system) {
              _isDarkTheme = confirmedDark;
            }
          }
        } catch (_) {}
      } else {
        _systemIsDark =
            WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                Brightness.dark;
        if (_themePreference == AppThemePreference.system) {
          _isDarkTheme = _systemIsDark;
        }
      }
      _audioHandler.setDefaultArtUri(_currentBrandArtUri);
    } catch (e) {
      debugPrint('Brand art init warning: $e');
    }
  }

  SystemUiOverlayStyle _systemOverlayFor(AppPalette p) {
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: p.isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: p.isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness:
          p.isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
      systemStatusBarContrastEnforced: false,
    );
  }

  /// Keeps the screen awake (`FLAG_KEEP_SCREEN_ON`) strictly while audio is playing
  /// AND the app is in the foreground (`AppLifecycleState.resumed`).
  /// Releases the flag immediately when paused, stopped, or moved to the background.
  void _syncKeepScreenOn({bool force = false}) {
    if (_useWeb) return;
    final bool shouldKeepOn =
        _isPlaying && _appLifecycleState == AppLifecycleState.resumed;
    if (!force && shouldKeepOn == _lastKeepScreenOnApplied) return;
    _lastKeepScreenOnApplied = shouldKeepOn;
    unawaited(
      _wakelockChannel.invokeMethod<void>(
        'setKeepScreenOn',
        {'enable': shouldKeepOn},
      ).catchError((_) {}),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final prevState = _appLifecycleState;
    _appLifecycleState = state;
    _syncKeepScreenOn(force: state == AppLifecycleState.resumed);
    if (_useWeb && state != AppLifecycleState.resumed) unawaited(_web?.checkpoint());
    if (state != AppLifecycleState.resumed) {
      ++_transportTap;
      _pendingPlayTap = null;
      // Only flush & pause realtime once when leaving resumed state (avoids 3x duplicate flush on inactive->hidden->paused).
      if (prevState == AppLifecycleState.resumed) {
        if (!_useWeb && _resume.hasLocalChange) {
          unawaited(_saveProgressSnapshot(forceDiskFlush: true));
        }
        _syncEngine?.stopRealtime();
        _syncEngine?.stopPairingPoll();
        unawaited(_flushPendingSync());
      }
    } else {
      unawaited(_syncSystemAppearanceFromPlatform());
      _syncEngine?.startRealtime();
      _syncEngine?.startPairingPoll();
      unawaited(_syncEngine?.pullIfDue().catchError((_) {}));
    }
  }

  @override
  void didChangePlatformBrightness() {
    // On iOS, entering background triggers UIKit's automatic dual-appearance
    // (Light + Dark) App Switcher snapshot generator, which temporarily flips
    // FlutterViewController's traitCollection and leaves platformBrightness inverted!
    // Never trust raw platformBrightness on iOS when not resumed; rely on native
    // UIScreen.main.traitCollection verification via AppDelegate.swift.
    if (playback_platform.isIOS) {
      if (_appLifecycleState == AppLifecycleState.resumed) {
        unawaited(_syncSystemAppearanceFromPlatform());
      }
      return;
    }
    if (_appLifecycleState != AppLifecycleState.resumed) return;
    final isDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    _applyConfirmedBrightness(isDark);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (kIsWeb) {
      // Warm up bundled CJK fallback font immediately so sync modal renders without tofu/stagger.
      TextPainter(
        text: const TextSpan(
          text: '多',
          style: TextStyle(fontFamily: 'EpCjkFallback'),
        ),
        textDirection: TextDirection.ltr,
      ).layout();
    }
    _appLifecycleState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    _systemIsDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    _themePreference = widget.initialPreference;
    if (_themePreference == AppThemePreference.dark) {
      _isDarkTheme = true;
    } else if (_themePreference == AppThemePreference.light) {
      _isDarkTheme = false;
    } else {
      _isDarkTheme = _systemIsDark;
    }

    _themeRevealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 440),
      value: _isDarkTheme ? 1.0 : 0.0,
    );
    _themeRevealAnimation = CurvedAnimation(
      parent: _themeRevealController,
      curve: Curves.easeInOutCubic,
      reverseCurve: Curves.easeInOutCubic,
    );
    _themeRevealController.addStatusListener((status) {
      if (!_isThemeRevealing) return;
      final bool finished = _themeRevealIsForward
          ? status == AnimationStatus.completed
          : status == AnimationStatus.dismissed;
      if (finished) {
        _themeSnapshot?.dispose();
        _themeSnapshot = null;
        _isThemeRevealing = false;
        final pendingPref = _pendingNativeThemePref;
        _pendingNativeThemePref = null;
        if (pendingPref != null) {
          _syncNativeThemePreference(pendingPref);
        }
        if (mounted) {
          setState(() {});
        }
      }
    });

    // Only transfer the splash when this document has started the same
    // animation. An old or blocked HTML entry keeps the Flutter fallback.
    if (widget.launchData != null && launch.claimSplash(_isDarkTheme)) {
      _isSplashActive = false;
      _deferPlayer = true;
    }
    _splashAnimationController = AnimationController(
      vsync: this,
      // Library input stays locked through the reveal. Keep the same stroke,
      // bloom and zoom sequence, with a shorter timeline on standalone Web.
      duration: kIsWeb && !isHarmonyHost
          ? const Duration(milliseconds: 800)
          : const Duration(milliseconds: 1800),
    );
    _splashAnimationController.addListener(() {
      final double v = _splashAnimationController.value;
      if (!_shellMounted && v >= 0.30) {
        // Mount and pre-rasterize the Course Library underneath the opaque splash
        // ~900ms before zoom-out so v=0.80 starts with zero first-paint stall.
        _ensureShellMounted();
      }
      if (v >= 0.80) {
        final double zT = ((v - 0.80) / 0.20).clamp(0.0, 1.0);
        _splashRevealProgress.value = Curves.easeOutQuad.transform(zT);
      }
      if (v >= 0.78 && !_splashHapticFired) {
        _splashHapticFired = true;
        HapticFeedback.lightImpact();
      }
    });
    _splashAnimationController.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _splashRevealProgress.value = 1.0;
        if (mounted && _isSplashActive) {
          setState(() {
            _shellMounted = true;
            _isSplashActive = false;
          });
        }
        _runPostSplashBootstrap();
      }
    });
    _startSplashAnimation();

    _wakelockChannel.setMethodCallHandler((call) async {
      if (call.method == 'onSystemAppearanceChanged') {
        final args = call.arguments;
        if (args is Map) {
          final isDark = args['isDark'];
          if (isDark is bool) {
            _applyConfirmedBrightness(isDark);
          }
        }
      }
    });
    _screenTransitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      value: 0.0,
    );
    if (!_useWeb) {
      _audioHandler.onPlay = _systemPlay;
      _audioHandler.onPause = _systemPause;
      _audioHandler.onSeek = _seekFromUser;
      _audioHandler.onSkipToPreviousSentence = _prevSentence;
      _audioHandler.onSkipToNextSentence = _nextSentence;
    }
    _itemPositionsListener.itemPositions
        .addListener(_onTranscriptPositionsChanged);
    _setupAudioListeners();
    _loadInitialData();
  }

  bool get _useWeb => (kIsWeb && !isHarmonyHost) || widget.webPlayer != null;

  void _resetTranscriptScrollController() {
    _scrubPreview = null;
    _scrollRevision++;
    _manualTranscriptScroll = false;
    _returnCountdownTimer?.cancel();
    _showReturnBanner = false;
    _itemPositionsListener.itemPositions
        .removeListener(_onTranscriptPositionsChanged);
    _itemScrollController = ItemScrollController();
    _itemPositionsListener = ItemPositionsListener.create();
    _itemPositionsListener.itemPositions
        .addListener(_onTranscriptPositionsChanged);
  }
  int? _webReadIndex;
  double _webReadAlignment = 0, _webLastWidth = 0, _webLastFont = 0, _webLastHeight = 0;
  bool _webMoreOpen = false;
  ModalRoute<void>? _webMoreRoute;
  bool _webWide = true;
  bool _webRestoringAnchor = false;

  void _onSyncStateChanged() {
    if (!mounted) return;
    // The progress bridges already publish changes to the actual lessons.
    // Device-list responses and sync status only affect the library pill.
    final engine = _syncEngine!;
    _pillSyncStatus.value = engine.hasLinkedPeers || engine.status == SyncStatus.revoked
        ? engine.status
        : SyncStatus.unlinked;
  }

  SyncCommitTrigger _mapSyncTrigger(String trigger) {
    switch (trigger) {
      case 'pause':
        return SyncCommitTrigger.pause;
      case 'seek':
        return SyncCommitTrigger.userSeek;
      case 'complete':
        return SyncCommitTrigger.completion;
      case 'switch':
        return SyncCommitTrigger.lessonSwitch;
      case 'background':
        return SyncCommitTrigger.appBackground;
      default:
        return SyncCommitTrigger.periodic;
    }
  }

  SyncProgressBridge _buildNativeSyncBridge() {
    return NativeProgressSyncBridge(
      onExportSnapshot: (nowMs) {
        final out = <String, SyncLessonDelta>{};
        _progressMap.forEach((lessonId, r) {
          if (!isValidCanonicalLessonId(lessonId)) return;
          final pb = (r.pbPosSec > 0 || r.isCompleted || r.pbSegIdx > 0)
              ? SyncTrackPoint(
                  positionMs: (r.pbPosSec * 1000).round().clamp(0, 7200000),
                  segmentIndex: r.pbSegIdx,
                  durationMs: r.pbDurSec > 0
                      ? (r.pbDurSec * 1000).round().clamp(0, 7200000)
                      : null,
                  updatedAtMs: r.updatedAtMs > 0 ? r.updatedAtMs : nowMs,
                )
              : null;
          final dg = (r.dgPosSec > 0 || r.dgSegIdx > 0)
              ? SyncTrackPoint(
                  positionMs: (r.dgPosSec * 1000).round().clamp(0, 7200000),
                  segmentIndex: r.dgSegIdx,
                  durationMs: r.dgDurSec > 0
                      ? (r.dgDurSec * 1000).round().clamp(0, 7200000)
                      : null,
                  updatedAtMs: r.updatedAtMs > 0 ? r.updatedAtMs : nowMs,
                )
              : null;
          if (!r.isCompleted && pb == null && dg == null) return;
          out[lessonId] = SyncLessonDelta(
            lessonId: lessonId,
            lessonCompleted: r.isCompleted,
            completedAtMs: r.isCompleted
                ? (r.updatedAtMs > 0 ? r.updatedAtMs : nowMs)
                : 0,
            pb: pb,
            dg: dg,
          );
        });
        return out;
      },
      onExportLastOpened: () => _lastOpenedLessonId,
      onCurrentActivePlayback: () {
        final lesson = _currentLesson;
        if (lesson == null) return null;
        if (!_isPlaying && _activeScreen != 'player') return null;
        return ActivePlaybackGuard(
          lessonId: lesson.lessonId,
          track: _currentTrack,
          isActive: true,
        );
      },
      onApplyRemote: (lessons, lastOpened) async {
        if (!mounted) return;
        final idle = _activeScreen == 'library' && !_isPlaying &&
            !_globalPlayer.playing && !_userSeeking;
        var changed = false;
        for (final item in lessons) {
          if (!isValidCanonicalLessonId(item.lessonId)) continue;
          final current = item.lessonId == _currentLesson?.lessonId;
          final previous = _progressMap[item.lessonId] ?? const LessonProgressRecord();
          final record = mergeRemoteLesson(previous, item,
            pbDuration: current && _currentTrack == 'pb' && !_isAudioLoading &&
                _durationSec > 1 ? _durationSec : null,
          );
          _progressMap[item.lessonId] = record;
          // Never discard a checkpoint just because this screen protects its
          // playhead. The cursor can advance once the record is on disk.
          if (current) {
            final point = _currentTrack == 'pb' ? item.pb : item.dg;
            if (point != null) _resume.acceptRemote(point.positionMs);
          }
          changed = true;
        }

        final previousCard = _libraryLessonId;
        if (idle && lastOpened != null &&
            _lessons.any((l) => l.lessonId == lastOpened.lessonId)) {
          // A remote first lesson is meaningful even if already preloaded.
          _lastOpenedLessonId = lastOpened.lessonId;
          changed = true;
        }
        if (!changed) return;
        final persisted = _flushProgressToPrefs(strict: true);
        setState(() {});
        if (previousCard != _libraryLessonId) {
          unawaited(_loadLesson(_libraryLessonId));
        } else if (idle) {
          unawaited(_alignLibrary());
        }
        await persisted;
      },
    );
  }

  Future<void> _initSyncEngine({
    ContractPlayer? webPlayer,
    SharedPreferences? prefs,
    bool allowSharedPreferences = true,
  }) async {
    if (_syncEngine != null) return;
    final supplied = widget.syncEngine;
    if (supplied != null) {
      _syncEngine = supplied;
      _ownsSyncEngine = false;
    } else {
      final baseUrl = resolveDefaultSyncBaseUrl();
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      final shortestSide = (view != null && view.devicePixelRatio > 0)
          ? (view.physicalSize / view.devicePixelRatio).shortestSide
          : 0.0;
      final platform = detectSyncPlatform(shortestSide: shortestSide);
      final bridge = webPlayer != null
          ? WebContractSyncBridge(
              webPlayer,
              isViewingPlayer: () => _activeScreen == 'player',
            )
          : _buildNativeSyncBridge();
      final SyncKeyValueStore kvStore = prefs != null
          ? SharedPreferencesSyncKeyValueStore(prefs: prefs)
          : (allowSharedPreferences
              ? SharedPreferencesSyncKeyValueStore()
              : InMemorySyncKeyValueStore());
      _syncEngine = SyncEngine(
        apiClient: HttpSyncApiClient(baseUrl: baseUrl),
        kvStore: kvStore,
        bridge: bridge,
        baseUrl: baseUrl,
        platform: platform,
        defaultDeviceName: await resolveSyncDeviceName(platform),
      );
      _ownsSyncEngine = true;
    }

    final engine = _syncEngine!;
    engine.addListener(_onSyncStateChanged);

    if (webPlayer != null) {
      webPlayer.onSyncCommit =
          (lessonId, track, posSec, durSec, completed, trigger) {
        engine.recordLocalCommit(
          lessonId: lessonId,
          track: track,
          positionMs: (posSec * 1000).round().clamp(0, 7200000),
          durationMs: durSec > 0
              ? (durSec * 1000).round().clamp(0, 7200000)
              : null,
          lessonCompleted: completed,
          trigger: _mapSyncTrigger(trigger),
        );
      };
      webPlayer.onSyncLastOpened = engine.recordLocalLastOpened;
    }

    if (!engine.isInitialized) {
      try {
        await engine.initialize();
      } catch (_) {}
    }
    _onSyncStateChanged();
    if (engine.isLinked && engine.isConfigured) {
      if (engine.platform == 'harmonyos' && engine.hasLinkedPeers) {
        unawaited(_prepareFirstSyncLayout(engine));
      }
      engine.startRealtime();
      unawaited(engine.refreshModelIfNeeded().catchError((Object error) {
        debugPrint('Initial device refresh failed (${error.runtimeType}).');
      }));
      unawaited(engine.pullIfDue().catchError((_) {}));
    }
  }

  Future<void> _prepareFirstSyncLayout(SyncEngine engine) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _syncModalOpening || _activeScreen != 'library' ||
        _isPlaying || _appLifecycleState != AppLifecycleState.resumed) {
      return;
    }
    prepareLinkedSheetLayout(
      context: context,
      engine: engine,
      tokens: _syncTokensFor(_paletteFor(context)),
      completedCount: _progressMap.values.where((r) => r.isCompleted).length,
      totalCount: _lessons.length,
    );
  }

  SyncPaletteTokens _syncTokensFor(AppPalette p) => SyncPaletteTokens.fromColors(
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
        accentText: p.accentText,
        accentFg: p.accentFg,
        accentSoft: p.accentSoft,
      );

  Future<String?> _scanQrWithSystemPermission(BuildContext dialogCtx) async {
    final res = await invokePlatformQrScanner();
    if (!dialogCtx.mounted) return null;
    return switch (res.status) {
      QrScanStatus.success => res.payload?.trim(),
      QrScanStatus.cancelled => null,
      QrScanStatus.timedOut => throw const SyncQrScanException('Scan timed out'),
      QrScanStatus.permissionDenied =>
        throw const SyncQrScanException('Camera access denied'),
      QrScanStatus.unavailable || QrScanStatus.error =>
        throw const SyncQrScanException('Camera unavailable'),
    };
  }

  Future<void> _openSyncModal(AppPalette p) async {
    if(_syncModalOpening)return;
    _syncModalOpening=true;
    try{
      if(_syncEngine==null)await _initSyncEngine(webPlayer:_web);
      if(!mounted||_syncEngine==null)return;
      int completedCount() => _progressMap.values.where((r) => r.isCompleted).length;
      final totalCount=_lessons.length;
      var canScan = false;
      if (!syncIsWeb && _syncEngine!.platform != 'web') {
        try {
          canScan = widget.qrScanner != null || await detectSyncQrCapability();
        } on PlatformException catch (error) {
          // Camera discovery is optional. Keep manual pairing available and
          // report the bridge error without logging any QR contents.
          debugPrint('QR camera capability check failed (${error.code})');
        }
      }
      if(!mounted)return;
      notifyHarmonySyncModalVisible(true);
      await showProgressSyncModal(context:context,engine:_syncEngine!,tokens:_syncTokensFor(p),
        completedCount:completedCount,totalCount:totalCount,
          onScanQr: canScan ? (widget.qrScanner ?? _scanQrWithSystemPermission) : null);
    }finally{
      notifyHarmonySyncModalVisible(false);
      _syncModalOpening=false;
      if(mounted)WidgetsBinding.instance.addPostFrameCallback((_){if(mounted&&!_syncModalOpening)_syncProgressPillKey.currentState?.restoreFocus();});
    }
  }

  Future<void> _initWebPlayer() async {
    final supplied = widget.webPlayer;
    SharedPreferences? storage;
    if (supplied != null) {
      _web = supplied;
    } else {
      final data = widget.launchData;
      if (data != null) {
        storage = data.prefs;
      } else {
        try { storage = await SharedPreferences.getInstance(); } catch (_) {}
      }
      final prefs = storage;
      final raw = data?.index ?? await rootBundle.loadString('assets/lessons_safe/index.json');
      if (!mounted) return;
      _web = ContractPlayer(
        audioFactory: WebContractAudio.new,
        beforeFirstEntryPlay: beforeFirstWebEntryPlay,
        readLesson: (id) async => LessonDetail.fromJson(jsonDecode(
          await rootBundle.loadString('assets/lessons_safe/lesson_$id.json')) as Map<String, dynamic>),
        write: (snapshot) async {
          if (prefs == null || !await prefs.setString(_webProgressKey, snapshot)) throw StateError('Storage unavailable');
        },
      )..lessons = (jsonDecode(raw) as List).map((e) => LessonSummary.fromJson(e as Map<String, dynamic>)).toList();
      try { _web!.restore(prefs?.getString(_webProgressKey)); } catch (_) { /* Invalid container type: start a fresh Web schema. */ }
    }
    if (!mounted) return;
    final w = _web!;
    w.addListener(_syncWebPlayer);
    _lessons = w.lessons;
    _syncWebPlayer();
    unawaited(_initSyncEngine(
      webPlayer: w,
      prefs: storage,
      allowSharedPreferences: supplied == null,
    ));
    // Cold start shows the original library, never requests audio playback.
    // Loading a resume target supplies its PB card without deleting legacy data.
    final id = w.lessons.any((l) => l.lessonId == w.lastOpened) ? w.lastOpened : w.lessons.firstOrNull?.lessonId;
    // HTML splash mounts the library immediately, bypassing the normal
    // _ensureShellMounted callback. Restore the row before revealing it.
    if (_deferPlayer && id != null && id == w.lastOpened) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _centerActiveLessonInLibrary(animate: false);
      });
    }
    if (id != null && w.lesson == null) await w.open(id, EntryIntent.preload, updateAnchor: w.lastOpened != null);
  }

  void _syncWebPlayer() {
    final w = _web;
    if (!mounted || w == null) return;
    // A failed storage write has no initiating button. Notify once per
    // failure, even when playback continues to send position updates.
    if (_progressSaved != w.saved) {
      _progressSaved = w.saved;
      if (w.saved) {
        _playbackNotice.clear();
      } else {
        // The first snapshot can arrive during initState, before Overlay
        // and ModalRoute lookups are allowed.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _progressSaved) return;
          _playbackNotice.show(context,
              'Progress is not saved. It remains available in this session.',
              dark: _isDarkTheme);
        });
      }
    }
    if (w.playing && w.position.isFinite) _audioPulse.value = (w.position * 3).floor();
    final startedPlaying = !_isPlaying && w.playing;
    if (_pendingPlayTap != null) {
      if (_pendingPlayTap!.source != w.generation || !w.wantsPlay ||
          w.error != null || w.waitingGesture) {
        _pendingPlayTap = null;
      } else if (w.playing && !w.loading) {
        if (startedPlaying || !w.advancedSinceSeek) {
          _pendingPlayTap = (source: w.generation, position: w.position);
        } else {
          _confirmPlaybackAdvance(w.generation, w.position);
        }
      }
    }
    if (!w.playing || !w.wantsPlay || w.loading || w.error != null || w.waitingGesture) {
      _webIdleTimer?.cancel();
      _setWebChromeHidden(false);
    }
    if (w.loading) {
      // One continuous pending operation across resize/rapid track changes.
      // Fast loads never flash; tapping Play/Pause still updates the latest intent.
      if (!_webShowAudioLoading && _webLoadingIndicatorTimer == null) {
        _webLoadingIndicatorTimer = Timer(_webLoadingIndicatorDelay, () {
          _webLoadingIndicatorTimer = null;
          if (mounted && (_web?.loading ?? false)) {
            setState(() => _webShowAudioLoading = true);
          }
        });
      }
    } else {
      _webLoadingIndicatorTimer?.cancel();
      _webLoadingIndicatorTimer = null;
    }
    final identityChanged = _currentLesson?.lessonId != w.lesson?.lessonId || _currentTrack != w.track;
    final changedSentence = _activeSegIndex != w.activeIndex;
    // Replaying a completed course may load a new detail with the same ID.
    // Do not release the old cue on the initial loading notification.
    final entering = _webEntryLessonId != null;
    if (identityChanged ||
        (w.lesson?.lessonId == _webEntryLessonId && w.track == 'pb' && w.tab == 'pb' &&
            (!identical(_currentLesson, w.lesson) || (!w.loading && w.error == null)))) {
      _webEntryLessonId = null;
    }
    if (identityChanged || (_playerTab == 'vocab' && w.tab != 'vocab')) {
      // Outgoing transcripts remain mounted for the original page-slide animation.
      // Give a new media identity its own list controller, never a resized window.
      _resetTranscriptScrollController();
    }
    if (identityChanged) {
      _vocabHighlightRegex = w.lesson == null ? null : _compileVocabRegex(w.lesson!.vocabulary);
      _collapsedStageBoxIds.clear();
      _expandedVocabWords.clear();
      _showReturnBanner = false;
      _webReadIndex = null;
    }
    setState(() {
      // Mount the offstage player once its first media source is ready,
      // or on immediate entry. Never tear it down on later track changes.
      if (w.lesson != null && !w.loading) _deferPlayer = false;
      _lessons = w.lessons;
      _currentLesson = w.lesson;
      _lastOpenedLessonId = w.lastOpened;
      _currentTrack = w.track;
      _playerTab = w.tab;
      if (w.loading || w.error != null) _scrubPreview = null;
      _currentPositionSec = w.position;
      _durationSec = w.duration > 0 ? w.duration : 1;
      _activeSegIndex = w.activeIndex;
      _isPlaying = w.playing;
      _isAudioLoading = w.loading;
      if (!w.loading) _webShowAudioLoading = false;
      _singleSentenceLoop = w.sentenceLoop;
      _repeatCurrentEpisode = w.trackLoop;
      _currentSpeed = w.rate;
      _progressMap = w.records.map((id, r) {
        final pb = r.tracks['pb']!, dg = r.tracks['dg']!;
        return MapEntry(id, LessonProgressRecord(
          isCompleted: r.completed,
          hasStarted: pb.position > 0 || dg.position > 0 || w.lastOpened == id,
          progressPct: pb.duration > 0 ? (pb.position / pb.duration * 100).floor().clamp(0,100) : 0,
          pbPosSec: pb.position, pbDurSec: pb.duration,
          dgPosSec: dg.position, dgDurSec: dg.duration,
        ));
      });
    });
    if (startedPlaying) _webTouch();
    // The new list already mounts at initialScrollIndex. Only follow
    // subsequent changes within the same track.
    if (!entering && !identityChanged && changedSentence && !_webRestoringAnchor) {
      _followPlayback();
    }
  }

  void _setWebChromeHidden(bool value) {
    if (_webChromeHidden == value) return;
    _captureWebReadAnchor();
    setState(() => _webChromeHidden = value);
  }

  void _webTouch({bool reveal = true}) {
    if (reveal && _webChromeHidden) _setWebChromeHidden(false);
    _webIdleTimer?.cancel();
    if (!_webCanHide) return;
    _webIdleTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _webCanHide) {
        _setWebChromeHidden(true);
      }
    });
  }

  bool get _webCanHide => !_isDraggingSlider && !_webWide && _activeScreen == 'player' &&
    (_web?.immersive ?? false) && (_web?.playing ?? false) &&
    (_web?.wantsPlay ?? false) && !(_web?.loading ?? true) &&
    _web?.error == null && !(_web?.waitingGesture ?? true) && !_webMoreOpen;

  void _captureWebReadAnchor() {
    if (!_showReturnBanner || _webRestoringAnchor) return;
    final visible = _itemPositionsListener.itemPositions.value
      .where((x) => x.itemTrailingEdge > 0 && x.itemLeadingEdge < 1 && x.itemTrailingEdge > x.itemLeadingEdge).toList()
      ..sort((a,b) => a.itemLeadingEdge.compareTo(b.itemLeadingEdge));
    if (visible.isNotEmpty) {
      _webReadIndex = visible.first.index;
      _webReadAlignment = visible.first.itemLeadingEdge;
    }
  }

  Widget _webButton(String label, IconData icon, AppPalette p, VoidCallback? action, {bool active = false, bool insideScrollable = false}) {
    final glyph = Icon(icon, color: active ? p.accent : p.textPrimary, size: 24);
    void activate() {
      _webTouch();
      action?.call();
    }

    Widget button(VoidCallback onTap, Widget child) => _M3TactileScale(
      onTap: onTap,
      pressedScale: .93,
      feedback: insideScrollable ? _TactileFeedback.onConfirmedTap : _TactileFeedback.onPress,
      child: Container(
        width: 48, height: 48, alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? p.accentSoft : p.surface2,
          borderRadius: BorderRadius.circular(9999),
          border: Border.all(color: p.border),
        ),
        child: child,
      ),
    );

    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      decoration: BoxDecoration(color: p.deckBg, border: Border.all(color: p.border), borderRadius: BorderRadius.circular(8)),
      textStyle: TextStyle(color: p.textPrimary, fontSize: 12),
      child: Semantics(
        button: true,
        label: label,
        enabled: action != null,
        child: Opacity(
          opacity: action == null ? .35 : 1,
          child: IgnorePointer(
            ignoring: action == null,
            child: icon == Icons.more_horiz_rounded
                ? button(activate, glyph)
                : EpTransportNudge(icon: glyph, onTap: activate, builder: button),
          ),
        ),
      ),
    );
  }

  Widget _webHero(AppPalette p) {
    final w = _web;
    if (w != null && (w.error != null || w.waitingGesture)) {
      final failed = w.error != null;
      final label = failed ? 'Audio failed · Retry' : 'Tap to play';
      return SizedBox.expand(
        key: const ValueKey('web_audio_hero'),
        child: FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: failed ? p.surfaceInset : p.accent,
            foregroundColor: failed ? p.textPrimary : p.accentFg,
            side: failed ? BorderSide(color: p.border) : null,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () {
            _webTouch(reveal: false);
            unawaited(failed ? w.retry() : _onTransportTap());
          },
          child: Semantics(
            liveRegion: true,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, semanticsLabel: w.error ?? 'Tap Play to start audio.',
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      );
    }
    final requested = w?.wantsPlay ?? false;
    final action = w?.ended == true ? 'Replay' : requested ? 'Pause' : 'Play';
    return Semantics(key: const ValueKey('web_audio_hero'), button: true, excludeSemantics: true,
      label: _webShowAudioLoading ? '$action · Loading audio' : action,
      child: Listener(onPointerDown: (_) => _webTouch(reveal: false),
        child: _HoldToReplayHeroButton(
        palette: p, isPlaying: requested, isEnded: w?.ended ?? false,
        isLoading: _webShowAudioLoading, fitHoldContent: true,
        onTap: () { _webTouch(reveal: false); unawaited(_onTransportTap()); },
        onConfirmReplay: () => _restartCurrentTrackFromBeginning(),
      )));
  }

  Widget _webScrubber(AppPalette p) {
    final w = _web;
    final enabled = w != null && !w.loading && w.error == null;
    return Semantics(label: 'Playback position', child: SliderTheme(
      data: SliderTheme.of(context).copyWith(trackHeight: 7,
        activeTrackColor: p.accent, inactiveTrackColor: p.surface2, thumbColor: p.accent,
        overlayColor: p.accentSoft, disabledActiveTrackColor: p.accent.withValues(alpha: .35),
        disabledInactiveTrackColor: p.surface2, disabledThumbColor: p.textPassed,
        thumbShape: _MetrolistVerticalThumbShape(width: 4, height: 18, borderColor: p.bottomBg),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 10)),
      child: Listener(
        onPointerCancel: _cancelScrub,
        child: Slider(
          value: (_displayPosition / _durationSec).clamp(0, 1),
          onChangeStart: enabled ? _beginScrub : null,
          onChanged: enabled ? _previewScrub : null,
          onChangeEnd: enabled ? _finishScrub : null,
        ),
      )));
  }

  Widget _webTime(AppPalette p) => Text('${_formatTime(_displayPosition)} / ${_formatTime(_durationSec)}',
    style: TextStyle(color: p.textPassed, fontSize: 11, fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()]));

  static const _webBasePadding = EdgeInsets.fromLTRB(32, 24, 32, 80);
  EdgeInsets _webTranscriptPadding = _webBasePadding;

  // Moving the transcript beyond either end makes the list spring back.
  // When only the controls changed height, the previous row measurements
  // are still valid in pixels, even for a partially clipped last sentence.
  double _webResizeAlignment(int index, double width, double height, double bottomPadding) {
    if (index == 0 && !_showReturnBanner) return 0;
    if (width != _webLastWidth || _webTextSize != _webLastFont || height <= 0) {
      return _showReturnBanner ? _webReadAlignment : _transcriptAlignment(index, _activeSegments.length);
    }
    final rows = _itemPositionsListener.itemPositions.value;
    final target = rows.where((row) => row.index == index).firstOrNull;
    if (target == null) return .28;
    final first = rows.where((row) => row.index == 0).firstOrNull;
    final end = _activeSegments.length - 1;
    final last = rows.where((row) => row.index == end).firstOrNull;
    // When reading manually preserve the pixel inset unless the viewport
    // now extends beyond the last line. Clamp before the browser can bounce.
    var offset = _showReturnBanner ? _webReadAlignment * _webLastHeight : .28 * height;
    if (last != null) {
      final tail = (last.itemTrailingEdge - target.itemLeadingEdge) * _webLastHeight;
      final endOffset = height - tail - bottomPadding;
      final atEnd = ((1 - last.itemTrailingEdge) * _webLastHeight -
          _webTranscriptPadding.bottom).abs() < 1;
      offset = _showReturnBanner && atEnd ? endOffset : math.max(offset, endOffset);
    }
    if (first != null) {
      final head = (target.itemLeadingEdge - first.itemLeadingEdge) * _webLastHeight;
      offset = math.min(offset, head + _webTranscriptPadding.top);
    }
    return offset / height;
  }

  Widget _buildWebPlayer(AppPalette p) {
    final w = _web;
    // The old detail stays in ContractPlayer while a new lesson is read.
    // Keep it on the library card, never on the incoming player surface.
    final awaitingDetail = _webEntryLessonId != null;
    return ColoredBox(key: const ValueKey('web_player'), color: p.bgWell,
      child: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 1000;
        if (_webWide != wide) {
          // Crossing the breakpoint replaces the slider and its recognizer.
          _scrubPreview = null;
          _webWide = wide;
          _webChromeHidden = false;
          _webIdleTimer?.cancel();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final route = _webMoreRoute;
            if (wide && route != null && route.isActive) route.navigator?.removeRoute(route);
            _webTouch();
          });
        }
        final pad = MediaQuery.paddingOf(context);
        final topBarH = 60.0 + pad.top;
        final immersive = !wide && (w?.immersive ?? false);
        final hidden = immersive && _webChromeHidden && _webCanHide;
        // Immersion hides the secondary controls, not the phone layout.
        // Keep the same play target through pointer down, pause and reveal.
        final stackMobileBar = !wide && box.maxWidth < 520;
        final bottomBarH = (stackMobileBar ? 104.0 : 66.0) + pad.bottom;
        final right = wide && !hidden ? 276.0 : 0.0;
        final top = hidden ? pad.top : topBarH;
        final bottom = !wide && !hidden ? bottomBarH : pad.bottom;
        // The reading area fills the screen in immersion. Keep its last
        // line above the floating play button and the Return banner.
        final padding = hidden
            ? _webBasePadding.copyWith(bottom: _webBasePadding.bottom + bottomBarH - pad.bottom)
            : _webBasePadding;
        final readWidth = box.maxWidth - right;
        final readHeight = box.maxHeight - top - bottom;
        _webTextSize = (readWidth / (immersive ? 25 : 30)).clamp(22,38).toDouble();
        if (_webLastWidth != 0 && (_webLastWidth != readWidth || _webLastFont != _webTextSize || _webLastHeight != readHeight)) {
          final index = _showReturnBanner ? _webReadIndex : _displaySegment;
          final alignment = _webResizeAlignment(index ?? _displaySegment, readWidth, readHeight, padding.bottom);
          _webRestoringAnchor = true;
          void restore() {
            if (mounted && index != null && _itemScrollController.isAttached && _playerTab != 'vocab') {
              _itemScrollController.jumpTo(index: index.clamp(0, math.max(0, _activeSegments.length-1)), alignment: alignment);
            }
          }
          // Apply the anchor to the existing descendant before it lays out.
          // Otherwise it paints one frame scaled to the old anchor first.
          final resizeInPlace = _itemScrollController.isAttached;
          if (resizeInPlace) restore();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!resizeInPlace) restore();
            _webRestoringAnchor = false;
          });
        }
        _webTranscriptPadding = padding;
        _webLastWidth = readWidth;
        _webLastHeight = readHeight;
        _webLastFont = _webTextSize;
        // Same transcript element/controller across resize and chrome changes.
        return Stack(clipBehavior: Clip.hardEdge, children: [
          Positioned(top: top, left: 0, right: right, bottom: bottom,
            child: SizedBox(key: const ValueKey('web_reading_area'),
              child: KeyedSubtree(key: _webTranscriptKey,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                  child: _currentLesson == null || awaitingDetail
                      ? Center(child: w?.error == null
                          ? CircularProgressIndicator(color: p.accent)
                          : null)
                      : _buildTranscriptBody(p))))),
          // The first gesture reveals controls only; it never reaches a sentence.
          if (hidden) Positioned.fill(child: Semantics(button: true, label: 'Show player controls',
            onTap: _webTouch, child: GestureDetector(key: const ValueKey('web_reveal_controls'),
              behavior: HitTestBehavior.opaque, onTap: _webTouch,
              onVerticalDragStart: (_) => _webTouch(),
              child: Listener(onPointerSignal: (_) => _webTouch(), child: const SizedBox.expand())))),
          if (!hidden) Positioned(top: 0, left: 0, right: right, height: topBarH,
            child: _buildPlayerTopBar(p)),
          // Wide controls are always in the sidebar; compact immersion keeps only
          // the hero visible. No persisted preference changes on viewport resize.
          if (wide) Positioned(top: 0, right: 0, bottom: 0, width: 276,
            child: Container(key: const ValueKey('web_control_deck'),
              padding: EdgeInsets.fromLTRB(16, 16 + pad.top, 16, 16 + pad.bottom),
              decoration: BoxDecoration(color: p.bottomBg,
                border: Border(left: BorderSide(color: p.deckBorder))),
              child: Column(children: [
                Visibility(
                  visible: !awaitingDetail,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: _buildLessonInlineHeaderIfAvailable(p),
                ),
                const SizedBox(height: 16), SizedBox(height: 58, child: _webHero(p)),
                const SizedBox(height: 12), _webScrubber(p), _webTime(p), const SizedBox(height: 16),
                Expanded(child: SingleChildScrollView(child: _webOptions(p, showImmersive: false))),
              ]))),
          if (!wide) Positioned(left: 0, right: 0, bottom: 0, height: bottomBarH,
            child: Container(key: const ValueKey('web_control_deck'),
              padding: EdgeInsets.fromLTRB(12, stackMobileBar ? 6 : 4, 12, 4 + pad.bottom),
              decoration: hidden ? null : BoxDecoration(color: p.bottomBg),
              // Paint the separator without adding a 1px layout inset to the hero.
              foregroundDecoration: hidden ? null : BoxDecoration(border: Border(top: BorderSide(color: p.deckBorder))),
              child: stackMobileBar
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Visibility(
                          visible: !hidden,
                          maintainSize: true,
                          maintainAnimation: true,
                          maintainState: true,
                          child: Row(children: [
                            Expanded(child: _webScrubber(p)),
                            const SizedBox(width: 8),
                            _webTime(p),
                          ]),
                        ),
                        const SizedBox(height: 2),
                        SizedBox(
                          height: 54,
                          child: Row(children: [
                            Expanded(child: _webHero(p)),
                            const SizedBox(width: 8),
                            if (hidden) const SizedBox(width: 48)
                            else _webButton('More', Icons.more_horiz_rounded, p, () => _showWebMore(p)),
                          ]),
                        ),
                      ],
                    )
                  : Row(children: [
                      SizedBox(width: 160, height: 58, child: _webHero(p)),
                      if (hidden) const Spacer() else Expanded(child: _webScrubber(p)),
                      if (!hidden) _webTime(p), const SizedBox(width: 8),
                      if (!hidden) _webButton('More', Icons.more_horiz_rounded, p, () => _showWebMore(p)),
                    ]))),
          Positioned(left: 0, right: right, bottom: hidden ? (wide ? 90.0 + pad.bottom : bottomBarH) : bottom,
            child: Semantics(label: _showReturnBanner ? 'Manual transcript reading. Current sentence' : null, child: _buildFullWidthReturnBanner(p))),
        ]);
      }));
  }

  Widget _buildLessonInlineHeaderIfAvailable(AppPalette p) => _currentLesson == null ? const SizedBox() : _buildLessonInlineHeader(_currentLesson!, p);

  Widget _webOptions(AppPalette p, {VoidCallback? refresh, VoidCallback? onSpeed, bool showImmersive = true}) {
    final w = _web;
    if (w == null) return const SizedBox();
    final quietTextStyle = TextButton.styleFrom(foregroundColor: p.accent).copyWith(
      overlayColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.pressed) ? Colors.transparent : null),
    );
    Widget option(String label, bool value, VoidCallback toggle) => Theme(
      data: Theme.of(context).copyWith(splashFactory: NoSplash.splashFactory,
        splashColor: Colors.transparent, highlightColor: Colors.transparent),
      child: SwitchListTile(
      dense: true, contentPadding: EdgeInsets.zero, title: Text(label, style: TextStyle(color: p.textPrimary, fontSize: 13)),
      activeThumbColor: p.accent, activeTrackColor: p.accentSoft,
      inactiveThumbColor: p.textPassed, inactiveTrackColor: p.surface2,
      overlayColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.pressed) ? Colors.transparent : null),
      trackOutlineColor: WidgetStateProperty.all(p.border), value: value, onChanged: (_) { _webTouch(); toggle(); refresh?.call(); }));
    return Material(type: MaterialType.transparency, child: Column(mainAxisSize: MainAxisSize.min, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _webButton('Previous sentence', Icons.fast_rewind_rounded, p, w.loading ? null : _prevSentence, insideScrollable: true),
        _webButton('Previous lesson', Icons.skip_previous_rounded, p, w.canNavigate(-1) ? () => unawaited(w.navigate(-1)) : null, insideScrollable: true),
        _webButton('Next lesson', Icons.skip_next_rounded, p, w.canNavigate(1) ? () => unawaited(w.navigate(1)) : null, insideScrollable: true),
        _webButton('Next sentence', Icons.fast_forward_rounded, p, w.loading ? null : _nextSentence, insideScrollable: true),
      ]),
      option('Sentence loop', w.sentenceLoop, w.toggleSentenceLoop),
      option('Track loop', w.trackLoop, w.toggleTrackLoop),
      option('Auto-next Podcast', w.autoNext, w.toggleAutoNext),
      if (showImmersive) option('Immersive mode', w.immersive, () { w.toggleImmersive(); _webTouch(); }),
      TextButton(style: quietTextStyle, onPressed: onSpeed ?? () => _showSpeedPickerModal(p), child: Text('Speed ${_formatSpeedMultiplier(w.rate)}', style: TextStyle(color: p.accent))),
      TextButton(
        style: quietTextStyle,
        onPressed: _showReturnBanner ? _snapBackToActiveSentence : null,
        child: Text(
          'Current sentence',
          style: TextStyle(color: _showReturnBanner ? p.accent : p.textUpcoming),
        ),
      ),
    ]));
  }

  Future<void> _showWebMore(AppPalette p) async {
    final w = _web;
    if (w == null || _webMoreOpen) return;
    _webMoreOpen = true;
    _webTouch();
    var speed = false;
    await showEpBottomPanel<void>(
      context: context,
      builder: (context) {
        _webMoreRoute = ModalRoute.of<void>(context);
        return StatefulBuilder(builder: (context, update) {
          void back() => update(() => speed = false);
          return PopScope<void>(
            canPop: !speed,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && speed) back();
            },
            child: Material(
              color: p.deckBg,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              clipBehavior: Clip.antiAlias,
              child: EpPageSideBySide(
                page: speed,
                forward: speed,
                reducedMotion: MediaQuery.disableAnimationsOf(context),
                child: speed
                    ? _speedPicker(context, p, onBack: back)
                    : AnimatedBuilder(
                        animation: w,
                        builder: (context, _) => SafeArea(
                          child: SingleChildScrollView(
                            child: EpPanelScrollContent(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: _webOptions(p,
                                  onSpeed: () => update(() => speed = true),
                                  showImmersive: MediaQuery.sizeOf(context).width < 1000,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          );
        });
      },
    );
    _webMoreRoute = null;
    _webMoreOpen = false;
    if (mounted) _webTouch();
  }

  void _acceptNativeDuration(Duration? duration) {
    // durationStream has no source tag and can still emit the outgoing track
    // during replacement. Sample the new player again when loading ends.
    if (!mounted || _isAudioLoading || _audioLoadFailed || duration == null) return;
    final seconds = duration.inMilliseconds / 1000.0;
    if (seconds > 1 && seconds != _durationSec) {
      setState(() => _durationSec = seconds);
    }
  }

  void _setupAudioListeners() {
    if (_useWeb) return;
    _posSub = _globalPlayer
        .createPositionStream(
          steps: 800,
          minPeriod: const Duration(milliseconds: 40),
          maxPeriod: const Duration(milliseconds: 60),
        )
        .listen((pos) {
      if (_isAudioLoading) return;
      final sec = pos.inMilliseconds / 1000.0;
      if (_pendingPlayTap != null && _globalPlayer.playing &&
          _globalPlayer.processingState == ProcessingState.ready) {
        _confirmPlaybackAdvance(_audioLoadToken, sec);
      }
      _onPositionTick(sec);
    });
    _durSub = _globalPlayer.durationStream.listen(_acceptNativeDuration);
    _stateSub = _globalPlayer.playerStateStream.listen((st) {
      final bool nowPlaying =
          st.playing && st.processingState != ProcessingState.completed;
      final wasPlaying = _isPlaying;
      if (!nowPlaying) _pendingPlayTap = null;
      _isAudioBuffering = shouldShowPlayerBuffering(st);
      _syncNativeAudioLoadingIndicator();
      if (mounted) {
        setState(() {
          _isPlaying = nowPlaying;
        });
      } else {
        _isPlaying = nowPlaying;
      }
      _syncKeepScreenOn();
      if (!_isAudioLoading && !_resume.aligning && !_userSeeking &&
          st.processingState == ProcessingState.completed && wasPlaying) {
        _onTrackPlaybackCompleted();
      } else if (wasPlaying && !nowPlaying && !_isAudioLoading) {
        unawaited(_saveProgressSnapshot(forceDiskFlush: true));
        unawaited(_alignLibrary());
      }
    });
  }

  void _setNativeAudioLoading(bool loading) {
    if (loading) {
      _scrubPreview = null;
      _loadingAudio ??= Completer<void>();
      _audioLoadFailed = false;
      _resume.resetSource();
      ++_seekRequest;
      _userSeeking = false;
    } else {
      _loadingAudio?.complete();
      _loadingAudio = null;
    }
    _isAudioLoading = loading;
    _syncNativeAudioLoadingIndicator();
  }

  void _syncNativeAudioLoadingIndicator() {
    final active = _isAudioLoading || _isAudioBuffering;
    if (active) {
      if (!_nativeShowAudioLoading && _nativeLoadingIndicatorTimer == null) {
        _nativeLoadingIndicatorTimer = Timer(_webLoadingIndicatorDelay, () {
          _nativeLoadingIndicatorTimer = null;
          if (mounted && (_isAudioLoading || _isAudioBuffering)) {
            setState(() => _nativeShowAudioLoading = true);
          }
        });
      }
    } else {
      _nativeLoadingIndicatorTimer?.cancel();
      _nativeLoadingIndicatorTimer = null;
      if (_nativeShowAudioLoading) {
        if (mounted) {
          setState(() => _nativeShowAudioLoading = false);
        } else {
          _nativeShowAudioLoading = false;
        }
      }
    }
  }

  /// Finds the active transcript segment index for `sec` using the Dynamic 0.5s Pre-Scroll Rule:
  /// - For each spoken sentence `i`, let `gap = s.start - prevSpokenEnd`.
  /// - If `gap >= 0.5s`, advance & scroll to sentence `i` **0.5s early** (`triggerStart = s.start - 0.5`)
  ///   so the scroll animation settles right as the speaker's voice begins.
  /// - If `gap < 0.5s`, advance & scroll at the **original timestamp** (`triggerStart = s.start`)
  ///   so the preceding sentence is never cut off early.
  int _findSegmentIndexForSec(
    List<TranscriptSegment> segs,
    double sec, {
    int fallbackIdx = 0,
  }) =>
      findActiveTranscriptSegmentIndex(
        segs,
        sec,
        fallbackIdx: fallbackIdx,
      );

  Future<void> _onTrackPlaybackCompleted() async {
    if (_handlingCompletion || !mounted) return;
    _handlingCompletion = true;
    try {
      // Only mark overall lesson 100% complete when Podcast ('pb') finishes!
      await _saveProgressSnapshot(
        forceDiskFlush: true,
        markPbComplete: _currentTrack == 'pb',
      );
      final action = PlaybackContractPolicy.evaluateNaturalEnd(
        track: _currentTrack,
        singleSentenceLoop: _singleSentenceLoop,
        trackLoop: _repeatCurrentEpisode,
        autoNextEnabled: true,
      );
      switch (action) {
        case NaturalEndAction.loopSentence:
          final segs = _activeSegments;
          if (segs.isNotEmpty) {
            final cur = segs[_activeSegIndex.clamp(0, segs.length - 1)];
            await _globalPlayer.seek(
              Duration(milliseconds: (cur.start * 1000).round()),
            );
            await _safePlay();
          }
          break;
        case NaturalEndAction.loopCurrentTrack:
          await _restartCurrentTrackFromBeginning(
            showToast: false,
            allowBackgroundAutoPlay: true,
          );
          break;
        case NaturalEndAction.advanceAutoNext:
          // Auto-advance to next episode PB 00:00 (loops to first if last)
          await _switchEpisode(1, autoPlay: true, saveOutgoing: false, isAutoNext: true);
          break;
        case NaturalEndAction.stopPlayback:
          unawaited(_globalPlayer.pause());
          if (mounted) setState(() => _isPlaying = false);
          break;
      }
    } finally {
      Future.delayed(const Duration(milliseconds: 500), () {
        _handlingCompletion = false;
      });
    }
  }

  Future<void> _loadInitialData() async {
    if (_useWeb) { await _initWebPlayer(); return; }
    final bool deferHeavyWork = _isSplashActive;
    if (!deferHeavyWork) {
      _postSplashBootstrapStarted = true;
      _ensureAudioServicesInitialized();
      await _prepareBrandArtUris();
    }
    final prefs = await SharedPreferences.getInstance();
    final savedLastLesson = prefs.getString('ep_last_lesson_id');
    final rawProgress = prefs.getString('ep_study_progress_v1');

    final Map<String, LessonProgressRecord> loadedProgress = {};
    if (rawProgress != null && rawProgress.isNotEmpty) {
      try {
        final decodedMap = jsonDecode(rawProgress) as Map<String, dynamic>;
        decodedMap.forEach((k, v) {
          if (v is Map<String, dynamic>) {
            loadedProgress[k] = LessonProgressRecord.fromJson(v);
          }
        });
      } catch (_) {}
    }

    final rawIndex = await rootBundle.loadString('assets/lessons_safe/index.json');
    final List<LessonSummary> lessons = kIsWeb
        ? _parseLessonSummaries(rawIndex)
        : await compute(_parseLessonSummaries, rawIndex);

    if (!mounted) return;
    final restoredId = lessons.any((l) => l.lessonId == savedLastLesson)
        ? savedLastLesson
        : null;
    final targetId = restoredId ?? lessons.firstOrNull?.lessonId;
    final saved = loadedProgress[targetId];
    final initialPosSec = saved?.pbPosSec ?? 0.0;
    final initialDurSec = saved?.cachedDurationFor('pb', initialPosSec) ?? 0.0;

    _deferredInitialPrefs = prefs;
    _deferredInitialLessonId = targetId;
    _initialIndexReady = true;

    if (!_shellMounted) {
      // Populate data silently while the splash-only tree is active so we do not
      // trigger an unnecessary full widget rebuild mid-stroke.
      _lessons = lessons;
      _progressMap = loadedProgress;
      _lastOpenedLessonId = restoredId;
      _currentPositionSec = initialPosSec;
      _durationSec = initialDurSec;
    } else {
      setState(() {
        _lessons = lessons;
        _progressMap = loadedProgress;
        _lastOpenedLessonId = restoredId;
        // The index can render before the lesson JSON and its audio arrive.
        _currentPositionSec = initialPosSec;
        _durationSec = initialDurSec;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _centerActiveLessonInLibrary(animate: false);
      });
    }

    if (!deferHeavyWork || !_isSplashActive || _postSplashBootstrapStarted) {
      if (!deferHeavyWork) {
        // Let the first populated Library frame paint & signal host readiness
        // before loading lesson audio and starting background sync.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _finishNativeInitialBootstrap();
        });
      } else {
        _finishNativeInitialBootstrap();
      }
    }
  }

  void _animateToPlayerScreen() {
    if (_useWeb) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _webTouch(); });
    }
    _isInteractivePopActive = false;
    _deferPlayer = false;
    _activeScreen = 'player';
    _screenTransitionController
        .animateTo(
          1.0,
          duration: const Duration(milliseconds: 280),
          curve: _M3Motion.easeSmoothOut,
        )
        .then((_) {
      if (mounted &&
          _activeScreen == 'player' &&
          !_isInteractivePopActive &&
          _screenTransitionController.value >= 0.99) {
        _syncLibraryScrollWhileHidden();
      }
    });
  }

  /// Silently ensures the Course Library (Layer 0, underneath the opaque Player screen)
  /// is on `'all'` filter and centered on the active episode while `navT == 1.0`.
  /// Because Layer 0 is permanently mounted in the 2-layer Stack, this updates
  /// `_libraryScrollController` while Layer 0 is 100% covered by Layer 1, so that when
  /// the user later swipes back or taps `< Library`, the Course Library is ALREADY
  /// at the exact centered scroll offset with zero jump, rebuild, or animation flash!
  void _syncLibraryScrollWhileHidden() {
    if (!mounted) return;
    if (_libraryFilter != 'all') {
      _selectedFilter.value = 'all';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _centerActiveLessonInLibrary(
            animate: false,
            allowWhileOnPlayer: true,
          );
        }
      });
    } else {
      _centerActiveLessonInLibrary(
        animate: false,
        allowWhileOnPlayer: true,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _centerActiveLessonInLibrary(
            animate: false,
            allowWhileOnPlayer: true,
          );
        }
      });
    }
  }

  RegExp? _compileVocabRegex(List<VocabEntry> vocab) {
    final words = vocab
        .map((v) => v.word.trim())
        .where((w) => w.length >= 2)
        .toSet()
        .toList();
    if (words.isEmpty) return null;
    words.sort((a, b) => b.length.compareTo(a.length));
    final pattern = words.map(RegExp.escape).join('|');
    return RegExp(r'\b(?:' + pattern + r')\b', caseSensitive: false);
  }

  /// Flushes the in-memory `_progressMap` and `lastLessonId` to `SharedPreferences`,
  /// even while `_isAudioLoading` is active (e.g. entering or restarting a lesson
  /// at `0%` and immediately navigating back to the Library).
  ///
  /// The snapshot is queued behind every earlier one and encoded synchronously at
  /// call time, so a later tick cannot retroactively change what an earlier write
  /// persists. Writes therefore land in revision order even when the platform
  /// store is slow, and a failure is recorded instead of breaking the queue.
  Future<void> _flushProgressToPrefs({bool strict = false}) {
    final int revision = ++_progressRevision;
    final lessonSnapshot = _lastOpenedLessonId;
    final String encoded =
        jsonEncode(_progressMap.map((k, v) => MapEntry(k, v.toJson())));
    final write = _progressWrites.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      if ((lessonSnapshot != null &&
              !await prefs.setString('ep_last_lesson_id', lessonSnapshot)) ||
          !await prefs.setString('ep_study_progress_v1', encoded)) {
        throw StateError('Progress storage refused snapshot $revision');
      }
      _progressSaved = true;
    });
    _progressWrites = write.catchError((Object error) {
      _progressSaved = false;
      debugPrint('Progress snapshot $revision not persisted: $error');
    });
    return strict ? write : _progressWrites;
  }

  // Passive navigation may flush an earlier play event, but never samples
  // the decoder as a fresh local edit. It can still hold a protected position.
  Future<void> _saveProgressSnapshot({
    bool forceDiskFlush = false,
    bool markPbComplete = false,
    bool advanced = false,
    bool userSeek = false,
  }) async {
    if (_useWeb) { await _web?.checkpoint(); return; }
    final lesson = _currentLesson;
    if (lesson == null || _isAudioLoading) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final lid = lesson.lessonId;
    if (advanced || userSeek || markPbComplete) {
      _resume.recordLocalChange();
      _progressMap[lid] = nextLessonProgressSnapshot(
        prev: _progressMap[lid] ?? const LessonProgressRecord(),
        track: _currentTrack,
        currentPositionSec: _currentPositionSec,
        currentSegmentIndex: _activeSegIndex,
        durationSec: _durationSec,
        playing: _isPlaying,
        viewingPlayer: _activeScreen == 'player',
        markPbComplete: markPbComplete,
        nowMs: nowMs,
        isSeeking: userSeek,
      );
      if (_lastOpenedLessonId != lid) {
        _lastOpenedLessonId = lid;
        _syncEngine?.recordLocalLastOpened(lid);
      }
    }

    if (!_resume.hasLocalChange) {
      if (forceDiskFlush && (_syncEngine?.pendingCount ?? 0) > 0) {
        unawaited(_flushPendingSync());
      }
      return;
    }
    if (!forceDiskFlush && nowMs - _lastDiskFlushMs < 2500) return;
    final record = _progressMap[lid]!;
    final pb = _currentTrack == 'pb';
    final seconds = pb ? record.pbPosSec : record.dgPosSec;
    final duration = pb ? record.pbDurSec : record.dgDurSec;
    _lastDiskFlushMs = nowMs;
    _resume.didFlush();
    // Queue the exact snapshot and mark the matching track dirty in the
    // same turn. Never read the player again after awaiting storage.
    final persisted = _flushProgressToPrefs();
    _syncEngine?.recordLocalCommit(
      lessonId: lid,
      track: _currentTrack,
      positionMs: (seconds * 1000).round().clamp(0, 7200000),
      segmentIndex: pb ? record.pbSegIdx : record.dgSegIdx,
      durationMs: duration > 1 ? (duration * 1000).round().clamp(0, 7200000) : null,
      lessonCompleted: record.isCompleted,
      trigger: markPbComplete ? SyncCommitTrigger.completion
          : userSeek ? SyncCommitTrigger.userSeek
          : forceDiskFlush ? SyncCommitTrigger.pause : SyncCommitTrigger.periodic,
    );
    await persisted;
  }

  /// Restarts the active (or specified) audio track of the current lesson from `00:00`,
  /// resetting replay progress to `0%` and smoothly scrolling to the top.
  Future<void> _restartCurrentTrackFromBeginning({
    String? forceTrack,
    bool switchToPlayer = false,
    bool explicitRestart = false,
    bool showToast = true,
    bool autoPlay = true,
    bool allowBackgroundAutoPlay = false,
  }) async {
    _pendingPlayTap = null;
    if (_useWeb) {
      final w = _web;
      if (w == null || w.loading) return;
      if (switchToPlayer) setState(_animateToPlayerScreen);
      final pending = forceTrack != null && forceTrack != w.track ? w.switchTrack(forceTrack) : Future<void>.value();
      final my = w.generation;
      await pending;
      if (my == w.generation) await w.restart(requestPlay: autoPlay);
      return;
    }
    final lesson = _currentLesson;
    if (lesson == null) return;

    _hideReturnBanner();
    final String targetTrack =
        (forceTrack == 'dg' || forceTrack == 'pb') ? forceTrack! : _currentTrack;

    // Seeking to the start of one track must not clear the other track.
    // Keep the persisted position until the seek succeeds or playback advances.
    if (targetTrack != _currentTrack) {
      // AnimatedSwitcher keeps the outgoing transcript mounted during the
      // transition. Give the incoming track its own controller so both lists
      // never attach to the same ItemScrollController.
      _resetTranscriptScrollController();

      // Lock immediately before switching track state so no stale tick can fire
      _setNativeAudioLoading(true);
      ++_audioLoadToken;
      final int oldIdx = _tabIndexFor(_playerTab);
      final int newIdx = _tabIndexFor(targetTrack);
      setState(() {
        if (switchToPlayer) {
          _animateToPlayerScreen();
        }
        _tabSlideDirection = newIdx >= oldIdx ? 1 : -1;
        _playerTab = targetTrack;
        _currentTrack = targetTrack;
        _currentPositionSec = 0.0;
        _activeSegIndex = 0;
        _collapsedStageBoxIds.clear();
      });
      await _loadTrackAudio(
        targetTrack,
        autoPlay: autoPlay,
        initialSeekSec: 0.0,
        initialSegIndex: 0,
        explicitSeek: explicitRestart,
        allowBackgroundAutoPlay: allowBackgroundAutoPlay || !switchToPlayer,
      );
      return;
    }

    // Lock _isAudioLoading during seek(Duration.zero) so stale pre-seek position ticks
    // from just_audio can NEVER overwrite _currentPositionSec or progressPct!
    final int myToken = ++_audioLoadToken;
    _setNativeAudioLoading(true);

    final segs = lesson.segmentsForTrack(targetTrack);
    final int firstSpokenIdx = _findSegmentIndexForSec(segs, 0.0, fallbackIdx: 0);

    setState(() {
      if (switchToPlayer) {
        _animateToPlayerScreen();
      }
      if (forceTrack != null || (switchToPlayer && _playerTab == 'vocab')) {
        _playerTab = targetTrack;
      }
      _currentPositionSec = 0.0;
      _activeSegIndex = firstSpokenIdx;
      _collapsedStageBoxIds.clear();
    });

    if (_activeScreen == 'player' && _playerTab != 'vocab') {
      _queueTranscriptScroll(0);
    }

    try {
      await _globalPlayer.seek(Duration.zero);
      await Future.delayed(const Duration(milliseconds: 65));
      if (myToken != _audioLoadToken) return;
      if (mounted) {
        setState(() {
          _currentPositionSec = 0.0;
          _activeSegIndex = firstSpokenIdx;
        });
      }
      _setNativeAudioLoading(false);
      if (explicitRestart) {
        await _saveProgressSnapshot(forceDiskFlush: true, userSeek: true);
      } else if (_idleLibrary) {
        await _alignLibrary();
      }
      final bool canAutoPlayNow = autoPlay &&
          (allowBackgroundAutoPlay ||
              !switchToPlayer ||
              _activeScreen == 'player');
      if (canAutoPlayNow && !_globalPlayer.playing && myToken == _audioLoadToken) {
        unawaited(_safePlay());
      }
    } catch (_) {
      if (myToken == _audioLoadToken) {
        _setNativeAudioLoading(false);
      }
    }
  }

  /// Unified Home -> Player Entry ("同课直入、异课续播", plus `startFromBeginning` on Long Press,
  /// and automatic new-cycle replay from `00:00` when re-entering any finished `>= 95%` lesson):
  Future<void> _openLessonFromLibrary(
    String lessonId, {
    required bool autoPlayIfPaused,
    bool startFromBeginning = false,
    bool resume = false,
  }) async {
    if (_useWeb) {
      final w = _web;
      if (w == null) return;
      // A cached resume can change tabs synchronously. Decide before open
      // so only the outer slide animates entry, even on a cache hit.
      _webEntryLessonId = null;
      final resetsPosition = w.ended || w.manualZero ||
          (!resume && w.position > 0 && w.records[lessonId]?.completed == true);
      if (w.lesson?.lessonId != lessonId || w.tab != 'pb' || resetsPosition) {
        _webTranscriptKey = GlobalKey();
        _webEntryLessonId = lessonId;
      }
      setState(_animateToPlayerScreen);
      // The offstage list does not follow background ticks. Restore the cue
      // before sliding it onscreen, without moving a visible sentence.
      if (_webEntryLessonId == null && _itemScrollController.isAttached &&
          !_isActiveSegmentVisibleInViewport()) {
        _scrollTranscript(_activeSegIndex, _TranscriptMove.immediate);
      }
      final pending = w.open(lessonId, resume ? EntryIntent.resume : EntryIntent.library,
        requestPlay: resume ? (autoPlayIfPaused || startFromBeginning) : true);
      final my = w.generation;
      await pending;
      if (my == w.generation && startFromBeginning && w.lesson?.lessonId == lessonId &&
          !w.loading && w.wantsPlay && w.error == null && !w.waitingGesture) {
        await w.restart();
      }
      return;
    }
    final request = ++_transportTap;
    if (!startFromBeginning && _activeScreen == 'library' && !_isPlaying) {
      if (!await _libraryReady(lessonId: lessonId) || !mounted ||
          request != _transportTap) {
        return;
      }
    }
    _hideReturnBanner();
    if (_currentLesson?.lessonId != lessonId || _currentTrack != 'pb') {
      await _saveProgressSnapshot(forceDiskFlush: true);
      if (!mounted || request != _transportTap) return;
    }

    final rec = _progressMap[lessonId];
    // Per EP-PBC-001 Section 2: Completed lessons re-enter PB at 00:00; uncompleted restore PB breakpoint.
    final bool isFinishedOrCompleted =
        rec?.isCompleted ?? false;
    final bool shouldStartAtZero =
        startFromBeginning || isFinishedOrCompleted;

    final bool isAlreadyLoadedLesson = _currentLesson?.lessonId == lessonId;
    if (isAlreadyLoadedLesson) {
      final firstOpen = _lastOpenedLessonId != lessonId;
      _lastOpenedLessonId = lessonId;
      if (firstOpen || !resume) _syncEngine?.recordLocalLastOpened(lessonId);
      if (firstOpen || rec?.hasStarted != true) {
        _progressMap[lessonId] = (rec ?? const LessonProgressRecord()).copyWith(
          hasStarted: true,
        );
        unawaited(_flushProgressToPrefs());
      }
      if (shouldStartAtZero) {
        await _restartCurrentTrackFromBeginning(
          forceTrack: 'pb',
          switchToPlayer: true,
          explicitRestart: startFromBeginning,
          showToast: startFromBeginning,
          autoPlay: startFromBeginning ? true : autoPlayIfPaused,
        );
        return;
      }
      if (_currentTrack != 'pb') {
        final play = autoPlayIfPaused || _isPlaying;
        _singleSentenceLoop = false;
        _resetTranscriptScrollController();
        setState(() {
          _animateToPlayerScreen();
          _currentTrack = _playerTab = 'pb';
        });
        await _loadTrackAudio('pb', autoPlay: play,
            initialSeekSec: rec?.pbPosSec ?? 0, initialSegIndex: rec?.pbSegIdx ?? 0);
        return;
      }
      // Same Podcast source: keep the live player after reconciliation.
      setState(() {
        _animateToPlayerScreen();
        // If user was on Vocab tab, show the active audio track tab ('pb' or 'dg')
        if (_playerTab == 'vocab') {
          _playerTab = _currentTrack;
        }
      });
      // A retained player can be behind after background playback.
      _queueTranscriptScroll(_activeSegIndex, _TranscriptMove.immediate);
      if (autoPlayIfPaused && !_globalPlayer.playing) {
        unawaited(_safePlay());
      }
      return;
    }

    // Lock the outgoing source before loading the target lesson.
    _setNativeAudioLoading(true);
    ++_audioLoadToken;
    unawaited(_globalPlayer.pause());

    const targetTrack = 'pb';
    // A replay can start at zero without erasing either committed checkpoint.
    // Only a real seek or playback advance will publish the new position.
    final bool metaChanged =
        rec?.hasStarted != true || _lastOpenedLessonId != lessonId;
    if (metaChanged) {
      _progressMap[lessonId] = (rec ?? const LessonProgressRecord()).copyWith(
        hasStarted: true,
      );
      _lastOpenedLessonId = lessonId;
      unawaited(_flushProgressToPrefs());
      _syncEngine?.recordLocalLastOpened(lessonId);
    }

    _singleSentenceLoop = false;
    _resetTranscriptScrollController();
    setState(() {
      _animateToPlayerScreen();
      _playerTab = targetTrack;
      _currentTrack = targetTrack;
      if (shouldStartAtZero) {
        _currentPositionSec = 0.0;
        _activeSegIndex = 0;
      }
    });

    await _loadLesson(
      lessonId,
      track: targetTrack,
      autoPlay: startFromBeginning ? true : autoPlayIfPaused,
      resumeSavedPosition: !shouldStartAtZero,
      explicitSeek: startFromBeginning,
      allowBackgroundAutoPlay: false,
    );
  }

  Future<void> _switchEpisode(
    int delta, {
    bool autoPlay = true,
    bool saveOutgoing = true,
    bool isAutoNext = false,
  }) async {
    if (_useWeb) { await _web?.navigate(delta); return; }
    if (_lessons.isEmpty) return;

    final curLid = _currentLesson?.lessonId ?? _libraryLessonId;
    final lessonIds = _lessons.map((l) => l.lessonId).toList();
    final intent = isAutoNext
        ? CourseEntryIntent.autoNext
        : (delta < 0 ? CourseEntryIntent.manualPrev : CourseEntryIntent.manualNext);

    final decision = PlaybackContractPolicy.evaluateTransition(
      intent: intent,
      currentLessonId: curLid,
      targetLessonId: '',
      currentTrack: _currentTrack,
      lessonIdOrder: lessonIds,
      isCurrentlyPlaying: _isPlaying,
      isTargetCompleted: false,
      savedPbSec: 0,
      savedDgSec: 0,
      pbDurationSec: 0,
      dgDurationSec: 0,
    );

    if (decision.isNoOp) return;
    final targetLessonId = decision.targetLessonId;

    if (saveOutgoing) {
      await _saveProgressSnapshot(forceDiskFlush: true);
    }

    _hideReturnBanner();
    _setNativeAudioLoading(true);
    ++_audioLoadToken;
    unawaited(_globalPlayer.pause());

    final rec = _progressMap[targetLessonId];
    if (_activeScreen == 'player' || autoPlay) {
      _progressMap[targetLessonId] = (rec ?? const LessonProgressRecord()).copyWith(
        hasStarted: true,
      );
    }
    _lastOpenedLessonId = targetLessonId;
    unawaited(_flushProgressToPrefs());
    _syncEngine?.recordLocalLastOpened(targetLessonId);

    // Honor policy target track (inherits DG/PB for manual prev/next; PB for auto-next).
    final nextTrack = decision.targetTrack;
    final bool effectiveAutoPlay = isAutoNext ? true : decision.requestPlay;
    _singleSentenceLoop = false;
    _resetTranscriptScrollController();
    setState(() {
      _currentTrack = nextTrack;
      if (_playerTab != 'vocab') {
        _playerTab = nextTrack;
      }
      _currentPositionSec = 0.0;
      _activeSegIndex = 0;
    });

    if (_activeScreen == 'player' &&
        !_isInteractivePopActive &&
        _screenTransitionController.value >= 0.99) {
      _syncLibraryScrollWhileHidden();
    }

    await _loadLesson(
      targetLessonId,
      track: nextTrack,
      autoPlay: effectiveAutoPlay,
      resumeSavedPosition: false,
      allowBackgroundAutoPlay: false,
    );
  }

  Future<void> _loadLesson(
    String lessonId, {
    String track = 'pb',
    bool autoPlay = false,
    bool resumeSavedPosition = true,
    bool explicitSeek = false,
    bool allowBackgroundAutoPlay = false,
  }) async {
    final token = ++_audioLoadToken;
    _setNativeAudioLoading(true);
    final LessonDetail detail;
    try {
      final rawJson =
          await rootBundle.loadString('assets/lessons_safe/lesson_$lessonId.json');
      if (!mounted || token != _audioLoadToken) return;
      detail = LessonDetail.fromJson(jsonDecode(rawJson) as Map<String, dynamic>);
    } catch (error) {
      if (mounted && token == _audioLoadToken) {
        _audioLoadFailed = true;
        _setNativeAudioLoading(false);
        debugPrint('Lesson load failed: $error');
      }
      return;
    }
    final compiledRegex = _compileVocabRegex(detail.vocabulary);

    final rec = _progressMap[lessonId];
    final double savedSec = !resumeSavedPosition || rec == null
        ? 0.0
        : (track == 'dg' ? rec.dgPosSec : rec.pbPosSec);
    final int savedSegIdx = !resumeSavedPosition || rec == null
        ? 0
        : (track == 'dg' ? rec.dgSegIdx : rec.pbSegIdx);
    final segs = detail.segmentsForTrack(track);
    final int initialIdx = _findSegmentIndexForSec(
      segs,
      savedSec,
      fallbackIdx: savedSegIdx,
    );

    if (!mounted) return;
    if (_currentLesson?.lessonId != lessonId || _currentTrack != track) {
      _resetTranscriptScrollController();
    }
    setState(() {
      _currentLesson = detail;
      _vocabHighlightRegex = compiledRegex;
      _currentTrack = track;
      if (_playerTab != 'vocab') {
        _playerTab = track;
      }
      _currentPositionSec = savedSec;
      _activeSegIndex = initialIdx;
      _collapsedStageBoxIds.clear();
      _expandedVocabWords
        ..clear()
        ..addAll(
          detail.vocabulary.isNotEmpty
              ? [detail.vocabulary.first.word.toLowerCase()]
              : const [],
        );
    });

    await _loadTrackAudio(
      track,
      autoPlay: autoPlay,
      initialSeekSec: savedSec,
      initialSegIndex: initialIdx,
      explicitSeek: explicitSeek,
      allowBackgroundAutoPlay: allowBackgroundAutoPlay,
    );
  }

  Future<void> _loadTrackAudio(
    String track, {
    required bool autoPlay,
    required double initialSeekSec,
    required int initialSegIndex,
    bool explicitSeek = false,
    bool allowBackgroundAutoPlay = false,
  }) async {
    if (_useWeb) {
      final w = _web;
      if (w == null) return;
      final pending = w.switchTrack(track);
      final my = w.generation;
      await pending;
      if (my != w.generation || w.track != track) return;
      await w.seek(initialSeekSec);
      if (my == w.generation && autoPlay) await w.setPlaying(true);
      return;
    }
    final lesson = _currentLesson;
    if (lesson == null) return;
    _ensureAudioServicesInitialized();

    final int myToken = ++_audioLoadToken;
    _setNativeAudioLoading(true);

    final segs = lesson.segmentsForTrack(track);
    final resolvedInitialIdx = _findSegmentIndexForSec(
      segs,
      initialSeekSec,
      fallbackIdx: initialSegIndex,
    );

    if (mounted) {
      setState(() {
        _currentPositionSec = initialSeekSec;
        _durationSec = _progressMap[lesson.lessonId]
                ?.cachedDurationFor(track, initialSeekSec) ??
            0;
        _activeSegIndex = resolvedInitialIdx;
      });
    }

    try {
      await _globalPlayer.pause();
      if (myToken != _audioLoadToken) return;

      final audioPath = lesson.audio[track] ?? '';
      Duration? loadedDuration;
      Object? loadFailure;
      for (int attempt = 0; attempt < 3; attempt++) {
        if (myToken != _audioLoadToken) return;
        try {
          loadedDuration = await playback_platform
              .loadLessonAudio(_globalPlayer, lesson.lessonId, audioPath)
              .timeout(_audioLoadTimeout);
          loadFailure = null;
          break;
        } catch (error) {
          loadFailure = error;
          // A missing or undecodable asset cannot be fixed by asking again.
          if (isPermanentAudioError(error) || attempt == 2) break;
          await Future<void>.delayed(
            Duration(milliseconds: 500 * (attempt + 1)),
          );
        }
      }
      if (myToken != _audioLoadToken) return;
      if (loadFailure != null) throw loadFailure;

      await _globalPlayer.setSpeed(_currentSpeed);
      if (myToken != _audioLoadToken) return;
      final effectiveDur = loadedDuration ?? _globalPlayer.duration;
      final durSec = (effectiveDur != null && effectiveDur.inMilliseconds > 1000)
          ? effectiveDur.inMilliseconds / 1000.0
          : _durationSec;

      _audioHandler.updateCurrentMediaItem(
        id: '${lesson.lessonId}:$track',
        title:
            '${lesson.lessonNumber.toString().padLeft(2, '0')} · ${lesson.title}',
        subtitle:
            '${lesson.level} (${track == 'pb' ? 'Podcast' : 'Dialogue'})',
        duration: effectiveDur,
        artUri: _currentBrandArtUri,
      );

      double targetSeekSec = 0.0;
      if (initialSeekSec > 0) {
        // If previously stopped before the very end, resume at initialSeekSec;
        // if at the very end (>= durSec - 1.5s) and autoPlay is requested, start from 0.0 for replay.
        if (durSec <= 2.0 || initialSeekSec < durSec - 1.5 || !autoPlay) {
          targetSeekSec = durSec > 0
              ? initialSeekSec.clamp(0.0, durSec)
              : initialSeekSec;
        }
      }

      final targetSegIdx = _findSegmentIndexForSec(
        segs,
        targetSeekSec,
        fallbackIdx: targetSeekSec > 0 ? resolvedInitialIdx : 0,
      );

      await _globalPlayer.seek(
        Duration(milliseconds: (targetSeekSec * 1000).round()),
      );
      if (myToken != _audioLoadToken) return;

      if (mounted) {
        setState(() {
          _durationSec = durSec;
          _currentPositionSec = targetSeekSec;
          _activeSegIndex = targetSegIdx;
        });
      }

      // Allow any buffered 0.0s stream event from setAsset/setFilePath to flush
      // before unlocking _isAudioLoading.
      await Future.delayed(const Duration(milliseconds: 60));
      if (myToken != _audioLoadToken) return;

      _setNativeAudioLoading(false);
      _acceptNativeDuration(_globalPlayer.duration);
      if (explicitSeek) {
        await _saveProgressSnapshot(forceDiskFlush: true, userSeek: true);
      } else if (_idleLibrary && !await _alignLibrary()) {
        return;
      }

      // Audio can resolve well after the list has mounted. A seek clamped
      // away from the saved position needs correction; a normal load does not.
      if (mounted && myToken == _audioLoadToken &&
          targetSegIdx != resolvedInitialIdx && _activeSegIndex == targetSegIdx) {
        _followPlayback();
      }

      final bool canStartPlayback = autoPlay &&
          myToken == _audioLoadToken &&
          (allowBackgroundAutoPlay || _activeScreen == 'player');
      if (canStartPlayback) {
        unawaited(_safePlay());
      }
    } catch (e) {
      if (myToken == _audioLoadToken) {
        _audioLoadFailed = true;
        _setNativeAudioLoading(false);
      }
      debugPrint('Audio load warning: $e');
    }
  }

  List<TranscriptSegment> get _activeSegments {
    final lesson = _currentLesson;
    if (lesson == null) return const [];
    return lesson.segmentsForTrack(_currentTrack);
  }

  String get _currentLiveSentenceText {
    final segs = _activeSegments;
    if (segs.isEmpty) return 'Tap to start listening...';
    final clamped = _activeSegIndex.clamp(0, segs.length - 1);
    final seg = segs[clamped];
    if (!seg.isSection && seg.text.trim().isNotEmpty) {
      return '"${seg.text.trim()}"';
    }
    for (int i = clamped; i < segs.length; i++) {
      if (!segs[i].isSection && segs[i].text.trim().isNotEmpty) {
        return '"${segs[i].text.trim()}"';
      }
    }
    return '"${seg.text.trim()}"';
  }

  // Segment lists are immutable for the lifetime of a loaded lesson.
  List<TranscriptSegment>? _groupSource;
  String? _groupTrack;
  List<_StageGroupInfo?> _groups = const [];

  List<_StageGroupInfo?> _computeStageGroups(
    List<TranscriptSegment> segs,
    String track,
  ) {
    if (!identical(_groupSource, segs) || _groupTrack != track) {
      _groups = _classifyStageGroups(segs, track);
      _groupSource = segs;
      _groupTrack = track;
    }
    return _groups;
  }

  List<_StageGroupInfo?> _classifyStageGroups(
    List<TranscriptSegment> segs,
    String track,
  ) {
    final n = segs.length;
    if (n == 0) return const [];

    if (track == 'dg') {
      return List.generate(
        n,
        (i) => _StageGroupInfo(
          boxGroupId: 0,
          kind: 'dialogue',
          badgeText: '🎭 FULL DIALOGUE TRACK',
          isFirstInBox: i == 0,
          isLastInBox: i == n - 1,
        ),
      );
    }

    final List<String?> rawKind = List<String?>.filled(n, null);
    final List<String> customBadge = List<String>.filled(n, '');

    int i = 0;
    while (i < n) {
      final s = segs[i];
      final spk = s.speaker.trim();
      final txt = s.text.trim();

      if (s.isSection || s.inDialogueBlock) {
        rawKind[i] = 'dialogue';
        if (s.isSection) {
          customBadge[i] = '📌 ${txt.toUpperCase()}';
        }
        i++;
        continue;
      }

      if (spk.toLowerCase().startsWith('example')) {
        rawKind[i] = 'example';
        customBadge[i] = '💡 EXAMPLES · IN ACTION';
        i++;
        continue;
      }

      if (spk == 'Voice' && txt.toLowerCase().startsWith('example')) {
        rawKind[i] = 'example';
        customBadge[i] = '💡 EXAMPLES · IN ACTION';
        if (i + 1 < n &&
            !segs[i + 1].isSection &&
            !segs[i + 1].inDialogueBlock &&
            segs[i + 1].speaker != 'M' &&
            segs[i + 1].speaker != 'Voice') {
          rawKind[i + 1] = 'example';
          final firstSpk = segs[i + 1].speaker;
          if (i + 2 < n &&
              !segs[i + 2].isSection &&
              !segs[i + 2].inDialogueBlock) {
            final secSpk = segs[i + 2].speaker;
            final secTxt = segs[i + 2].text.trim();
            final isPairedTurn = (firstSpk == 'A' && secSpk == 'B') ||
                (firstSpk == 'C' && secSpk == 'D') ||
                (firstSpk == 'E' && secSpk == 'F') ||
                (firstSpk == 'B' &&
                    secSpk == 'C' &&
                    !secTxt.startsWith('Alright'));
            if (isPairedTurn) {
              rawKind[i + 2] = 'example';
              i += 3;
              continue;
            }
          }
          i += 2;
          continue;
        }
        i++;
        continue;
      }

      i++;
    }

    final List<_StageGroupInfo?> result = List<_StageGroupInfo?>.filled(n, null);
    int currentBoxId = 0;
    for (int idx = 0; idx < n; idx++) {
      final k = rawKind[idx];
      if (k == null) continue;
      final isFirst = idx == 0 || rawKind[idx - 1] != k;
      if (isFirst) {
        currentBoxId++;
      }
      final isLast = idx == n - 1 || rawKind[idx + 1] != k;

      String badge = customBadge[idx];
      if (badge.isEmpty) {
        if (k == 'dialogue') {
          badge = '📌 DIALOGUE · SCENE';
        } else {
          badge = '💡 EXAMPLES · IN ACTION';
        }
      }
      result[idx] = _StageGroupInfo(
        boxGroupId: currentBoxId,
        kind: k,
        badgeText: badge,
        isFirstInBox: isFirst,
        isLastInBox: isLast,
      );
    }
    return result;
  }

  void _ensureStageBoxExpandedForSegment(int segIdx) {
    final segs = _activeSegments;
    if (segIdx < 0 || segIdx >= segs.length) return;
    final group = _computeStageGroups(segs, _currentTrack)[segIdx];
    if (group == null || group.isDialogue) return;
    if (_collapsedStageBoxIds.remove(group.boxGroupId) && _isDraggingSlider) {
      // Reveal the examples at their final heights before locating a scrubbed cue.
      _stageLayoutRevision++;
    }
  }

  // ===========================================================================
  // SMART 5-SECOND AUTO-RETURN BANNER & VIEWPORT VISIBILITY LOGIC
  // ===========================================================================

  bool _isActiveSegmentVisibleInViewport() {
    if (_activeScreen != 'player' || _playerTab == 'vocab') return true;
    final positions = _itemPositionsListener.itemPositions.value;
    if (positions.isEmpty) return true;
    for (final pos in positions) {
      if (pos.index == _activeSegIndex) {
        return pos.itemLeadingEdge >= -0.08 && pos.itemTrailingEdge <= 1.08;
      }
    }
    return false;
  }

  void _onTranscriptPositionsChanged() {
    if (!mounted || _isInteractivePopActive) return;
    if (_useWeb) {
      _captureWebReadAnchor();
    } else if (!_manualTranscriptScroll &&
        _showReturnBanner &&
        _isActiveSegmentVisibleInViewport()) {
      _hideReturnBanner();
    }
  }

  void _beginTranscriptReading() {
    if (_isInteractivePopActive ||
        _activeScreen != 'player' ||
        _playerTab == 'vocab') {
      return;
    }
    _scrollRevision++;
    if (_useWeb) {
      _webTouch();
      if (!_showReturnBanner) setState(() => _showReturnBanner = true);
      _captureWebReadAnchor();
    } else {
      _manualTranscriptScroll = true;
      _returnCountdownTimer?.cancel();
    }
  }

  bool _onTranscriptScroll(ScrollNotification event) {
    if (event.depth != 0 || event.metrics.axis != Axis.vertical) return false;
    // Driven scroll updates have no drag details. A real drag can therefore
    // take control even one frame after an automatic follow has begun.
    if ((event is ScrollStartNotification && event.dragDetails != null) ||
        (event is ScrollUpdateNotification && event.dragDetails != null) ||
        (event is UserScrollNotification &&
            event.direction != ScrollDirection.idle)) {
      if (!_manualTranscriptScroll || event is ScrollStartNotification) {
        _beginTranscriptReading();
      }
    } else if (event is ScrollEndNotification && _manualTranscriptScroll) {
      final revision = _scrollRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || revision != _scrollRevision) return;
        _manualTranscriptScroll = false;
        if (_isActiveSegmentVisibleInViewport()) {
          _hideReturnBanner();
        } else {
          _start5sReturnBanner();
        }
      });
      // A slow drag can finish at rest with no ballistic frame. Paused
      // playback also has no pending ticks to flush the callback above.
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    return false;
  }

  void _start5sReturnBanner() {
    _returnCountdownTimer?.cancel();
    if (!_showReturnBanner || _returnCountdown != 5) {
      setState(() {
        _showReturnBanner = true;
        _returnCountdown = 5;
      });
    }
    _returnCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_returnCountdown <= 1) {
        timer.cancel();
        _snapBackToActiveSentence();
      } else {
        setState(() {
          _returnCountdown--;
        });
      }
    });
  }

  void _hideReturnBanner() {
    _manualTranscriptScroll = false;
    _scrollRevision++;
    _returnCountdownTimer?.cancel();
    _returnCountdownTimer = null;
    if (_showReturnBanner && mounted) {
      setState(() {
        _showReturnBanner = false;
      });
    } else {
      _showReturnBanner = false;
    }
  }

  double _transcriptAlignment(int index, int count) {
    if (index == 0) return 0;
    if (index == count - 1) return .85;
    if (index == count - 2) return .65;
    if (index == count - 3) return .50;
    return _useWeb ? .28 : .32;
  }

  void _followPlayback() {
    if (_isDraggingSlider ||
        _manualTranscriptScroll ||
        _showReturnBanner ||
        _activeScreen != 'player' ||
        _playerTab == 'vocab' ||
        _isInteractivePopActive) {
      return;
    }
    _queueTranscriptScroll(_activeSegIndex, _TranscriptMove.playback);
  }

  // Coalesce rapid seeks. The list publishes its row positions in its own
  // post-frame callback, so wait for the frame to finish before measuring.
  void _queueTranscriptScroll(int index,
      [_TranscriptMove move = _TranscriptMove.seek]) {
    final revision = ++_scrollRevision;
    WidgetsBinding.instance.endOfFrame.then((_) {
      if (!mounted ||
          revision != _scrollRevision ||
          !_itemScrollController.isAttached ||
          _activeScreen != 'player' ||
          _playerTab == 'vocab' ||
          _isInteractivePopActive ||
          _manualTranscriptScroll ||
          (move == _TranscriptMove.playback &&
              (_showReturnBanner || _webRestoringAnchor))) {
        return;
      }
      _scrollTranscript(index, move);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scrollTranscript(int targetIndex, _TranscriptMove move) {
    final automatic = move == _TranscriptMove.playback;
    final scrub = move == _TranscriptMove.scrub || move == _TranscriptMove.settle;
    final segs = _activeSegments;
    if (segs.isEmpty) return;
    final int totalCount = segs.length;
    final int clampedIndex = targetIndex.clamp(0, totalCount - 1);

    final positions = _itemPositionsListener.itemPositions.value;
    ItemPosition? lastPos;
    ItemPosition? targetPos;
    for (final pos in positions) {
      if (pos.index == totalCount - 1) lastPos = pos;
      if (pos.index == clampedIndex) targetPos = pos;
    }

    // 1. Apple Podcasts Specification - Natural Bottom Docking:
    // If the entire transcript has already reached the physical bottom edge (lastPos.itemTrailingEdge <= 1.01)
    // and the target sentence is already fully visible on screen, DO NOT invoke scrollTo/jumpTo!
    // Simply let the in-place highlight and sound wave marker glow without any viewport movement.
    final bool isDockedAtBottom =
        lastPos != null && lastPos.itemTrailingEdge <= 1.01;
    final bool isTargetFullyVisible = targetPos != null &&
        targetPos.itemLeadingEdge >= -0.05 &&
        targetPos.itemTrailingEdge <= 1.05;

    if (isDockedAtBottom && isTargetFullyVisible) {
      return; // Apple Podcasts Docked Mode: 0px scroll, 0 bounce, 100% visible
    }

    var targetAlignment = _transcriptAlignment(clampedIndex, totalCount);

    // 3. Dynamic Clamped Alignment if approaching bottom:
    if (lastPos != null && targetPos != null) {
      final double maxScrollUpFraction = lastPos.itemTrailingEdge - 1.0;
      if (maxScrollUpFraction >= 0) {
        final double desiredScrollUpFraction =
            targetPos.itemLeadingEdge - targetAlignment;
        if (desiredScrollUpFraction > maxScrollUpFraction) {
          // Centering further would overshoot the bottom!
          // Clamp alignment so the list glides to physical bottom (1.0) with zero overshoot.
          final double clampedAlignment =
              targetPos.itemLeadingEdge - maxScrollUpFraction;
          targetAlignment = clampedAlignment.clamp(0.0, 0.85);
        }
      }
    }

    final distance = targetPos == null
        ? 1.0
        : (targetPos.itemLeadingEdge - targetAlignment).abs();
    if (move == _TranscriptMove.immediate || MediaQuery.disableAnimationsOf(context)) {
      if (distance < .003 ||
          (clampedIndex == 0 &&
              targetPos != null &&
              targetPos.itemLeadingEdge >= 0)) {
        return;
      }
      _itemScrollController.jumpTo(
          index: clampedIndex, alignment: targetAlignment);
      return;
    }

    if (scrub && targetPos == null) {
      // A long scrollTo would cross-fade two lists over several screens.
      // Mount the distant cue close to its destination, then ease the last
      // few pixels once the row exists. A newer drag cancels that movement.
      if (move == _TranscriptMove.settle) return;
      final settle = positions.isNotEmpty &&
          clampedIndex > 0 && clampedIndex < totalCount - 3;
      if (settle) {
        targetAlignment += positions.first.index < clampedIndex ? .04 : -.04;
      }
      _itemScrollController.jumpTo(
          index: clampedIndex, alignment: targetAlignment);
      if (settle) _queueTranscriptScroll(clampedIndex, _TranscriptMove.settle);
      return;
    }

    final next = automatic ? nextTranscriptCue(segs, clampedIndex) : null;
    unawaited(_itemScrollController.scrollTo(
      index: clampedIndex,
      alignment: targetAlignment,
      curve: scrub ? Curves.easeOutCubic : TranscriptMotion.curve,
      duration: scrub
          ? const Duration(milliseconds: 160)
          : TranscriptMotion.travel(
              distance: distance,
              automatic: automatic,
              secondsUntilNext: next == null ? null : next - _currentPositionSec,
              speed: _currentSpeed,
            ),
    ));
  }

  void _beginScrub(double _) {
    _hideReturnBanner();
    if (_useWeb) _webIdleTimer?.cancel();
    // Slider supplies the old value first. Wait for the actual thumb position
    // before opening a collapsed scene or starting a scroll.
    _scrubPreview = (seconds: _currentPositionSec, index: null);
  }

  void _previewScrub(double fraction) {
    final previous = _scrubPreview;
    if (previous == null) return; // Gesture canceled or the track changed.
    final seconds = fraction * _durationSec;
    final index = _findSegmentIndexForSec(_activeSegments, seconds);
    if (previous.index == index && previous.seconds == seconds) return;
    setState(() {
      _scrubPreview = (seconds: seconds, index: index);
      if (previous.index != index) _ensureStageBoxExpandedForSegment(index);
    });
    if (previous.index != index) _queueTranscriptScroll(index, _TranscriptMove.scrub);
  }

  Future<void> _finishScrub(double fraction) async {
    _previewScrub(fraction);
    final target = _scrubPreview;
    if (target == null) return;
    setState(() {
      _scrubPreview = null;
      _currentPositionSec = target.seconds;
      _activeSegIndex = target.index!;
    });
    if (_useWeb) {
      _webTouch();
      await _web?.seek(target.seconds);
    } else {
      await _seekFromUser(
          Duration(milliseconds: (target.seconds * 1000).round()));
    }
  }

  // Flutter's Slider also emits onChangeEnd when its drag is canceled.
  // Clearing the preview first prevents that callback from seeking.
  void _cancelScrub(PointerCancelEvent _) {
    _pointerInSliderZone = false;
    if (!_isDraggingSlider) return;
    setState(() {
      _scrubPreview = null;
      _ensureStageBoxExpandedForSegment(_activeSegIndex);
    });
    if (_useWeb) _webTouch();
    _queueTranscriptScroll(_activeSegIndex, _TranscriptMove.scrub);
  }

  void _snapBackToActiveSentence() {
    _hideReturnBanner();
    _queueTranscriptScroll(_activeSegIndex);
  }

  void _onPositionTick(double sec) {
    if (!mounted || _isAudioLoading || _userSeeking ||
        _resume.aligning || !_globalPlayer.playing || !_isPlaying ||
        _globalPlayer.processingState != ProcessingState.ready ||
        !sec.isFinite || sec == _currentPositionSec) {
      return;
    }
    // A delayed event from before a seek must not move the playhead back.
    if ((_globalPlayer.position.inMilliseconds - sec * 1000).abs() > 250) return;
    _audioPulse.value = (sec * 3).floor();
    final segs = _activeSegments;
    if (segs.isEmpty) {
      setState(() => _currentPositionSec = sec);
      return;
    }

    if (_singleSentenceLoop &&
        _activeSegIndex >= 0 &&
        _activeSegIndex < segs.length) {
      final curSeg = segs[_activeSegIndex];
      if (!curSeg.isSection && sec >= curSeg.end + 0.05) {
        _globalPlayer.seek(
          Duration(milliseconds: (curSeg.start * 1000).round()),
        );
        return;
      }
    }

    final int foundIdx = _findSegmentIndexForSec(
      segs,
      sec,
      fallbackIdx: _activeSegIndex,
    );

    final changedSeg = foundIdx != _activeSegIndex;
    final posDelta = (sec - _currentPositionSec).abs();
    final minPosDelta = _activeScreen == 'player' ? 0.16 : 0.45;
    if (changedSeg || posDelta >= minPosDelta ||
        sec.floor() != _currentPositionSec.floor()) {
      setState(() {
        _currentPositionSec = sec;
        _activeSegIndex = foundIdx;
        if (changedSeg && !_isDraggingSlider) {
          _ensureStageBoxExpandedForSegment(foundIdx);
        }
      });
    } else {
      _currentPositionSec = sec;
    }

    unawaited(_saveProgressSnapshot(advanced: true));

    if (changedSeg) _followPlayback();
  }

  Future<void> _jumpToSegment(int index) async {
    final segs = _activeSegments;
    if (index < 0 || index >= segs.length) return;
    final seg = segs[index];

    _hideReturnBanner();
    final targetSec = sentenceSeekTargetSeconds(seg);
    setState(() {
      _activeSegIndex = index;
      _currentPositionSec = targetSec;
      _ensureStageBoxExpandedForSegment(index);
    });

    _queueTranscriptScroll(index);

    if (_useWeb) { await _web?.seek(targetSec); return; }
    final targetMs = (targetSec * 1000).round();
    final token = _audioLoadToken;
    await _seekFromUser(Duration(milliseconds: targetMs));
    if (mounted && token == _audioLoadToken && !_globalPlayer.playing) {
      unawaited(_safePlay());
    }
  }

  void _prevSentence() {
    final target = previousTranscriptSegmentIndex(
      _activeSegments, _activeSegIndex);
    if (target != null) _jumpToSegment(target);
  }

  void _nextSentence() {
    final target = nextTranscriptSegmentIndex(
      _activeSegments, _activeSegIndex);
    if (target != null) _jumpToSegment(target);
  }

  void _toggleSingleLoop() {
    if (_useWeb) { _web?.toggleSentenceLoop(); return; }
    setState(() {
      _singleSentenceLoop = !_singleSentenceLoop;
      if (_singleSentenceLoop) {
        _repeatCurrentEpisode = false;
      }
    });
  }

  void _toggleRepeatEpisode() {
    if (_useWeb) { _web?.toggleTrackLoop(); return; }
    setState(() {
      _repeatCurrentEpisode = !_repeatCurrentEpisode;
      if (_repeatCurrentEpisode) {
        _singleSentenceLoop = false;
      }
    });
  }

  Future<void> _setPlaybackSpeed(double speed) async {
    if (_useWeb) { await _web?.setRate(speed); return; }
    setState(() {
      _currentSpeed = speed;
    });
    await _globalPlayer.setSpeed(speed);
  }

  String _formatTime(double seconds) {
    if (seconds.isNaN || seconds < 0) return '00:00';
    final mins = seconds ~/ 60;
    final secs = (seconds % 60).floor();
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  String _formatSpeedMultiplier(double speed) {
    if (speed == speed.roundToDouble()) {
      return '${speed.toStringAsFixed(1)}x';
    }
    return '${speed}x';
  }

  @override
  void dispose() {
    _webIdleTimer?.cancel();
    _webLoadingIndicatorTimer?.cancel();
    _nativeLoadingIndicatorTimer?.cancel();
    if (!_useWeb) {
      _audioHandler.onPlay = null;
      _audioHandler.onPause = null;
      _audioHandler.onSeek = null;
      _audioHandler.onSkipToPreviousSentence = null;
      _audioHandler.onSkipToNextSentence = null;
      _resume.resetSource();
      _loadingAudio?.complete();
      _loadingAudio = null;
      ++_audioLoadToken;
    }
    _web?.onSyncCommit = null;
    _web?.onSyncLastOpened = null;
    _web?.removeListener(_syncWebPlayer);
    _web?.dispose();
    _syncEngine?.removeListener(_onSyncStateChanged);
    _playbackNotice.clear();
    _pillSyncStatus.dispose();
    if (_ownsSyncEngine) {
      _syncEngine?.dispose();
    }
    WidgetsBinding.instance.removeObserver(this);
    unawaited(
      _wakelockChannel.invokeMethod<void>(
        'setKeepScreenOn',
        {'enable': false},
      ).catchError((_) {}),
    );
    _screenTransitionController.dispose();
    _themeRevealController.dispose();
    _splashAnimationController.dispose();
    _splashRevealProgress.dispose();
    _themeSnapshot?.dispose();
    _themeSnapshot = null;
    _returnCountdownTimer?.cancel();
    _itemPositionsListener.itemPositions
        .removeListener(_onTranscriptPositionsChanged);
    _selectedFilter.dispose();
    for (final controller in _libraryControllers.values) {
      controller.dispose();
    }
    _vocabScrollController.dispose();
    _posSub?.cancel();
    _audioPulse.dispose();
    _durSub?.cancel();
    _stateSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _paletteFor(context);
    final overlayStyle = _systemOverlayFor(p);
    if (_lastOverlayStyleDark != p.isDark) {
      _lastOverlayStyleDark = p.isDark;
      SystemChrome.setSystemUIOverlayStyle(overlayStyle);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) SystemChrome.setSystemUIOverlayStyle(overlayStyle);
      });
    }

    // On cold start, keep frame 1 purely the lightweight splash overlay so iOS
    // and Android dismiss the static LaunchScreen immediately into the drawing
    // animation without building or laying out the Library/Player trees yet.
    if (!_shellMounted) {
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle,
        child: Scaffold(
          backgroundColor: p.bgWell,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _splashAnimationController,
                  builder: (context, _) {
                    return _EnglishPodAnimatedSplashOverlay(
                      controller: _splashAnimationController,
                      palette: p,
                      onSkip: () {
                        _ensureShellMounted();
                        if (_splashAnimationController.value < 0.80) {
                          _splashAnimationController.animateTo(
                            1.0,
                            duration: const Duration(milliseconds: 260),
                            curve: Curves.easeOutQuad,
                          );
                        }
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Keep the two pages stable for every tick of a drag or route animation.
    // Defer building the offscreen Player layer until the splash finishes so
    // cold-start pre-rasterization only pays for the visible Library screen.
    final library = RepaintBoundary(child: _buildCourseLibraryScreen(p));
    final Widget player = _isSplashActive || _deferPlayer
        ? const SizedBox.shrink()
        : RepaintBoundary(child: _buildImmersivePlayerScreen(p));

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: _activeScreen == 'library',
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_activeScreen == 'player') {
            _returnToLibraryScreen();
          }
        },
        child: Scaffold(
          backgroundColor: p.bgWell,
          body: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                key: _appRepaintKey,
                child: ColoredBox(
                  color: p.bgWell,
                  child: SafeArea(
                    top: false,
                    bottom: false,
                    child: AnimatedBuilder(
                      animation: _isSplashActive
                          ? Listenable.merge([
                              _screenTransitionController,
                              _splashRevealProgress,
                            ])
                          : _screenTransitionController,
                      builder: (context, _) {
                        final double navT =
                            _screenTransitionController.value.clamp(0.0, 1.0);
                        final double screenW = MediaQuery.sizeOf(context).width;
                        final bool isPlayerOffstage = navT <= 0.001 &&
                            !_isInteractivePopActive &&
                            _activeScreen == 'library';

                        final double libraryScale = _isSplashActive
                            ? 0.95 + 0.05 * _splashRevealProgress.value
                            : 1.0;

                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            // Layer 0: Permanent Course Library Screen (Screen 1)
                            // Never unmounted or remounted! Moves with iOS native -28% parallax during push/pop.
                            KeyedSubtree(
                              key: const ValueKey('layer_library'),
                              child: ExcludeSemantics(
                                excluding: _isSplashActive,
                                child: Offstage(
                                  offstage: navT >= 1,
                                  child: IgnorePointer(
                                    ignoring: _activeScreen == 'player' ||
                                        navT > 0.001 ||
                                        _isSplashActive,
                                    child: Transform.translate(
                                      offset: Offset(-0.28 * navT * screenW, 0.0),
                                      child: Transform.scale(
                                        scale: libraryScale,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            TickerMode(
                                              enabled: navT < 1,
                                              child: library,
                                            ),
                                            IgnorePointer(
                                              child: ColoredBox(
                                                color: navT <= 0.001
                                                    ? Colors.transparent
                                                    : Colors.black.withValues(
                                                        alpha: (p.isDark
                                                                ? 0.34
                                                                : 0.14) *
                                                            navT,
                                                      ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            // Layer 1: Permanent Immersive Player Screen (Screen 2)
                            // Never unmounted or remounted! Slides horizontally from x = (1 - navT) * screenW.
                            KeyedSubtree(
                              key: const ValueKey('layer_player'),
                              child: Offstage(
                                offstage: isPlayerOffstage,
                                child: IgnorePointer(
                                  ignoring: _activeScreen != 'player' ||
                                      _isInteractivePopActive ||
                                      navT < 0.999,
                                  child: Transform.translate(
                                    offset: Offset((1.0 - navT) * screenW, 0.0),
                                    child: TickerMode(
                                      enabled: !isPlayerOffstage,
                                      child: player,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              if (_themeSnapshot != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedBuilder(
                      animation: _themeRevealAnimation,
                      builder: (context, _) {
                        return CustomPaint(
                          painter: _ThemeRevealPainter(
                            image: _themeSnapshot!,
                            center: _themeRevealCenter,
                            progress:
                                _themeRevealAnimation.value.clamp(0.0, 1.0),
                            maxRadius: _themeRevealMaxRadius,
                            isForward: _themeRevealIsForward,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              if (_isSplashActive)
                Positioned.fill(
                  child: AnimatedBuilder(
                    animation: _splashAnimationController,
                    builder: (context, _) {
                      return _EnglishPodAnimatedSplashOverlay(
                        controller: _splashAnimationController,
                        palette: p,
                        onSkip: () {
                          if (_splashAnimationController.value < 0.80) {
                            _splashAnimationController.animateTo(
                              1.0,
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutQuad,
                            );
                          }
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<LessonSummary> _filteredLessonsFor(String filterKey) {
    if (filterKey == 'all') return _lessons;
    return _lessons.where((item) {
      final rec = _progressMap[item.lessonId];
      final pct = rec?.progressPct ?? 0;
      final isCompleted = rec?.isCompleted ?? false;
      final hasStarted = (rec?.hasStarted ?? false) || isCompleted || pct > 0;
      if (filterKey == 'completed') return isCompleted;
      if (filterKey == 'in_progress') return hasStarted && !isCompleted;
      return true;
    }).toList();
  }

  /// Computes the exact scroll offset in the Course Library `ListView` that places
  /// `targetLessonId` at the vertical center (`alignment: 0.5`) of `viewportHeight`.
  ///
  /// Exact geometry of the Course Library `ListView`:
  /// - Top padding: `14.0` px
  /// - Index 0 (`COURSE LIST` header): `24.0` px
  /// - Each Course Card item: `88.0` px stride (`79.0` px card height + `9.0` px bottom margin)
  /// - Bottom padding: `28.0 + bottomInset` px
  double _computeCenteredLibraryOffset({
    required String targetLessonId,
    required String filterKey,
    required double viewportHeight,
  }) {
    final filtered = _filteredLessonsFor(filterKey);
    if (filtered.isEmpty) return 0.0;
    final idx = filtered.indexWhere((l) => l.lessonId == targetLessonId);
    if (idx < 0) return 0.0;

    const double topPad = _libraryTopPadding;
    const double headerH = _libraryHeaderHeight;
    const double cardStride = _libraryRowHeight;
    const double cardBodyH = 79.0;
    final int cols = math.max(1, _lastLibraryColumns);
    final int rowCount = (filtered.length + cols - 1) ~/ cols;
    final int rowIdx = idx ~/ cols;
    final double bottomInset =
        mounted ? MediaQuery.paddingOf(context).bottom : 0.0;
    final double bottomPad = 28.0 + bottomInset;

    final double totalContentHeight =
        topPad + headerH + (rowCount * cardStride) + bottomPad;
    final double maxExtent =
        (totalContentHeight - viewportHeight).clamp(0.0, double.infinity);
    final double rawCenteredOffset = topPad +
        headerH +
        (rowIdx * cardStride) -
        ((viewportHeight - cardBodyH) / 2.0);
    return rawCenteredOffset.clamp(0.0, maxExtent);
  }

  /// iOS Full-Screen Interactive Pop Gesture Handlers (`interactiveContentPopGestureRecognizer`)
  void _onFullScreenPopDragStart(DragStartDetails details) {
    if (_activeScreen != 'player' ||
        _pointerInSliderZone ||
        _isDraggingSlider) {
      return;
    }
    _screenTransitionController.stop();
    _hideReturnBanner();
    unawaited(_saveProgressSnapshot(forceDiskFlush: true));
    // Ensure Layer 0 (Course Library) is already centered on the active episode
    // before any pixel of Layer 0 is revealed!
    if (_screenTransitionController.value >= 0.98) {
      _syncLibraryScrollWhileHidden();
    }
    setState(() {
      _isInteractivePopActive = true;
    });
  }

  void _onFullScreenPopDragUpdate(DragUpdateDetails details) {
    if (!_isInteractivePopActive ||
        _pointerInSliderZone ||
        _isDraggingSlider) {
      return;
    }
    final double screenW = MediaQuery.sizeOf(context).width;
    if (screenW <= 0.0) return;
    final double nextNavT =
        (_screenTransitionController.value - (details.delta.dx / screenW))
            .clamp(0.0, 1.0);
    _screenTransitionController.value = nextNavT;
  }

  void _onFullScreenPopDragEnd(DragEndDetails details) {
    if (!_isInteractivePopActive) {
      return;
    }
    final double vx = details.primaryVelocity ?? 0.0;
    final double popProgress =
        (1.0 - _screenTransitionController.value).clamp(0.0, 1.0);
    final bool shouldCompletePop =
        (vx > 240.0) || (popProgress >= 0.20 && vx >= -100.0);

    if (shouldCompletePop) {
      setState(() {
        _isInteractivePopActive = false;
        _activeScreen = 'library';
      });
      _screenTransitionController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 210),
        curve: _M3Motion.easeSmoothOut,
      );
      if (!_useWeb) unawaited(_alignLibrary());
      unawaited(_syncEngine?.syncNow().catchError((_) {}));
    } else {
      _screenTransitionController
          .animateTo(
            1.0,
            duration: const Duration(milliseconds: 180),
            curve: _M3Motion.easeSmoothOut,
          )
          .then((_) {
        if (!mounted) return;
        setState(() {
          _isInteractivePopActive = false;
        });
      });
    }
  }

  void _onFullScreenPopDragCancel() {
    if (!_isInteractivePopActive) {
      return;
    }
    _screenTransitionController
        .animateTo(
          1.0,
          duration: const Duration(milliseconds: 160),
          curve: _M3Motion.easeSmoothOut,
        )
        .then((_) {
      if (!mounted) return;
      setState(() {
        _isInteractivePopActive = false;
      });
    });
  }

  /// Unified Player -> Library return handler:
  /// Saves progress snapshot, ensures Layer 0 is already centered while covered at `navT == 1.0`,
  /// and smoothly slides Layer 1 out to `navT == 0.0` with zero post-animation jump or rebuild.
  void _returnToLibraryScreen() {
    _scrubPreview = null;
    _hideReturnBanner();
    unawaited(_saveProgressSnapshot(forceDiskFlush: true));
    if (_screenTransitionController.value >= 0.98) {
      _syncLibraryScrollWhileHidden();
    }

    setState(() {
      _isInteractivePopActive = false;
      _activeScreen = 'library';
    });

    _screenTransitionController.animateTo(
      0.0,
      duration: const Duration(milliseconds: 250),
      curve: _M3Motion.easeSmoothOut,
    );
    if (!_useWeb) unawaited(_alignLibrary());
    unawaited(_syncEngine?.syncNow().catchError((_) {}));
  }

  /// Positions the Course Library scroll view so the currently playing episode
  /// (`_currentLesson?.lessonId ?? _libraryLessonId`) sits at the vertical center (`alignment: 0.5`)
  /// of the scrollable viewport.
  void _centerActiveLessonInLibrary({
    bool animate = false,
    bool allowWhileOnPlayer = false,
  }) {
    if (!mounted) return;
    if (!allowWhileOnPlayer && _activeScreen != 'library') return;
    if (!_libraryScrollController.hasClients ||
        _libraryScrollController.positions.length != 1) {
      return;
    }

    final targetId = _currentLesson?.lessonId ?? _libraryLessonId;
    final filtered = _filteredLessonsFor(_libraryFilter);
    if (!filtered.any((l) => l.lessonId == targetId)) {
      return;
    }

    final pos = _libraryScrollController.position;
    final viewportH = pos.viewportDimension > 0
        ? pos.viewportDimension
        : _lastLibraryViewportHeight;
    _lastLibraryViewportHeight = viewportH;

    final rawOffset = _computeCenteredLibraryOffset(
      targetLessonId: targetId,
      filterKey: _libraryFilter,
      viewportHeight: viewportH,
    );
    final targetOffset = rawOffset.clamp(0.0, pos.maxScrollExtent);

    if ((pos.pixels - targetOffset).abs() <= 0.5) return;

    if (animate) {
      _libraryScrollController.animateTo(
        targetOffset,
        duration: _M3Motion.durFast,
        curve: _M3Motion.easeSmoothOut,
      );
    } else {
      _libraryScrollController.jumpTo(targetOffset);
    }
  }

  // ===========================================================================
  // SCREEN 1: COURSE LIBRARY (EDGE-TO-EDGE GRADIENT TOP DECK + RECESSED WELL)
  // ===========================================================================

  Future<void> _showInstalledVersion() async {
    String? version;
    try {
      version = await _wakelockChannel.invokeMethod<String>('installedAppVersion');
    } on PlatformException catch (error) {
      debugPrint('Could not read app version: ${error.code}');
    } on MissingPluginException {
      debugPrint('Missing app version channel');
    }
    if (!mounted) return;
    _playbackNotice.show(context,
        version == null ? 'Version unavailable' : 'EnglishPod $version',
        dark: _isDarkTheme);
  }

  Widget _buildCourseLibraryScreen(AppPalette p) {
    final topInset = MediaQuery.of(context).padding.top;
    final double deckSidePad =
        (_useWeb && MediaQuery.sizeOf(context).width >= 1000.0) ? 20.0 : 18.0;
    final completedCount = _progressMap.values
        .where((r) => r.isCompleted)
        .length;

    final topDeck = Container(
          padding: EdgeInsets.fromLTRB(
              deckSidePad, topInset + 10, deckSidePad, 14),
          decoration: BoxDecoration(
            color: p.deckBg,
            gradient: RadialGradient(
              center: const Alignment(0.0, -1.0),
              radius: 1.35,
              colors: p.deckGradientColors,
              stops: const [0.0, 0.58, 1.0],
            ),
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(26),
            ),
            border: Border(
              bottom: BorderSide(color: p.deckBorder, width: 1.0),
            ),
            boxShadow: [
              BoxShadow(
                color: p.isDark
                    ? const Color(0xAD000000)
                    : const Color(0x1A141413),
                blurRadius: 28,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LayoutBuilder(
                builder: (context, headerConstraints) {
                  final titleBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        onLongPress: !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
                            ? _showInstalledVersion
                            : null,
                        child: Text(
                          'EnglishPod',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.6,
                            color: p.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_lessons.length} Lessons',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: p.textPassed,
                        ),
                      ),
                    ],
                  );
                  final actionsRow = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildThemeToggleButton(p),
                      const SizedBox(width: 8),
                      ValueListenableBuilder<SyncStatus>(
                        valueListenable: _pillSyncStatus,
                        builder: (context, status, _) => SyncProgressPill(
                          key: _syncProgressPillKey,
                          completedCount: completedCount,
                          totalCount: _lessons.length,
                          syncStatus: status,
                          tokens: _syncTokensFor(p),
                          onTap: () => unawaited(_openSyncModal(p)),
                        ),
                      ),
                    ],
                  );
                  if (headerConstraints.maxWidth < 330) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        titleBlock,
                        const SizedBox(height: 10),
                        actionsRow,
                      ],
                    );
                  }
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(child: titleBlock),
                      const SizedBox(width: 8),
                      actionsRow,
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              _buildPinnedTopLiveCard(p),
              const SizedBox(height: 12),
              ValueListenableBuilder<String>(
                valueListenable: _selectedFilter,
                builder: (context, filter, _) => _buildFilterPillsRow(p, filter),
              ),
            ],
          ),
        );

    final listViewport = ValueListenableBuilder<String>(
            valueListenable: _selectedFilter,
            builder: (context, filter, _) {
              final filteredLessons = _filteredLessonsFor(filter);
              final scroll = _libraryControllers[filter]!;
              return LayoutBuilder(builder: (context, constraints) {
                if (constraints.maxHeight > 100) {
                  _lastLibraryViewportHeight = constraints.maxHeight;
                }
                final int cols =
                    (_useWeb && constraints.maxWidth >= 700.0) ? 2 : 1;
                _lastLibraryColumns = cols;
                final double listSidePad =
                    (_useWeb && constraints.maxWidth >= 1000.0) ? 20.0 : 16.0;
                final int rowCount =
                    (filteredLessons.length + cols - 1) ~/ cols;
                Widget card(int index) =>
                    _buildCourseCard(filteredLessons[index], p);

                final bottomPad = 28 + MediaQuery.paddingOf(context).bottom;
                if (scroll is _WebLibraryController) {
                  scroll.columns = cols;
                  final contentHeight = _libraryTopPadding + _libraryHeaderHeight +
                      rowCount * _libraryRowHeight + bottomPad;
                  scroll.maxOffset = math.max(0.0, contentHeight - constraints.maxHeight);
                }
                final list = RawScrollbar(
                  // A column change needs the remapped offset in its first frame.
                  key: _useWeb ? ValueKey(cols) : null,
                  controller: scroll,
                  thumbColor: p.scrollbarThumb,
                  radius: const Radius.circular(9999),
                  thickness: 4,
                  padding: const EdgeInsets.only(right: 2),
                  child: filteredLessons.isEmpty
                      ? Center(
                          key: ValueKey('empty_$filter'),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                  filter == 'completed'
                                      ? Icons.task_alt_rounded
                                      : Icons.headphones_rounded,
                                  color: p.accent,
                                  size: 34),
                              const SizedBox(height: 12),
                              Text('No lessons in this filter yet.',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: p.textPassed)),
                              TextButton(
                                onPressed: () => _selectFilter('all'),
                                child: Text('Browse all lessons',
                                    style: TextStyle(color: p.accent)),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          key: const ValueKey<String>('course_list_view'),
                          controller: scroll,
                          padding: EdgeInsets.fromLTRB(
                            listSidePad,
                            _libraryTopPadding,
                            listSidePad,
                            bottomPad,
                          ),
                          // Jump directly to the stored viewport instead of
                          // building and laying out every intervening lesson.
                          itemExtentBuilder: (index, _) => index == 0
                              ? _libraryHeaderHeight
                              : _libraryRowHeight,
                          scrollCacheExtent: isHarmonyHost
                              ? const ScrollCacheExtent.pixels(_libraryRowHeight)
                              : null,
                          addAutomaticKeepAlives: false,
                          itemCount: rowCount + 1,
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              return SizedBox(
                                height: _libraryHeaderHeight,
                                child: Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(4, 0, 4, 8),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'COURSE LIST',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.8,
                                          color: p.textPassed,
                                        ),
                                      ),
                                      Flexible(
                                        child: Text(
                                          'SCROLL TO BROWSE ↓',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.end,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.8,
                                            color: p.textPassed,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }
                            if (cols == 1) {
                              return card(index - 1);
                            }
                            final int firstIdx = (index - 1) * 2;
                            final int secondIdx = firstIdx + 1;
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: card(firstIdx),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: secondIdx < filteredLessons.length
                                      ? card(secondIdx)
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            );
                          },
                        ),
                );
                return LibraryFilterTransition(
                  index: _filterIndexFor(filter),
                  enabled: _activeScreen == 'library' &&
                      !MediaQuery.disableAnimationsOf(context),
                  empty: filteredLessons.isEmpty,
                  child: list,
                );
              });
            },
          );

    final content = LayoutBuilder(
      builder: (context, outerConstraints) {
        final isLandscapeCompact =
            outerConstraints.maxWidth > outerConstraints.maxHeight &&
                outerConstraints.maxHeight < 520;
        if (isLandscapeCompact) {
          final leftWidth = (outerConstraints.maxWidth * 0.44).clamp(280.0, 420.0);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: leftWidth,
                child: SingleChildScrollView(
                  child: topDeck,
                ),
              ),
              Expanded(child: listViewport),
            ],
          );
        }
        return Column(
          children: [
            topDeck,
            Expanded(child: listViewport),
          ],
        );
      },
    );
    return ColoredBox(
      key: const ValueKey('screen_library'),
      color: p.bgWell,
      child: isHarmonyHost
          ? Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: 8,
                  top: 8,
                  width: 104,
                  height: 64,
                  child: HarmonySheetWarmup(background: p.bgWell),
                ),
                content,
              ],
            )
          : content,
    );
  }

  int _libraryPercent(String lessonId) {
    // The saved remote position can change while the local session is still
    // playing. Keep both library surfaces on the same clock until it pauses.
    final live = !_useWeb && _isPlaying && _currentTrack == 'pb' &&
        _currentLesson?.lessonId == lessonId && !_isAudioLoading;
    return libraryPodcastPercent(
      savedPercent: _progressMap[lessonId]?.progressPct ?? 0,
      liveSeconds: live ? _currentPositionSec : null,
      durationSeconds: _durationSec,
    );
  }

  Widget _buildPinnedTopLiveCard(AppPalette p) {
    final lesson = _currentLesson;
    LessonSummary? summary;
    for (final l in _lessons) {
      if (l.lessonId == _libraryLessonId) {
        summary = l;
        break;
      }
    }
    summary ??= _lessons.isNotEmpty ? _lessons.first : null;
    if (summary == null && lesson == null) return const SizedBox.shrink();

    final lessonId = lesson?.lessonId ?? summary!.lessonId;
    final lessonNum = lesson?.lessonNumber ?? summary!.lessonNumber;
    final lessonTitle = lesson?.title ?? summary!.title;
    final showSavedPodcast = _currentTrack == 'dg' && (_useWeb || !_isPlaying);
    final trackLabel = _currentTrack == 'dg' && !showSavedPodcast ? 'DIALOGUE' : 'PODCAST';

    final currentRec = _progressMap[lessonId];
    final int currentPct = _libraryPercent(lessonId);
    final bool isCurrentDone = currentRec?.isCompleted ?? false;
    final bool hasCurrentStarted =
        (currentRec?.hasStarted ?? false) || isCurrentDone || currentPct > 0;

    final showPending = !_useWeb && !_isPlaying && _activeScreen == 'library' &&
        _resume.pendingMs != null && !_userSeeking;
    final cardPosition = showSavedPodcast ? currentRec?.pbPosSec ?? 0.0
        : (showPending ? _resume.pendingMs! / 1000 : _currentPositionSec);
    final cardDuration = showSavedPodcast
        ? currentRec?.pbDurSec ?? 0.0
        : _durationSec;
    final totalLabel = !_useWeb && (cardDuration <= 1 || cardDuration < cardPosition)
        ? '--:--'
        : _formatTime(cardDuration);

    final double liveProgress = _useWeb ? (cardDuration > 0 ? (cardPosition / cardDuration).clamp(0.0,1.0) : 0.0) : (isCurrentDone && currentPct >= 95 && !_isPlaying)
        ? 1.0
        : ((cardDuration > 1.0)
            ? (cardPosition / cardDuration).clamp(0.0, 1.0)
            : (currentPct / 100.0).clamp(0.0, 1.0));
    final pbSegments = lesson?.pbSegments ?? <TranscriptSegment>[];
    final pbIndex = _findSegmentIndexForSec(pbSegments, cardPosition);
    final rawLiveSentence = (showSavedPodcast || showPending) && pbSegments.isNotEmpty
        ? '"${pbSegments[pbIndex.clamp(0,pbSegments.length-1)].text.trim()}"'
        : _currentLiveSentenceText;
    final liveSentence = _truncateAtWordBoundary(rawLiveSentence, 88);

    String liveHeaderBadge;
    if (isCurrentDone) {
      liveHeaderBadge =
          currentPct >= 95 ? 'LESSON COMPLETED' : 'REPLAYING LESSON';
    } else if (hasCurrentStarted) {
      liveHeaderBadge = 'CONTINUE LISTENING';
    } else {
      liveHeaderBadge = 'START LISTENING';
    }

    final bool isPlayedBefore =
        isCurrentDone || hasCurrentStarted || currentPct > 0 || _currentPositionSec > 0.5;
    final String trackTimeLabel =
        '$trackLabel · ${_formatTime(cardPosition)} / $totalLabel';

    final card = _HoldToReplayTopLiveCard(
      key: ValueKey('top_live_card_$lessonId'),
      palette: p,
      lessonNum: lessonNum,
      lessonTitle: lessonTitle,
      trackTimeLabel: trackTimeLabel,
      liveHeaderBadge: liveHeaderBadge,
      liveSentence: liveSentence,
      liveProgress: liveProgress,
      audioPulse: _showAudioPulse && _activeScreen == 'library' ? _audioPulse : null,
      isPlaying: _isPlaying && (!_useWeb || _currentTrack == 'pb'),
      playActionOnly: _useWeb,
      isPlayedBefore: isPlayedBefore,
      onCardTap: () => _openLessonFromLibrary(
        lessonId,
        autoPlayIfPaused: false,
        resume: true,
      ),
      onPlayPauseTap: () => _onTransportTap(webResumeId: _useWeb ? lessonId : null),
      onConfirmReplay: () => _openLessonFromLibrary(
        lessonId,
        autoPlayIfPaused: true,
        startFromBeginning: true,
      ),
    );
    return _useWeb ? Semantics(label: 'Continue listening · Podcast', button: true, child: card) : card;
  }

  void _selectFilter(String filter) {
    if (_libraryFilter == filter) {
      // Re-tap on any already-selected filter pill → re-center active lesson if present in this filter
      _centerActiveLessonInLibrary(animate: true);
      return;
    }
    // Finish a fling at the visible position before PageStorage saves it.
    // Never jump the old list to the *new* filter's offset during its exit.
    final scroll = _libraryScrollController;
    if (scroll.hasClients && scroll.position.isScrollingNotifier.value) {
      scroll.jumpTo(scroll.offset);
    }
    _selectedFilter.value = filter;
  }

  /// P16 — Sliding Active Pill Indicator (`transitions.dev`) for Course Library Filter Bar
  Widget _buildFilterPillsRow(AppPalette p, String filter) {
    final filters = [
      ('all', 'All (${_lessons.length})'),
      ('in_progress', 'In Progress'),
      ('completed', 'Completed'),
    ];
    final int activeIdx = _filterIndexFor(filter);
    const double chipHeight = 30.0;

    return LayoutBuilder(builder: (context, constraints) {
      final chipWidth = math.min(98.0, math.max(0.0, (constraints.maxWidth - 8) / filters.length));
      return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.surfaceInset,
        borderRadius: BorderRadius.circular(9999),
        border: Border.all(color: p.border, width: 0.8),
      ),
      child: SizedBox(
        width: chipWidth * filters.length,
        height: chipHeight,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            AnimatedPositioned(
              duration: _M3Motion.durFast,
              curve: _M3Motion.easeSmoothOut,
              left: activeIdx * chipWidth,
              top: 0,
              width: chipWidth,
              height: chipHeight,
              child: Container(
                decoration: BoxDecoration(
                  color: p.accent,
                  borderRadius: BorderRadius.circular(9999),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: filters.map((f) {
                final isSelected = filter == f.$1;
                return _M3TactileScale(
                  pressedScale: 0.95,
                  onTap: () => _selectFilter(f.$1),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: SizedBox(
                      width: chipWidth,
                      height: chipHeight,
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: _M3Motion.durFast,
                          curve: _M3Motion.easeSmoothOut,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.15,
                            fontWeight: FontWeight.w700,
                            color: isSelected ? p.accentFg : p.textPassed,
                          ),
                          child: Text(
                            f.$2,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            textHeightBehavior: const TextHeightBehavior(
                              applyHeightToFirstAscent: false,
                              applyHeightToLastDescent: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
      );
    });
  }

  String _truncateAtWordBoundary(String text, int maxChars) {
    final trimmed = text.trim();
    if (trimmed.length <= maxChars) return trimmed;
    final slice = trimmed.substring(0, maxChars);
    final lastSpace = slice.lastIndexOf(RegExp(r'\s'));
    if (lastSpace > maxChars * 0.5) {
      return '${slice.substring(0, lastSpace).trimRight()}…';
    }
    return '${slice.trimRight()}…';
  }

  Widget _buildCourseCard(
    LessonSummary item,
    AppPalette p,
  ) {
    final rec = _progressMap[item.lessonId];
    // Real-time progressPct is bound strictly to Podcast ('pb'),
    // while `isDone` reflects permanent lesson completion (`isCompleted`),
    // and `hasStarted` ensures any opened/restarted uncompleted lesson at 0% shows `Resume 0%`
    // while completed lessons at 0% show `Replay 0%` (never reverting to `New`).
    final pct = _libraryPercent(item.lessonId);
    final isDone = rec?.isCompleted ?? false;
    final hasStarted = (rec?.hasStarted ?? false) || isDone || pct > 0;
    final isCurrent = item.lessonId == _libraryLessonId;

    String statusLabel = 'New';
    double displayBarValue = (pct / 100.0).clamp(0.0, 1.0);
    if (isDone) {
      if (pct >= 95) {
        statusLabel = 'Done 100%';
        displayBarValue = 1.0;
      } else if (pct > 0) {
        statusLabel = 'Replay $pct%';
      } else {
        statusLabel = 'Replay 0%';
      }
    } else if (pct > 0) {
      statusLabel = 'Resume $pct%';
    } else if (hasStarted) {
      statusLabel = 'Resume 0%';
    }

    final bool highlightStatusPill = isDone || hasStarted || pct > 0;

    final card = _HoldToReplayCourseCard(
      key: ValueKey('course_card_${item.lessonId}'),
      item: item,
      palette: p,
      isDone: isDone,
      isCurrent: isCurrent,
      highlightStatusPill: highlightStatusPill,
      statusLabel: statusLabel,
      displayBarValue: displayBarValue,
      onTap: () => _openLessonFromLibrary(
        item.lessonId,
        autoPlayIfPaused: !_useWeb,
      ),
      onConfirmReplay: () => _openLessonFromLibrary(
        item.lessonId,
        autoPlayIfPaused: true,
        startFromBeginning: true,
      ),
    );
    return _useWeb ? Semantics(button: true, label: 'Open lesson ${item.lessonId} · Podcast', child: card) : card;
  }

  // ===========================================================================
  // SCREEN 2: UNIFIED [Podcast | Dialogue | Vocab] PLAYER
  // ===========================================================================

  Widget _buildImmersivePlayerScreen(AppPalette p) {
    final lesson = _currentLesson;
    if (_useWeb) return _buildWebPlayer(p);
    return ColoredBox(
      key: const ValueKey('screen_player'),
      color: p.bgWell,
      child: Column(
        children: [
          Expanded(
            child: RawGestureDetector(
              behavior: HitTestBehavior.translucent,
              gestures: <Type, GestureRecognizerFactory>{
                _RightwardPopDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                        _RightwardPopDragGestureRecognizer>(
                  () => _RightwardPopDragGestureRecognizer(
                    debugOwner: this,
                  ),
                  (_RightwardPopDragGestureRecognizer instance) {
                    instance
                      ..onStart = _onFullScreenPopDragStart
                      ..onUpdate = _onFullScreenPopDragUpdate
                      ..onEnd = _onFullScreenPopDragEnd
                      ..onCancel = _onFullScreenPopDragCancel;
                  },
                ),
              },
              child: Column(
                children: [
                  _buildPlayerTopBar(p),
                  Expanded(
                    child: _audioLoadFailed
                        ? Center(
                            key: const ValueKey('native_audio_error'),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.error_outline_rounded,
                                    size: 40,
                                    color: p.accent,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    'Unable to load audio',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Check your connection or return to the library and try again.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.4,
                                      color: p.textPassed,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 8,
                                    alignment: WrapAlignment.center,
                                    children: [
                                      FilledButton.icon(
                                        key: const ValueKey('native_audio_retry_btn'),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: p.accent,
                                          foregroundColor: p.accentFg,
                                          minimumSize: const Size(120, 44),
                                        ),
                                        onPressed: () {
                                          final target = _currentLesson?.lessonId ?? _libraryLessonId;
                                          setState(() => _audioLoadFailed = false);
                                          unawaited(_loadLesson(
                                            target,
                                            track: _currentTrack,
                                            autoPlay: true,
                                            resumeSavedPosition: true,
                                          ));
                                        },
                                        icon: const Icon(Icons.refresh_rounded, size: 18),
                                        label: const Text('Retry'),
                                      ),
                                      OutlinedButton.icon(
                                        key: const ValueKey('native_audio_back_btn'),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: p.textPrimary,
                                          side: BorderSide(color: p.metroOutline),
                                          minimumSize: const Size(140, 44),
                                        ),
                                        onPressed: _returnToLibraryScreen,
                                        icon: const Icon(Icons.arrow_back_rounded, size: 18),
                                        label: const Text('Back to Library'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          )
                        : lesson == null
                            ? Center(
                                child: CircularProgressIndicator(color: p.accent),
                              )
                            : _buildTranscriptBody(p),
                  ),
                ],
              ),
            ),
          ),
          // Option 1: Full-Width Docked Locate Banner Bar (`Return ↑ (5s)`) with P22 Toast Motion
          _buildFullWidthReturnBanner(p),
          // Metrolist Bottom Player Control Dock
          _buildMetrolistBottomDock(p),
        ],
      ),
    );
  }

  Widget _buildTranscriptBody(AppPalette p) {
    final lesson = _currentLesson!;
    final segs = _activeSegments;
    final stageGroups = _playerTab == 'vocab'
        ? const <_StageGroupInfo?>[]
        : _computeStageGroups(segs, _currentTrack);
    final clampedInitialIdx =
        segs.isEmpty ? 0 : _displaySegment.clamp(0, segs.length - 1);
    return EpPageSideBySide(
      page: (lesson.lessonId, _playerTab),
      forward: _tabSlideDirection > 0,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      blur: false,
      child: _playerTab == 'vocab'
          ? KeyedSubtree(
              key: ValueKey('tab_vocab_${lesson.lessonId}'),
              child: _buildInlineVocabularyTab(lesson, p),
            )
          : KeyedSubtree(
              key: ValueKey('tab_transcript_${lesson.lessonId}_$_currentTrack'),
              child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) {
                    final edge =
                        (20 / math.max(1.0, bounds.height)).clamp(0.0, .12);
                    return LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: const [
                          Colors.transparent,
                          Colors.white,
                          Colors.white,
                          Colors.transparent
                        ],
                        stops: [
                          0,
                          edge,
                          1 - edge,
                          1
                        ]).createShader(bounds);
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onTranscriptScroll,
                    child: Listener(
                        onPointerSignal: (_) {
                          if (_useWeb) _beginTranscriptReading();
                        },
                        child: ScrollablePositionedList.builder(
                          itemScrollController: _itemScrollController,
                          itemPositionsListener: _itemPositionsListener,
                          initialScrollIndex: clampedInitialIdx,
                          initialAlignment: _transcriptAlignment(clampedInitialIdx, segs.length),
                          padding: _useWeb
                              ? _webTranscriptPadding
                              : const EdgeInsets.fromLTRB(18, 16, 18, 6),
                          itemCount: segs.length,
                          itemBuilder: (context, index) {
                            final seg = segs[index];
                            final stageInfo = index < stageGroups.length
                                ? stageGroups[index]
                                : null;
                            final isActive = index == _displaySegment;

                            final Widget itemWidget = _buildTranscriptItem(
                              seg: seg,
                              index: index,
                              isActive: isActive,
                              stageInfo: stageInfo,
                              p: p,
                            );

                            if (index == 0 && !(_useWeb && _webWide)) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _buildLessonInlineHeader(lesson, p),
                                  itemWidget,
                                ],
                              );
                            }
                            return itemWidget;
                          },
                        )),
                  )),
            ),
    );
  }

  /// Unified Top Bar: `[← Library]` on the left + `[Podcast | Dialogue | Vocab]` capsule on the right.
  /// Uses `transitions.dev` P16 Sliding Active Pill Indicator + animated theme-accent underline
  /// when an audio source (`Podcast` or `Dialogue`) is active in the background while viewing `Vocab`.
  Widget _buildPlayerTopBar(AppPalette p) {
    final topInset = MediaQuery.of(context).padding.top;
    final compact = MediaQuery.sizeOf(context).width < 390;
    final int activeTabIdx = _tabIndexFor(_playerTab);
    final double tabWidth = MediaQuery.sizeOf(context).width < 420 ? 70.0 : 76.0;
    const double tabHeight = 30.0;

    return Container(
      padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 10),
        decoration: BoxDecoration(
          color: p.deckBg,
          gradient: RadialGradient(
            center: const Alignment(0.0, -1.0),
            radius: 1.35,
            colors: p.deckGradientColors,
            stops: const [0.0, 0.58, 1.0],
          ),
          border: Border(bottom: BorderSide(color: p.deckBorder)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // Left: Back to Course Library with tactile M3 scale & Dynamic Island optical padding
            _M3TactileScale(
              pressedScale: 0.93,
              feedback: _TactileFeedback.onConfirmedTap,
              hapticOnTap: false,
              onTap: _returnToLibraryScreen,
              child: Container(
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.surface2,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: OpticalCapsuleContent(
                  height: 36,
                  fontSize: 12.5,
                  leading: Icon(Icons.arrow_back_rounded,
                      size: 16, color: p.textPrimary),
                  leadingKind: OpticalCapsuleAdornment.icon,
                  leadingSize: 16.0,
                  leadingOpticalOffset: compact
                      ? Offset.zero
                      : const Offset(-0.5, 0.0),
                  label: compact
                      ? null
                      : OpticalCapsuleLabel(
                          'Library',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: p.textPrimary,
                          ),
                        ),
                ),
              ),
            ),

            // Right: 3-in-1 Segmented Capsule [Podcast | Dialogue | Vocab] with P16 Sliding Pill
            Container(
              height: 36,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: p.surface2,
                borderRadius: BorderRadius.circular(9999),
              ),
              child: Stack(
                children: [
                  // P16 Sliding Active Pill Indicator (`transitions.dev`)
                  AnimatedPositioned(
                    duration: _M3Motion.durFast,
                    curve: _M3Motion.easeSmoothOut,
                    left: activeTabIdx * tabWidth,
                    top: 0,
                    width: tabWidth,
                    height: tabHeight,
                    child: Container(
                      decoration: BoxDecoration(
                        color: p.accent,
                        borderRadius: BorderRadius.circular(9999),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildTopTabChip('pb', 'Podcast', p),
                      _buildTopTabChip('dg', 'Dialogue', p),
                      _buildTopTabChip('vocab', 'Vocab', p),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

  Widget _buildTopTabChip(String tabKey, String label, AppPalette p) {
    final double chipWidth = MediaQuery.sizeOf(context).width < 420 ? 70.0 : 76.0;
    final bool isSelectedView = _playerTab == tabKey;
    final bool isPlayingAudioSource =
        (tabKey == 'pb' || tabKey == 'dg') && _currentTrack == tabKey;
    final bool showUnselectedUnderline =
        !isSelectedView && isPlayingAudioSource;

    final chip = _M3TactileScale(
      pressedScale: 0.94,
      feedback: _TactileFeedback.onConfirmedTap,
      onTap: () async {
        if (_useWeb) {
          _webTouch();
          _tabSlideDirection = _tabIndexFor(tabKey) >= _tabIndexFor(_playerTab) ? 1 : -1;
          await _web?.switchTrack(tabKey);
          return;
        }
        if (_playerTab == tabKey) return;
        _hideReturnBanner();

        final int oldIdx = _tabIndexFor(_playerTab);
        final int newIdx = _tabIndexFor(tabKey);
        final int dir = newIdx >= oldIdx ? 1 : -1;

        // 1. Clicking 'Vocab': switch view only, do NOT interrupt or reload audio!
        if (tabKey == 'vocab') {
          await _saveProgressSnapshot(forceDiskFlush: false);
          _resetTranscriptScrollController();
          setState(() {
            _tabSlideDirection = dir;
            _playerTab = 'vocab';
          });
          return;
        }

        // 2. Clicking 'Podcast' ('pb') or 'Dialogue' ('dg'):
        // If this track is ALREADY the active audio source (e.g. returning from 'vocab' to 'pb'),
        // Keep the audio playing. The newly mounted list starts at the active sentence.
        if (_currentTrack == tabKey) {
          _resetTranscriptScrollController();
          setState(() {
            _tabSlideDirection = dir;
            _playerTab = tabKey;
          });
          return;
        }

        // 3. Switching audio source between 'pb' and 'dg':
        // Save the outgoing track's exact position first (if not currently loading)
        await _saveProgressSnapshot(forceDiskFlush: true);

        final lesson = _currentLesson;
        final lid = lesson?.lessonId;
        final rec = lid != null ? _progressMap[lid] : null;
        final double savedSec = rec == null
            ? 0.0
            : (tabKey == 'dg' ? rec.dgPosSec : rec.pbPosSec);
        final int savedSegIdx = rec == null
            ? 0
            : (tabKey == 'dg' ? rec.dgSegIdx : rec.pbSegIdx);

        _singleSentenceLoop = false;
        _resetTranscriptScrollController();
        setState(() {
          _tabSlideDirection = dir;
          _playerTab = tabKey;
          _currentTrack = tabKey;
        });

        await _loadTrackAudio(
          tabKey,
          autoPlay: _isPlaying,
          initialSeekSec: savedSec,
          initialSegIndex: savedSegIdx,
        );
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: SizedBox(
          width: chipWidth,
          height: 30,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedDefaultTextStyle(
                duration: _M3Motion.durFast,
                curve: _M3Motion.easeSmoothOut,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isSelectedView
                      ? p.accentFg
                      : (isPlayingAudioSource ? p.textPrimary : p.textPassed),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label, maxLines: 1, softWrap: false),
                  ),
                ),
              ),
            // Theme-colored underline when unselected & active audio source;
            // smoothly shrinks/covered when selected pill glides over it!
            Positioned(
              bottom: 3.5,
              child: AnimatedContainer(
                duration: _M3Motion.durFast,
                curve: _M3Motion.easeSmoothOut,
                width: showUnselectedUnderline ? 42.0 : 0.0,
                height: 2.2,
                decoration: BoxDecoration(
                  color: showUnselectedUnderline
                      ? p.accent
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(9999),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
    return _useWeb ? Semantics(button: true, selected: isSelectedView, label: label, excludeSemantics: true, onTap: () { _webTouch(); unawaited(_web?.switchTrack(tabKey)); }, child: chip) : chip;
  }

  Widget _buildLessonInlineHeader(LessonDetail lesson, AppPalette p) {
    final trackTag = _currentTrack == 'dg' ? 'DIALOGUE TRACK' : 'PODCAST TRACK';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'LESSON ${lesson.lessonNumber.toString().padLeft(2, '0')} · ${lesson.level.toUpperCase()} · $trackTag',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: p.accent,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            lesson.title,
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              color: p.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  /// Keep each sentence at its own list index for playback and scrub previews.
  Widget _buildTranscriptItem({
    required TranscriptSegment seg,
    required int index,
    required bool isActive,
    required _StageGroupInfo? stageInfo,
    required AppPalette p,
  }) {
    Widget sentence() {
      final text = _buildSentenceInnerContent(seg, index, isActive, stageInfo, p);
      return _M3TactileScale(
        pressedScale: 0.985,
        feedback: _TactileFeedback.none,
        onTap: () => _jumpToSegment(index),
        child: stageInfo == null
            ? Padding(padding: const EdgeInsets.only(bottom: 18), child: text)
            : text,
      );
    }

    if (stageInfo == null) return sentence();

    // Only examples can collapse. The outer corners belong to the frame,
    // outside the examples' size animation.
    final first = stageInfo.isFirstInBox;
    final last = stageInfo.isLastInBox;
    final dialogue = stageInfo.isDialogue;
    final collapsed =
        !dialogue && _collapsedStageBoxIds.contains(stageInfo.boxGroupId);
    const corner = Radius.circular(20);
    final side = dialogue ? 12.0 : 15.0;
    final content = collapsed || seg.isSection
        ? const SizedBox.shrink()
        : Padding(
            padding: EdgeInsets.only(
                top: first && !dialogue ? 10 : 6, bottom: last ? 0 : 6),
            child: sentence(),
          );
    final edge = BorderSide(color: p.stageBoxBorder);
    return Container(
      margin: EdgeInsets.only(top: first ? 6 : 0, bottom: last ? 20 : 0),
      constraints: last ? const BoxConstraints(minHeight: 20) : null,
      padding: EdgeInsets.fromLTRB(
          side, first ? (dialogue ? 14 : 13) : 0, side, last ? 14 : 0),
      decoration: BoxDecoration(
        color: dialogue ? p.textPrimary.withValues(alpha: .031) : p.stageBoxBg,
        borderRadius: BorderRadius.vertical(
          top: first ? corner : Radius.zero,
          bottom: last ? corner : Radius.zero,
        ),
        border: dialogue
            ? null
            : Border(
                top: first ? edge : BorderSide.none,
                left: edge,
                right: edge,
                bottom: last ? edge : BorderSide.none,
              ),
      ),
      child: Column(
        // Keep the line width fixed while AnimatedSize reveals its height.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (dialogue && (first || seg.isSection))
            Semantics(
              container: true,
              header: true,
              child: _buildStageBadgeLabel(
                stageInfo.badgeText,
                color: p.textPrimary.withValues(alpha: .64),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.35,
                letterSpacing: .6,
              ),
            )
          else if (first)
            _buildExamplesHeader(
              index: index,
              boxGroupId: stageInfo.boxGroupId,
              badgeText: stageInfo.badgeText,
              isCollapsed: collapsed,
              p: p,
            ),
          if (dialogue || MediaQuery.disableAnimationsOf(context))
            content
          else
            AnimatedSize(
              key: ValueKey(_stageLayoutRevision),
              duration: _M3Motion.durFast,
              curve: _M3Motion.easeSmoothOut,
              alignment: Alignment.topCenter,
              child: content,
            ),
        ],
      ),
    );
  }

  Widget _buildStageBadgeLabel(
    String badgeText, {
    required Color color,
    required double fontSize,
    required FontWeight fontWeight,
    double? height,
    double letterSpacing = 0.6,
  }) {
    final style = TextStyle(
      color: color,
      fontSize: fontSize,
      fontWeight: fontWeight,
      height: height,
      letterSpacing: letterSpacing,
    );
    if (!kIsWeb) {
      return Text(badgeText, style: style);
    }
    IconData? icon;
    String label = badgeText;
    if (badgeText.startsWith('🎭 ')) {
      icon = Icons.theater_comedy_outlined;
      label = badgeText.substring(3);
    } else if (badgeText.startsWith('📌 ')) {
      icon = Icons.push_pin_outlined;
      label = badgeText.substring(3);
    } else if (badgeText.startsWith('💡 ')) {
      icon = Icons.lightbulb_outline_rounded;
      label = badgeText.substring(3);
    }
    if (icon == null) {
      return Text(badgeText, style: style);
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: fontSize + 1.5, color: color),
        const SizedBox(width: 5),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
      ],
    );
  }

  Widget _buildExamplesHeader({
    required int index,
    required int boxGroupId,
    required String badgeText,
    required bool isCollapsed,
    required AppPalette p,
  }) {
    return _M3TactileScale(
      pressedScale: 0.98,
      feedback: _TactileFeedback.none,
      onTap: () async {
        // Rows before the list anchor grow upwards. Anchor this header in
        // place before changing row heights, or it can move off screen.
        if (_itemScrollController.isAttached) {
          for (final item in _itemPositionsListener.itemPositions.value) {
            if (item.index != index) continue;
            final segments = _activeSegments;
            _itemScrollController.jumpTo(
              index: index,
              alignment: index == 0 ? 0 : item.itemLeadingEdge.clamp(0.0, 1.0),
            );
            // Let rows move between slivers before starting AnimatedSize.
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted ||
                _activeScreen != 'player' ||
                _playerTab == 'vocab' ||
                _activeSegments != segments) {
              return;
            }
            break;
          }
        }
        setState(() {
          if (_collapsedStageBoxIds.contains(boxGroupId)) {
            _collapsedStageBoxIds.remove(boxGroupId);
          } else {
            _collapsedStageBoxIds.add(boxGroupId);
          }
        });
      },
      child: AnimatedContainer(
        duration: _M3Motion.durFast,
        curve: _M3Motion.easeSmoothOut,
        padding: EdgeInsets.only(bottom: isCollapsed ? 2 : 9),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: isCollapsed ? Colors.transparent : p.border,
            ),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Container(
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  borderRadius: BorderRadius.circular(9999),
                ),
                child: OpticalCapsuleContent(
                  height: 20,
                  fontSize: 10.5,
                  leading: kIsWeb && badgeText.startsWith('💡 ')
                      ? Icon(Icons.lightbulb_outline_rounded, size: 12, color: p.accent)
                      : null,
                  leadingKind: kIsWeb && badgeText.startsWith('💡 ')
                      ? OpticalCapsuleAdornment.icon
                      : OpticalCapsuleAdornment.none,
                  leadingSize: 12,
                  label: OpticalCapsuleLabel(
                    kIsWeb && badgeText.startsWith('💡 ')
                        ? badgeText.substring(3)
                        : badgeText,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                      color: p.accent,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isCollapsed ? 'Tap to expand' : 'Usage Examples',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: p.textPassed,
                  ),
                ),
                const SizedBox(width: 4),
                _P21AnimatedChevron(
                  isOpen: !isCollapsed,
                  color: p.textPassed,
                  size: 16,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _resolveSpeakerDisplayName(
    TranscriptSegment seg,
    _StageGroupInfo? stageInfo,
  ) {
    final spk = seg.speaker.trim();
    if (spk.isEmpty) return '•';

    // When outside Dialogue and Example Stage Boxes (open Podcast host flow),
    // display hosts by their full names!
    if (stageInfo == null) {
      if (spk == 'M') return 'MARCO';
      if (spk == 'E') return 'ERICA';
      if (spk == 'C') return 'CATHERINE';
      if (spk == 'A') return 'AMIRA';
      if (spk == 'S') return 'SARAH';
      if (spk == 'P') return 'PETER';
      if (spk == 'C,M' || spk == 'M,C') return 'MARCO & CATHERINE';
    } else if (spk == 'M') {
      return 'MARCO';
    }
    return spk.toUpperCase();
  }

  Widget _buildSentenceInnerContent(
    TranscriptSegment seg,
    int index,
    bool isActive,
    _StageGroupInfo? stageInfo,
    AppPalette p,
  ) {
    final bool isPassed = index < _displaySegment;
    final bool isLoopingThis = isActive && _singleSentenceLoop;
    final String speakerLabel = _resolveSpeakerDisplayName(seg, stageInfo);

    final content = Padding(
      // Preserve the former 3px border inset whether or not this line is active.
      padding: EdgeInsets.fromLTRB(17, _useWeb ? 12 : 6, 4, _useWeb ? 12 : 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 18,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Flexible(
                  child: AnimatedDefaultTextStyle(
                    duration: _M3Motion.durFast,
                    curve: _M3Motion.easeSmoothOut,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.0,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.85,
                      color: isActive ? p.accent : p.textPassed,
                    ),
                    child: Text(speakerLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (isActive && _showAudioPulse && _activeScreen == 'player')
                  Padding(
                    padding: const EdgeInsets.only(left: 7),
                    child: EpLiveEqualizer(pulse: _audioPulse, color: p.accent),
                  ),
                AnimatedSwitcher(
                  duration: _M3Motion.durFast,
                  switchInCurve: _M3Motion.easeBounce,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, anim) => ScaleTransition(
                    scale: anim,
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                  child: isLoopingThis
                      ? Padding(
                          key: const ValueKey('loop_badge_on'),
                          padding: const EdgeInsets.only(left: 8),
                          child: Container(
                            height: 17,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: p.accentSoft,
                              borderRadius: BorderRadius.circular(9999),
                            ),
                            child: OpticalCapsuleContent(
                              height: 17,
                              fontSize: 9.5,
                              label: OpticalCapsuleLabel(
                                'LOOP 1',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: p.accent,
                                ),
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(key: ValueKey('loop_badge_off')),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          _buildVocabularyHighlightedText(
            text: seg.text,
            isActive: isActive,
            isPassed: isPassed,
            p: p,
          ),
        ],
      ),
    );
    return Stack(
      children: [
        content,
        if (isActive)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 3,
            child: EpSentenceIndicator(key: ValueKey(index), color: p.accent),
          ),
      ],
    );
  }

  /// Highlights vocabulary words/phrases in pure theme accent color WITHOUT underline,
  /// smoothly animating color transitions between upcoming, active, and passed states
  /// while keeping text geometry and line wrapping 100% invariant.
  Widget _buildVocabularyHighlightedText({
    required String text,
    required bool isActive,
    required bool isPassed,
    required AppPalette p,
  }) {
    final Color targetBaseColor = isActive
        ? p.textPrimary
        : isPassed
            ? p.textPassed
            : p.textUpcoming;

    final Color targetVocabColor = isActive
        ? p.vocabHlActive
        : isPassed
            ? p.vocabHlPassed
            : p.vocabHlUnplayed;

    return TweenAnimationBuilder<({Color base, Color vocab})>(
      tween: _ColorPairTween(
        begin: (base: targetBaseColor, vocab: targetVocabColor),
        end: (base: targetBaseColor, vocab: targetVocabColor),
      ),
      duration: const Duration(milliseconds: 220),
      curve: _M3Motion.easeSmoothOut,
      builder: (context, animatedColors, _) {
        final baseColor = animatedColors.base;
        final vocabColor = animatedColors.vocab;
        final TextStyle baseMetrics = TextStyle(
          fontSize: _useWeb ? _webTextSize : 21.5,
          height: _useWeb ? 1.5 : 1.40,
          letterSpacing: -0.35,
          fontWeight: FontWeight.w700,
          decoration: TextDecoration.none,
        );
        final TextStyle baseStyle = baseMetrics.copyWith(color: baseColor);

        final regex = _vocabHighlightRegex;
        if (regex == null || text.isEmpty) {
          return Text(text, style: baseStyle);
        }

        final matches = regex.allMatches(text).toList();
        if (matches.isEmpty) {
          return Text(text, style: baseStyle);
        }

        final TextStyle vocabStyle =
            baseMetrics.copyWith(color: vocabColor);
        final List<TextSpan> spans = [];
        int lastEnd = 0;
        for (final m in matches) {
          if (m.start > lastEnd) {
            spans.add(TextSpan(text: text.substring(lastEnd, m.start)));
          }
          spans.add(
            TextSpan(
              text: text.substring(m.start, m.end),
              style: vocabStyle,
            ),
          );
          lastEnd = m.end;
        }
        if (lastEnd < text.length) {
          spans.add(TextSpan(text: text.substring(lastEnd)));
        }

        return Text.rich(
          TextSpan(style: baseStyle, children: spans),
        );
      },
    );
  }

  /// Option 1: Full-Width Docked Locate Banner (`Return ↑ (5s)`)
  /// Uses `transitions.dev` P22 Toast open/close motion (`320ms` open, `180ms` close, `easeSmoothOut`)
  /// and P9 Number pop-in for the 5s countdown.
  Widget _buildFullWidthReturnBanner(AppPalette p) {
    final bool isVisible = _showReturnBanner && _playerTab != 'vocab';

    return AnimatedSize(
      duration: isVisible ? _M3Motion.durMedium : _M3Motion.durQuick,
      curve: _M3Motion.easeSmoothOut,
      alignment: Alignment.bottomCenter,
      child: isVisible
          ? TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.0, end: 1.0),
              duration: _M3Motion.durMedium,
              curve: _M3Motion.easeSmoothOut,
              builder: (context, t, child) {
                return Opacity(
                  opacity: t.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0.0, (1.0 - t) * 14.0),
                    child: Transform.scale(
                      scale: 0.97 + 0.03 * t,
                      child: child,
                    ),
                  ),
                );
              },
              child: _M3TactileScale(
                pressedScale: 0.98,
                onTap: _snapBackToActiveSentence,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IgnorePointer(
                      child: Container(
                        height: 16,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              p.bgWell.withValues(alpha: 0.0),
                              p.bgWell.withValues(alpha: 0.72),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      decoration: BoxDecoration(
                        color: p.locateBarBg,
                        border: Border(
                          top: BorderSide(color: p.locateBarBorder, width: 1.0),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: p.accentSoft,
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.my_location_rounded,
                              size: 13,
                              color: p.accent,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _currentLiveSentenceText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: p.accent,
                              borderRadius: BorderRadius.circular(9999),
                            ),
                            child: Text(
                              'Return',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: p.accentFg,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          : const SizedBox(width: double.infinity, height: 0),
    );
  }

  // ===========================================================================
  // INLINE VOCABULARY TAB WITH P21 ACCORDION (`https://transitions.dev/detail.html?t=accordion`)
  // ===========================================================================

  final _lessonExamples = Expando<Map<String, List<(String, int, TranscriptSegment)>>>();

  /// Finds matching transcript sentences in the current lesson where `word` appears,
  /// so expanding a Vocabulary Accordion card (`P21`) reveals live interactive examples!
  List<(String, int, TranscriptSegment)> _findContextualSentencesForWord(
    LessonDetail lesson,
    String word,
  ) {
    final trimmed = word.trim();
    if (trimmed.isEmpty) return const [];
    final pattern = RegExp(r'\b' + RegExp.escape(trimmed) + r'\b',
        caseSensitive: false);
    final List<(String, int, TranscriptSegment)> matches = [];
    final Set<String> seen = {};

    String norm(String text) =>
        text.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

    for (int i = 0; i < lesson.pbSegments.length; i++) {
      final seg = lesson.pbSegments[i];
      if (!seg.isSection && pattern.hasMatch(seg.text)) {
        if (seen.add(norm(seg.text))) {
          matches.add(('pb', i, seg));
          if (matches.length >= 3) return matches;
        }
      }
    }
    for (int i = 0; i < lesson.dgSegments.length; i++) {
      final seg = lesson.dgSegments[i];
      if (!seg.isSection && pattern.hasMatch(seg.text)) {
        if (seen.add(norm(seg.text))) {
          matches.add(('dg', i, seg));
          if (matches.length >= 3) return matches;
        }
      }
    }
    return matches;
  }

  Widget _buildInlineVocabularyTab(LessonDetail lesson, AppPalette p) {
    final vocab = lesson.vocabulary;
    final keyVocab = vocab.where((v) => v.type == 'key').toList();
    final suppVocab = vocab.where((v) => v.type != 'key').toList();
    final activeAudioLabel =
        _currentTrack == 'dg' ? 'PLAYING: DIALOGUE' : 'PLAYING: PODCAST';

    return RawScrollbar(
      controller: _vocabScrollController,
      thumbColor: p.scrollbarThumb,
      radius: const Radius.circular(9999),
      thickness: 4,
      padding: const EdgeInsets.only(right: 2),
      child: ListView(
        controller: _vocabScrollController,
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
        children: [
          Text(
            'LESSON ${lesson.lessonNumber.toString().padLeft(2, '0')} · $activeAudioLabel',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: p.accent,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            'Vocabulary (${vocab.length})',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              color: p.textPrimary,
            ),
          ),
          const SizedBox(height: 14),
          if (keyVocab.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'KEY VOCABULARY · TAP CARD TO EXPAND EXAMPLES',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: p.accent,
                ),
              ),
            ),
            ...keyVocab.map((v) => _buildVocabCard(lesson, v, p)),
            const SizedBox(height: 8),
          ],
          if (suppVocab.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'SUPPLEMENTARY VOCABULARY',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: p.accent,
                ),
              ),
            ),
            ...suppVocab.map((v) => _buildVocabCard(lesson, v, p)),
          ],
        ],
      ),
    );
  }

  /// P21 Accordion Vocabulary Card (`https://transitions.dev/detail.html?t=accordion`):
  /// Top-aligned fixed header with `scaleY(1 ↔ -1)` chevron + smooth `250ms` `easeSmoothOut`
  /// height & opacity expansion revealing clickable in-lesson contextual sentences!
  Widget _buildVocabCard(LessonDetail lesson, VocabEntry v, AppPalette p) {
    final String wordKey = v.word.toLowerCase();
    final bool isOpen = _expandedVocabWords.contains(wordKey);
    final examples = (_lessonExamples[lesson] ??= {}).putIfAbsent(
      wordKey, () => _findContextualSentencesForWord(lesson, v.word),
    );

    return _M3TactileScale(
      pressedScale: 0.985,
      feedback: _TactileFeedback.none,
      onTap: () {
        setState(() {
          if (isOpen) {
            _expandedVocabWords.remove(wordKey);
          } else {
            _expandedVocabWords.add(wordKey);
          }
        });
      },
      child: AnimatedContainer(
        duration: _M3Motion.durFast,
        curve: _M3Motion.easeSmoothOut,
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
        decoration: BoxDecoration(
          color: p.surface1,
          borderRadius: BorderRadius.circular(isOpen ? 16 : 14),
          border: Border.all(
            color: isOpen ? p.locateBarBorder : p.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Fixed-position Accordion Header Row
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    children: [
                      Text(
                        v.word,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: p.accent,
                        ),
                      ),
                      Text(
                        '${v.pos} · ${v.type == 'key' ? 'Key' : 'Supplementary'}',
                        style: TextStyle(
                          fontSize: 12,
                          fontStyle: FontStyle.italic,
                          color: p.textPassed,
                        ),
                      ),
                    ],
                  ),
                ),
                if (examples.isNotEmpty)
                  Container(
                    height: 18,
                    margin: const EdgeInsets.only(right: 6),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isOpen ? p.accentSoft : p.surface2,
                      borderRadius: BorderRadius.circular(9999),
                    ),
                    child: OpticalCapsuleContent(
                      height: 18,
                      fontSize: 10,
                      label: OpticalCapsuleLabel(
                        '${examples.length} in lesson',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: isOpen ? p.accent : p.textPassed,
                        ),
                      ),
                    ),
                  ),
                _P21AnimatedChevron(
                  isOpen: isOpen,
                  color: isOpen ? p.accent : p.textPassed,
                  size: 18,
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              v.definition,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.45,
                color: p.textPrimary,
              ),
            ),
            // P21 Accordion Panel (`grid-template-rows: 0fr ↔ 1fr` equivalent in Flutter)
            AnimatedSize(
              duration: _M3Motion.durFast,
              curve: _M3Motion.easeSmoothOut,
              alignment: Alignment.topCenter,
              child: AnimatedOpacity(
                duration: _M3Motion.durFast,
                curve: _M3Motion.easeSmoothOut,
                opacity: isOpen ? 1.0 : 0.0,
                child: isOpen
                    ? Padding(
                        padding: const EdgeInsets.only(top: 11),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: p.surfaceInset,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: p.border),
                          ),
                          child: examples.isEmpty
                              ? Text(
                                  'Tap "${v.word}" inside the transcript to hear it in context.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.textPassed,
                                  ),
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'IN THIS LESSON · TAP SENTENCE TO PLAY',
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.7,
                                        color: p.accent,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    ...examples.indexed.map((entry) {
                                      final ex = entry.$2;
                                      final trackKey = ex.$1;
                                      final segIdx = ex.$2;
                                      final seg = ex.$3;
                                      final example = Padding(
                                        padding: const EdgeInsets.only(bottom: 6),
                                        child: _M3TactileScale(
                                          pressedScale: 0.97,
                                          feedback: _TactileFeedback.none,
                                          onTap: () async {
                                            _resetTranscriptScrollController();
                                            setState(() {
                                              _tabSlideDirection = -1;
                                              _playerTab = trackKey;
                                            });
                                            if (_currentTrack != trackKey) {
                                              await _saveProgressSnapshot(
                                                  forceDiskFlush: true);
                                              _resetTranscriptScrollController();
                                              setState(() {
                                                _currentTrack = trackKey;
                                              });
                                              await _loadTrackAudio(
                                                trackKey,
                                                autoPlay: true,
                                                explicitSeek: true,
                                                initialSeekSec: seg.start,
                                                initialSegIndex: segIdx,
                                              );
                                            } else {
                                              await _jumpToSegment(segIdx);
                                            }
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10, vertical: 8),
                                            decoration: BoxDecoration(
                                              color: p.surface1,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border:
                                                  Border.all(color: p.border),
                                            ),
                                            child: Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          top: 1),
                                                  child: Icon(
                                                    Icons
                                                        .play_circle_fill_rounded,
                                                    size: 16,
                                                    color: p.accent,
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    seg.text,
                                                    style: TextStyle(
                                                      fontSize: 12.5,
                                                      height: 1.35,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: p.textPrimary,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                      return EpPlayerEntry(
                                        index: entry.$1,
                                        fromAbove: true,
                                        child: example,
                                      );
                                    }),
                                  ],
                                ),
                        ),
                      )
                    : const SizedBox(width: double.infinity, height: 0),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // METROLIST-INSPIRED BOTTOM PLAYER CONTROL DOCK (WITH M3 EXPRESSIVE MOTION)
  // ===========================================================================

  Widget _buildMetrolistBottomDock(AppPalette p) {
    final canScrub = _useWeb || (!_isAudioLoading && _durationSec > 1);
    final progress = (_durationSec > 0)
        ? (_displayPosition / _durationSec).clamp(0.0, 1.0)
        : 0.0;
    final bool isCustomSpeed = (_currentSpeed - 1.0).abs() > 0.01;
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    final double bottomPad =
        14.0 + (bottomInset > 0.0 ? math.max(6.0, bottomInset - 6.0) : 0.0);

    return Container(
      padding: EdgeInsets.fromLTRB(20, 10, 20, bottomPad),
      decoration: BoxDecoration(
        color: p.bottomBg,
        border: Border(top: BorderSide(color: p.deckBorder)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Row 1: Metrolist Scrubber with Vertical Pill Thumb + Timestamps Below
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _pointerInSliderZone = true,
                onPointerUp: (_) => _pointerInSliderZone = false,
                onPointerCancel: _cancelScrub,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Center(
                    child: SizedBox(
                      height: 22,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(begin: 0.0, end: progress),
                        duration: _isDraggingSlider
                            ? Duration.zero
                            : const Duration(milliseconds: 260),
                        curve: _M3Motion.easeSmoothOut,
                        builder: (context, animatedSliderValue, _) {
                          return SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 7.0,
                              activeTrackColor: p.accent,
                              inactiveTrackColor: p.surface2,
                              thumbColor: p.accent,
                              thumbShape: _MetrolistVerticalThumbShape(
                                width: 4.0,
                                height: 18.0,
                                borderColor: p.bottomBg,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 10.0),
                            ),
                            child: Slider(
                              value: _isDraggingSlider
                                  ? progress
                                  : animatedSliderValue.clamp(0.0, 1.0),
                              onChangeStart: canScrub ? _beginScrub : null,
                              onChanged: canScrub ? _previewScrub : null,
                              onChangeEnd: canScrub ? _finishScrub : null,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _formatTime(_displayPosition),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: p.textPassed,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    !_useWeb && _durationSec <= 1
                        ? '--:--'
                        : _formatTime(_durationSec),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: p.textPassed,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ],
          ),

          const SizedBox(height: 10),

          // Row 2: Primary Hero Transport Row (Big Prev Sentence | Giant M3 Morphing Play/Pause | Big Next Sentence)
          Row(
            children: [
              _sentenceButton(Icons.fast_rewind_rounded, p, _prevSentence),
              const SizedBox(width: 14),
              Expanded(
                child: _HoldToReplayHeroButton(
                  isPlaying: _isPlaying,
                  isLoading: _nativeShowAudioLoading,
                  palette: p,
                  onTap: _onTransportTap,
                  onConfirmReplay: () => _restartCurrentTrackFromBeginning(),
                ),
              ),
              const SizedBox(width: 14),
              _sentenceButton(Icons.fast_forward_rounded, p, _nextSentence),
            ],
          ),

          const SizedBox(height: 12),

          // Row 3: Metrolist Segmented Utility Bar
          // [1. Prev Ep] [2. Next Ep] [3. Sentence Loop (Repeat-1)] [4. Repeat Ep] [5. Speed]
          Row(
            children: [
              Expanded(
                child: _buildMetrolistSegmentedBtn(
                  icon: Icons.skip_previous_rounded,
                  active: false,
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(20),
                    right: Radius.circular(6),
                  ),
                  p: p,
                  onTap: () => _switchEpisode(-1, autoPlay: _isPlaying),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _buildMetrolistSegmentedBtn(
                  icon: Icons.skip_next_rounded,
                  active: false,
                  borderRadius: BorderRadius.circular(6),
                  p: p,
                  onTap: () => _switchEpisode(1, autoPlay: _isPlaying),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _buildMetrolistSegmentedBtn(
                  icon: Icons.repeat_one_rounded,
                  active: _singleSentenceLoop,
                  borderRadius: BorderRadius.circular(
                    _singleSentenceLoop ? 14 : 6,
                  ),
                  p: p,
                  onTap: _toggleSingleLoop,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _buildMetrolistSegmentedBtn(
                  icon: Icons.repeat_rounded,
                  active: _repeatCurrentEpisode,
                  borderRadius: BorderRadius.circular(
                    _repeatCurrentEpisode ? 14 : 6,
                  ),
                  p: p,
                  onTap: _toggleRepeatEpisode,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _buildMetrolistSegmentedBtn(
                  icon: Icons.speed_rounded,
                  active: isCustomSpeed,
                  badgeText: isCustomSpeed
                      ? _formatSpeedMultiplier(_currentSpeed)
                      : null,
                  borderRadius: BorderRadius.horizontal(
                    left: Radius.circular(isCustomSpeed ? 14 : 6),
                    right: const Radius.circular(20),
                  ),
                  p: p,
                  onTap: () => _showSpeedPickerModal(p),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sentenceButton(IconData icon, AppPalette p, VoidCallback onTap) =>
      EpTransportNudge(
        icon: Icon(icon, size: 28, color: p.textPrimary),
        onTap: onTap,
        builder: (activate, glyph) => _M3TactileScale(
          pressedScale: 0.90,
          onTap: activate,
          child: Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.surface2,
              border: Border.all(color: p.border),
            ),
            alignment: Alignment.center,
            child: glyph,
          ),
        ),
      );

  Widget _buildMetrolistSegmentedBtn({
    required IconData icon,
    required bool active,
    String? badgeText,
    required BorderRadius borderRadius,
    required AppPalette p,
    required VoidCallback onTap,
  }) {
    final Color fgColor = active ? p.accent : p.textPassed;
    final glyph = Icon(
      icon,
      key: ValueKey('seg_icon_${icon.codePoint}_$active'),
      size: 20,
      color: fgColor,
    );
    Widget button(VoidCallback activate, Widget child) => _M3TactileScale(
      pressedScale: 0.91,
      onTap: activate,
      child: AnimatedContainer(
        duration: _M3Motion.durFast,
        curve: _M3Motion.easeSmoothOut,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? p.accentSoft : p.metroBtnBg,
          borderRadius: borderRadius,
          border: Border.all(
            color: active ? p.accent : p.metroOutline,
            width: 1.0,
          ),
        ),
        child: AnimatedSwitcher(
          duration: _M3Motion.durFast,
          switchInCurve: _M3Motion.easeBounce,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, anim) => ScaleTransition(
            scale: Tween<double>(begin: 0.85, end: 1.0).animate(anim),
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: badgeText == null
              ? child
              : Row(
                  key: ValueKey('seg_badge_$badgeText'),
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: fgColor),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(
                        badgeText,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: fgColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
    return icon == Icons.skip_previous_rounded || icon == Icons.skip_next_rounded
        ? EpTransportNudge(icon: glyph, onTap: onTap, builder: button)
        : button(onTap, glyph);
  }

  void _showSpeedPickerModal(AppPalette p) {
    showEpBottomPanel<void>(
      context: context,
      builder: (sheetContext) => _speedPicker(sheetContext, p),
    );
  }

  Widget _speedPicker(BuildContext sheetContext, AppPalette p,
      {VoidCallback? onBack}) {
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 4,
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: p.border,
              borderRadius: BorderRadius.circular(9999),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 14),
              child: Text(
                'Playback Speed',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: p.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ScrollConfiguration(
              // Keep downward drag dismissal when the list fits, even
              // with the app's always-scrollable player behavior.
              behavior: ScrollConfiguration.of(sheetContext).copyWith(
                physics: const ClampingScrollPhysics(),
              ),
              child: SingleChildScrollView(
                child: EpPanelScrollContent(child: EpSpeedOptions(
                  count: _speedOptions.length,
                  initialIndex: _speedOptions.indexWhere(
                    (opt) => (opt.$1 - _currentSpeed).abs() < 0.01,
                  ),
                  checkColor: p.accent,
                  onSelect: (index) =>
                      _setPlaybackSpeed(_speedOptions[index].$1),
                  onDone: onBack ?? () => Navigator.pop(sheetContext),
                  itemBuilder: (index, select, check) {
                    final opt = _speedOptions[index];
                    final isSelected = check != null;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _M3TactileScale(
                        pressedScale: 0.97,
                        feedback: _TactileFeedback.none,
                        onTap: select,
                        child: AnimatedContainer(
                          duration: _M3Motion.durFast,
                          curve: _M3Motion.easeSmoothOut,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 13,
                          ),
                          decoration: BoxDecoration(
                            color:
                                isSelected ? p.accentSoft : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  opt.$2,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color:
                                        isSelected ? p.accent : p.textPrimary,
                                  ),
                                ),
                              ),
                              if (check != null) check,
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                )),
              ),
            ),
          ),
        ],
      ),
    );
    return Material(
      key: const ValueKey('playback_speed_sheet'),
      color: onBack == null ? p.surface1 : Colors.transparent,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        // Put the back affordance into the existing margin. The title keeps
        // the same top and leading alignment as the standalone speed panel.
        child: onBack == null
            ? content
            : Stack(children: [
                content,
                Positioned(
                  top: 18,
                  left: 0,
                  width: 40,
                  height: 44,
                  child: BackButton(
                    onPressed: onBack,
                    color: p.textPrimary,
                    style: IconButton.styleFrom(
                      iconSize: 18,
                      padding: const EdgeInsets.only(right: 6),
                    ),
                  ),
                ),
              ]),
      ),
    );
  }
}

class _ThemeRevealPainter extends CustomPainter {
  final ui.Image image;
  final Offset center;
  final double progress;
  final double maxRadius;
  final bool isForward;

  _ThemeRevealPainter({
    required this.image,
    required this.center,
    required this.progress,
    required this.maxRadius,
    required this.isForward,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double radius = (progress * maxRadius).clamp(0.0, maxRadius);
    final Rect rect = Offset.zero & size;
    canvas.save();

    final Path path = Path();
    if (isForward) {
      // Forward switch: image is the snapshot of the OLD theme.
      // The live NEW theme (rendered underneath) expands outward through a circular hole.
      path.addRect(rect);
      path.addOval(Rect.fromCircle(center: center, radius: radius));
      path.fillType = PathFillType.evenOdd;
      canvas.clipPath(path);
    } else {
      // Reverse switch: image is the snapshot of the PREVIOUS theme.
      // The previous theme retracts back along original path into the switch center.
      path.addOval(Rect.fromCircle(center: center, radius: radius));
      canvas.clipPath(path);
    }

    final Rect src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    canvas.drawImageRect(
      image,
      src,
      rect,
      Paint()
        ..filterQuality = FilterQuality.low
        ..isAntiAlias = true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ThemeRevealPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.image != image ||
        oldDelegate.center != center ||
        oldDelegate.maxRadius != maxRadius ||
        oldDelegate.isForward != isForward;
  }
}


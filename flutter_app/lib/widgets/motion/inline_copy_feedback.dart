import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../optical_capsule.dart';
import '../sync/pairing_clipboard_button.dart';
import '../sync/sync_theme.dart';

/// Only a real clipboard acknowledgement starts the feedback. Replacing or
/// expiring the payload invalidates late results and any previous check.
class InlineCopyFeedback extends StatefulWidget {
  const InlineCopyFeedback({
    super.key,
    required this.payload,
    required this.enabled,
    required this.onCopy,
    required this.tokens,
  });
  final String payload;
  final bool enabled;
  final Future<bool> Function() onCopy;
  final SyncPaletteTokens tokens;

  @override
  State<InlineCopyFeedback> createState() => _InlineCopyFeedbackState();
}

class _InlineCopyFeedbackState extends State<InlineCopyFeedback> {
  Timer? _hold;
  int _generation = 0;
  int _payloadRevision = 0;
  bool _working = false;
  bool _confirmed = false;
  bool _failed = false;

  @override
  void didUpdateWidget(covariant InlineCopyFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.payload != oldWidget.payload ||
        widget.enabled != oldWidget.enabled) {
      _payloadRevision++;
      _generation++;
      _hold?.cancel();
      _working = _confirmed = _failed = false;
    }
  }

  Future<void> _activate() async {
    if (_working || !widget.enabled) return;
    final generation = ++_generation;
    _working = true;
    bool ok;
    try {
      ok = await widget.onCopy();
    } catch (error) {
      debugPrint('Pairing code copy failed (${error.runtimeType}).');
      ok = false;
    }
    if (!mounted || generation != _generation || !widget.enabled) return;
    _hold?.cancel();
    setState(() {
      _working = false;
      _confirmed = ok;
      _failed = !ok;
    });
    _hold = Timer(PairingClipboardButton.feedbackDuration, () {
      if (!mounted || generation != _generation) return;
      setState(() => _confirmed = _failed = false);
    });
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PairingClipboardButton(
        key: ValueKey(_payloadRevision),
        tokens: widget.tokens,
        paste: false,
        confirmed: _confirmed,
        failed: _failed,
        onPressed: widget.enabled ? _activate : null,
      );
}

/// Uses the player's staggered entrance rhythm while the entire icon/label
/// group remains centered and enters or exits together.
class StaggeredCapsuleLabel extends StatelessWidget {
  const StaggeredCapsuleLabel({
    super.key,
    required this.label,
    required this.style,
    required this.reduced,
    this.visibility,
  });

  final String label;
  final TextStyle style;
  final bool reduced;
  final Animation<double>? visibility;

  @override
  Widget build(BuildContext context) {
    final progress = visibility;
    return Semantics(
      label: label,
      child: ExcludeSemantics(
        child: reduced
            ? _buildLetters(1)
            : progress != null
                ? AnimatedBuilder(
                    animation: progress,
                    builder: (context, _) => _buildLetters(progress.value),
                  )
                : TweenAnimationBuilder<double>(
                    key: ValueKey('capsule_label_$label'),
                    tween: Tween(begin: 0.0, end: 1.0),
                    duration: const Duration(milliseconds: 380),
                    builder: (context, value, _) => _buildLetters(value),
                  ),
      ),
    );
  }

  Widget _buildLetters(double value) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < label.length; i++) _buildLetter(i, value),
        ],
      );

  Widget _buildLetter(int index, double value) {
    final delay = (index * .034).clamp(0.0, .58);
    final t = ((value - delay) / (1 - delay)).clamp(0.0, 1.0);
    final curved = Curves.easeOutCubic.transform(t);
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, .004)
      ..translateByDouble(0, (1 - curved) * 6.5, 0, 1)
      ..rotateX((1 - curved) * -40 * math.pi / 180)
      ..scaleByDouble(.9 + .1 * curved, .9 + .1 * curved, 1, 1);
    return Opacity(
      opacity: t,
      child: Transform(
        alignment: Alignment.bottomCenter,
        transform: matrix,
        child: Text(
          label[index],
          style: style,
          textHeightBehavior: kOpticalCapsuleTextHeightBehavior,
        ),
      ),
    );
  }
}

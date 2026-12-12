import 'package:flutter/material.dart';

/// A zero-duration AnimatedSize can invalidate layout during performLayout.
/// In reduced motion, lay out the new label directly.
Widget capsuleLabelSize({
  required Duration duration,
  required Widget child,
  AlignmentGeometry alignment = Alignment.center,
  Curve curve = Curves.linear,
}) {
  if (duration == Duration.zero) return child;
  return AnimatedSize(
    duration: duration,
    alignment: alignment,
    curve: curve,
    child: child,
  );
}

/// Leading/trailing adornment type inside a capsule, used to compute
/// Apple Dynamic Island–style concentric & asymmetric optical padding.
enum OpticalCapsuleAdornment {
  /// Plain text capsule (no leading/trailing graphic).
  none,

  /// Solid circular indicator dot (e.g. 5–6 px live/sync dot; no internal glyph padding).
  dot,

  /// Material / SF-style icon glyph (carries ~12–15% built-in bounding-box whitespace).
  icon,
}

/// Dynamic optical layout metrics modeled after Apple Dynamic Island & iOS HIG
/// capsule geometry:
///
/// 1. **Concentricity (同心圆曲率边距)**: When a capsule has a leading dot or icon,
///    that edge's padding is tightened proportionally to the capsule radius (`H/2`)
///    and adornment diameter so the graphic nests concentrically inside the end cap.
/// 2. **Asymmetric Optical Balance (非对称水平补偿)**: The text-only edge receives
///    extra breathing room (~1.22x–1.30x of the icon edge) so the half-circle arc
///    does not visually crowd the final letterform.
/// 3. **Cap-Height Vertical Centering (光学基线对齐)**: Strips asymmetric ascent/descent
///    line-box slack via [kOpticalCapsuleTextHeightBehavior] and computes subtle
///    sub-pixel icon vertical compensation so icon and text share one optical axis.
class OpticalCapsuleMetrics {
  final double height;
  final double paddingLeft;
  final double paddingRight;
  final double leadingGap;
  final double trailingGap;
  final Offset leadingOpticalOffset;
  final Offset trailingOpticalOffset;
  final double textOpticalOffsetY;

  const OpticalCapsuleMetrics({
    required this.height,
    required this.paddingLeft,
    required this.paddingRight,
    required this.leadingGap,
    required this.trailingGap,
    this.leadingOpticalOffset = Offset.zero,
    this.trailingOpticalOffset = Offset.zero,
    this.textOpticalOffsetY = 0.0,
  });

  EdgeInsets get padding => EdgeInsets.only(
        left: paddingLeft,
        right: paddingRight,
      );

  /// Computes dynamic padding, gap, and optical offsets from capsule geometry.
  factory OpticalCapsuleMetrics.resolve({
    required double height,
    double fontSize = 12.0,
    OpticalCapsuleAdornment leading = OpticalCapsuleAdornment.none,
    double leadingSize = 0.0,
    OpticalCapsuleAdornment trailing = OpticalCapsuleAdornment.none,
    double trailingSize = 0.0,
    bool hasText = true,
    Offset extraLeadingOffset = Offset.zero,
    Offset extraTrailingOffset = Offset.zero,
  }) {
    // Pure icon/dot-only compact capsule: symmetric centering with zero extra gap.
    if (!hasText) {
      final double sym = ((height - leadingSize) / 2.0).clamp(6.0, 14.0);
      return OpticalCapsuleMetrics(
        height: height,
        paddingLeft: sym,
        paddingRight: sym,
        leadingGap: 0.0,
        trailingGap: 0.0,
        leadingOpticalOffset: extraLeadingOffset,
        trailingOpticalOffset: extraTrailingOffset,
      );
    }

    // Text-side edge needs generous clearance from the semicircular cap (R = H / 2).
    final double textEdgePad = (height * 0.40).clamp(7.5, 16.0);

    double resolveAdornmentPad(OpticalCapsuleAdornment kind, double size) {
      switch (kind) {
        case OpticalCapsuleAdornment.none:
          return textEdgePad;
        case OpticalCapsuleAdornment.icon:
          // Icons have ~12–15% built-in glyph padding; tighten edge ~22% vs text edge
          // and keep concentric spacing to the capsule cap.
          final double concentric = ((height - size) * 0.54).clamp(6.5, 13.0);
          final double scaled = (height * 0.30).clamp(7.0, 13.5);
          return ((concentric + scaled) * 0.5).clamp(6.5, textEdgePad - 1.5);
        case OpticalCapsuleAdornment.dot:
          // Solid dot has zero glyph whitespace; nest near cap concentric center.
          final double concentric = ((height - size) * 0.42).clamp(6.5, 12.0);
          return concentric.clamp(6.5, textEdgePad - 1.0);
      }
    }

    double resolveGap(OpticalCapsuleAdornment kind) {
      switch (kind) {
        case OpticalCapsuleAdornment.none:
          return 0.0;
        case OpticalCapsuleAdornment.icon:
          return (height * 0.16).clamp(4.0, 7.0);
        case OpticalCapsuleAdornment.dot:
          return (height * 0.22).clamp(5.0, 7.0);
      }
    }

    final double padLeft = resolveAdornmentPad(leading, leadingSize);
    final double padRight = resolveAdornmentPad(trailing, trailingSize);

    // Subtle upward optical nudge (-0.25px to -0.45px) aligns icon visual weight
    // with Latin/CJK cap-height center under Flutter's tight line box.
    final double baseIconDy = -(fontSize * 0.025).clamp(0.2, 0.45);
    final Offset leadOff = leading == OpticalCapsuleAdornment.icon
        ? Offset(extraLeadingOffset.dx, baseIconDy + extraLeadingOffset.dy)
        : extraLeadingOffset;
    final Offset trailOff = trailing == OpticalCapsuleAdornment.icon
        ? Offset(extraTrailingOffset.dx, baseIconDy + extraTrailingOffset.dy)
        : extraTrailingOffset;

    return OpticalCapsuleMetrics(
      height: height,
      paddingLeft: padLeft,
      paddingRight: padRight,
      leadingGap: resolveGap(leading),
      trailingGap: resolveGap(trailing),
      leadingOpticalOffset: leadOff,
      trailingOpticalOffset: trailOff,
      textOpticalOffsetY: 0.0,
    );
  }
}

/// Shared tight vertical text metrics for all capsule labels so text sits on the
/// true optical vertical center of the pill across iOS, Android, Web & HarmonyOS.
const TextHeightBehavior kOpticalCapsuleTextHeightBehavior = TextHeightBehavior(
  applyHeightToFirstAscent: false,
  applyHeightToLastDescent: false,
  leadingDistribution: TextLeadingDistribution.even,
);

/// Capsule-aligned single-line label with tight optical line-height (`height: 1.0`).
class OpticalCapsuleLabel extends StatelessWidget {
  final String text;
  final TextStyle style;
  final TextOverflow overflow;

  const OpticalCapsuleLabel(
    this.text, {
    super.key,
    required this.style,
    this.overflow = TextOverflow.ellipsis,
  });

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: overflow,
      textHeightBehavior: kOpticalCapsuleTextHeightBehavior,
      style: style.copyWith(height: 1.0),
    );
  }
}

/// Reusable Dynamic-Island–style capsule content row that automatically applies
/// concentric asymmetric horizontal padding, dynamic icon-text spacing, and
/// optical baseline centering.
class OpticalCapsuleContent extends StatelessWidget {
  final double height;
  final double fontSize;
  final Widget? leading;
  final OpticalCapsuleAdornment leadingKind;
  final double leadingSize;
  final Offset leadingOpticalOffset;
  final Widget? label;
  final Widget? trailing;
  final OpticalCapsuleAdornment trailingKind;
  final double trailingSize;
  final Offset trailingOpticalOffset;

  const OpticalCapsuleContent({
    super.key,
    required this.height,
    this.fontSize = 12.0,
    this.leading,
    this.leadingKind = OpticalCapsuleAdornment.none,
    this.leadingSize = 0.0,
    this.leadingOpticalOffset = Offset.zero,
    this.label,
    this.trailing,
    this.trailingKind = OpticalCapsuleAdornment.none,
    this.trailingSize = 0.0,
    this.trailingOpticalOffset = Offset.zero,
  });

  @override
  Widget build(BuildContext context) {
    final bool hasLeading = leading != null;
    final bool hasTrailing = trailing != null;
    final bool hasText = label != null;

    final metrics = OpticalCapsuleMetrics.resolve(
      height: height,
      fontSize: fontSize,
      leading: hasLeading ? leadingKind : OpticalCapsuleAdornment.none,
      leadingSize: hasLeading ? leadingSize : 0.0,
      trailing: hasTrailing ? trailingKind : OpticalCapsuleAdornment.none,
      trailingSize: hasTrailing ? trailingSize : 0.0,
      hasText: hasText,
      extraLeadingOffset: leadingOpticalOffset,
      extraTrailingOffset: trailingOpticalOffset,
    );

    return Padding(
      padding: metrics.padding,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (hasLeading) ...[
            Transform.translate(
              offset: metrics.leadingOpticalOffset,
              child: leading!,
            ),
            if (hasText) SizedBox(width: metrics.leadingGap),
          ],
          if (hasText) Flexible(child: label!),
          if (hasTrailing) ...[
            if (hasText) SizedBox(width: metrics.trailingGap),
            Transform.translate(
              offset: metrics.trailingOpticalOffset,
              child: trailing!,
            ),
          ],
        ],
      ),
    );
  }
}

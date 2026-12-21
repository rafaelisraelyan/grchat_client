import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// This decoration shares the hit target and the semantics of its parent.
/// Size the pill before positioning it, keeping short numbers on the corner
/// and letting longer ones grow along the edge without clipping a digit.
class AtlasUnreadBadge extends StatelessWidget {
  const AtlasUnreadBadge({
    super.key,
    required this.count,
    required this.surround,
    this.muted = false,
    this.partial = false,
  }) : assert(count > 0);

  final int count;
  final Color surround;
  final bool muted;
  final bool partial;

  /// Only the visual label is bounded. An incomplete page has a lower bound,
  /// while the model and assistive label retain the full reported number.
  static const maxCount = 999;
  static String label(int count, {bool partial = false}) {
    if (count > maxCount) return '999+';
    return partial ? '$count+' : '$count';
  }

  /// List rows share the visual limit, but announce the complete number.
  static Badge trailing(int count, {Color? backgroundColor, Color? textColor}) {
    assert(count > 0);
    return Badge(
      backgroundColor: backgroundColor,
      textColor: textColor,
      label: Text(label(count), semanticsLabel: 'Непрочитанных $count'),
    );
  }

  static const _font = 11.0;

  static double height(TextScaler scaler) => 8 + scaler.scale(_font) * 1.1;

  String get _digits => label(count, partial: partial);

  double width(TextScaler scaler, double available) {
    final digits = _digits.length;
    return math.min(
      math.max(0, available),
      math.max(height(scaler), 10 + scaler.scale(_font) * .63 * digits),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: muted ? colors.textMuted : colors.accent,
            border: Border.all(color: surround, width: 2),
            borderRadius: BorderRadius.circular(100),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _digits,
                maxLines: 1,
                softWrap: false,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  color: muted ? colors.bgApp : colors.onAccent,
                  fontSize: _font,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  height: 1.08,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

import '../../widgets/atlas_motion.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import 'atlas_unread_badge.dart';

/// Selection, focus and unread changes never move the icon or the label.
class AtlasNavigationItem extends StatelessWidget {
  const AtlasNavigationItem({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.count = 0,
    this.selected = false,
    this.horizontal = false,
    this.hint,
  });

  final String label;
  final String? hint;
  final IconData icon;
  final int count;
  final VoidCallback? onTap;
  final bool selected, horizontal;

  static const radius = BorderRadius.all(Radius.circular(14));
  static const iconSize = 24.0;
  static const animationDuration = Duration(milliseconds: 160);

  static double extent(TextScaler scaler, {required bool horizontal}) =>
      42 + scaler.scale(10) * 1.15 + scaler.scale(horizontal ? 11 : 12) * 1.25;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final active = selected ? colors.accent : colors.textSecondary;
    final ink = onTap == null ? colors.textMuted : active;
    final scaler = MediaQuery.textScalerOf(context);
    final font = horizontal ? 11.0 : 12.0;
    final title = hint ?? label;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: title,
      value: count > 0 ? 'Непрочитанных $count' : null,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: title,
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: reduce ? Duration.zero : animationDuration,
          curve: AtlasMotion.ease,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected ? colors.surfaceSelected : Colors.transparent,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: AtlasInteraction(
              child: InkWell(
                borderRadius: radius,
                onTap: onTap,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    LayoutBuilder(
                      builder: (context, box) {
                        final h = AtlasUnreadBadge.height(scaler);
                        final badge = count > 0
                            ? AtlasUnreadBadge(
                                count: count,
                                surround: selected
                                    ? colors.surfaceSelected
                                    : colors.bgRail,
                              )
                            : null;
                        final w = badge?.width(scaler, box.maxWidth - 6) ?? 0;
                        // Reference 02 places the badge centre at (+13, +11)
                        // from the 24 dp glyph. Grow down when text is larger.
                        final right = math.max(
                          1.0,
                          box.maxWidth / 2 - 13 - w / 2,
                        );
                        final tight =
                            box.maxWidth - w - right < box.maxWidth / 2;
                        return SizedBox(
                          width: double.infinity,
                          height: h + 16,
                          child: Stack(
                            alignment: Alignment.topCenter,
                            children: [
                              AtlasPart(
                                scale: 1.065,
                                offset: const Offset(0, -2),
                                press: .89,
                                ms: 200,
                                child: AtlasEnter(
                                  trigger: selected,
                                  onMount: false,
                                  enabled: selected,
                                  alpha: 1,
                                  scale: .84,
                                  peak: 1.10,
                                  ms: 225,
                                  child: Icon(icon, size: iconSize, color: ink),
                                ),
                              ),
                              if (badge != null)
                                Positioned(
                                  right: right,
                                  top: tight ? 16 : 13,
                                  width: w,
                                  height: h,
                                  child: badge,
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 1),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: font,
                        height: 1.21,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: ink,
                      ),
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                    ),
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

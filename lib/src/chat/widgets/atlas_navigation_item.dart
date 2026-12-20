import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// The unread count has its own lane, even when it is zero. Selection, focus
/// and long counts cannot move the icon or the baseline of its label.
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
    final badgeHeight = 3 + scaler.scale(10) * 1.15;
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
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected ? colors.surfaceSelected : Colors.transparent,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: radius,
              onTap: onTap,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 4.5 * scaler.scale(10),
                    height: iconSize + badgeHeight,
                    child: Stack(
                      alignment: Alignment.topCenter,
                      children: [
                        Icon(icon, size: iconSize, color: ink),
                        if (count > 0)
                          Positioned(
                            top: iconSize,
                            right: 0,
                            child: Container(
                              height: badgeHeight,
                              constraints: BoxConstraints(
                                minWidth: badgeHeight,
                              ),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                              ),
                              decoration: BoxDecoration(
                                color: colors.accent,
                                borderRadius: BorderRadius.circular(
                                  badgeHeight,
                                ),
                              ),
                              child: Text(
                                count > 99 ? '99+' : '$count',
                                style: TextStyle(
                                  fontSize: 10,
                                  height: 1.06,
                                  fontWeight: FontWeight.w700,
                                  color: colors.onAccent,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: font,
                      height: 1.21,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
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
    );
  }
}

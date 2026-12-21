import 'package:flutter/material.dart';

import '../../app/theme.dart';
import 'atlas_unread_badge.dart';

/// Lives in the history Stack. Only the visible capsule participates in hit testing.
class UnreadNavigator extends StatelessWidget {
  const UnreadNavigator({
    super.key,
    required this.count,
    required this.onPressed,
    required this.firstUnread,
  });
  final int count;
  final bool firstUnread;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final label = firstUnread
        ? 'К первому непрочитанному сообщению'
        : 'К последнему сообщению';
    return Semantics(
      liveRegion: count > 0,
      label: count == 0 ? label : '$label, новых сообщений: $count',
      button: true,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Tooltip(
          message: label,
          child: FilledButton(
            key: const ValueKey('history.navigator'),
            style: ButtonStyle(
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              ),
              minimumSize: const WidgetStatePropertyAll(Size(40, 36)),
              visualDensity: VisualDensity.standard,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              elevation: const WidgetStatePropertyAll(4),
              shadowColor: const WidgetStatePropertyAll(Color(0x70000000)),
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) =>
                    states.contains(WidgetState.hovered) ||
                        states.contains(WidgetState.focused)
                    ? colors.surfaceSelected
                    : Color.alphaBlend(
                        colors.accent.withValues(alpha: .07),
                        colors.surfaceElevated.withValues(alpha: .94),
                      ),
              ),
              foregroundColor: WidgetStatePropertyAll(colors.textPrimary),
              shape: const WidgetStatePropertyAll(StadiumBorder()),
              side: WidgetStateProperty.resolveWith(
                (states) => BorderSide(
                  color: states.contains(WidgetState.focused)
                      ? colors.accent
                      : colors.accent.withValues(alpha: .27),
                ),
              ),
            ),
            onPressed: onPressed,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.arrow_downward_rounded, size: 19),
                if (count > 0) ...[
                  const SizedBox(width: 5),
                  Container(
                    constraints: const BoxConstraints(
                      minWidth: 21,
                      minHeight: 21,
                    ),
                    decoration: ShapeDecoration(
                      shape: const StadiumBorder(),
                      color: colors.accent.withValues(alpha: .16),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    child: Text(
                      AtlasUnreadBadge.label(count),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

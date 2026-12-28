import 'package:flutter/material.dart';

import '../../app/theme.dart';

class CommunitySettingsCard extends StatelessWidget {
  const CommunitySettingsCard({
    super.key,
    required this.child,
    this.title,
    this.padding = const EdgeInsets.all(GrchatSpace.x4),
  });

  final Widget child;
  final String? title;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return GrchatSurface(
      child: Padding(
        padding: padding,
        child: title == null
            ? child
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(title!, style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: GrchatSpace.x3),
                  child,
                ],
              ),
      ),
    );
  }
}

class CommunityStatusBadge extends StatelessWidget {
  const CommunityStatusBadge(this.label, {super.key, this.tint});

  final String label;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final dot = tint ?? colors.textSecondary;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(dot.withValues(alpha: 0.13), colors.surface),
        borderRadius: BorderRadius.circular(GrchatRadius.control),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.circle, size: 6, color: dot),
            const SizedBox(width: 5),
            Text(
              label,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: colors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}

class CommunitySettingsEmpty extends StatelessWidget {
  const CommunitySettingsEmpty(this.label, {super.key, required this.icon});

  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Align(
      heightFactor: 1,
      child: Padding(
        padding: const EdgeInsets.all(GrchatSpace.x5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 26, color: colors.textSecondary),
            const SizedBox(height: GrchatSpace.x2),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

InputDecoration communitySettingsField(BuildContext context) {
  final colors = GrchatColors.of(context);
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(GrchatRadius.control),
    borderSide: BorderSide(color: colors.borderSubtle),
  );
  return InputDecoration(
    filled: true,
    fillColor: colors.bgSidebar,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    border: border,
    enabledBorder: border,
    focusedBorder: border.copyWith(
      borderSide: BorderSide(color: colors.accentHover, width: 2),
    ),
  );
}

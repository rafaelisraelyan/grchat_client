import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/appearance.dart';
import '../app/theme.dart';

class ThemePicker extends ConsumerWidget {
  const ThemePicker({super.key});

  static Future<void> show(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Цветовая тема'),
      content: const SizedBox(
        width: 720,
        child: SingleChildScrollView(child: ThemePicker()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Готово'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(appearanceProvider);
    final hasCustomTheme = ref.watch(
      customAppearanceProvider.select((library) => library.active != null),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = GrchatSpace.x3;
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final minimum = 182 + (scale - 1).clamp(0, 2) * 112;
        final columns = ((constraints.maxWidth + gap) / (minimum + gap))
            .floor()
            .clamp(1, 4);
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return FocusTraversalGroup(
          child: Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final theme in GrchatTheme.values)
                SizedBox(
                  width: width,
                  child: _ThemeOption(
                    theme: theme,
                    selected: !hasCustomTheme && theme == current,
                    onTap: () =>
                        ref.read(appearanceProvider.notifier).select(theme),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ThemeOption extends StatelessWidget {
  const _ThemeOption({
    required this.theme,
    required this.selected,
    required this.onTap,
  });

  final GrchatTheme theme;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: TextButton(
        key: ValueKey('theme-${theme.id}'),
        onPressed: onTap,
        style:
            TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(44, 44),
              visualDensity: VisualDensity.standard,
              foregroundColor: colors.textPrimary,
              alignment: AlignmentDirectional.centerStart,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ).copyWith(
              backgroundColor: WidgetStatePropertyAll(
                selected ? colors.surfaceSelected : colors.surface,
              ),
              side: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.focused)) {
                  return BorderSide(color: colors.accent, width: 2);
                }
                return BorderSide(
                  color: selected ? colors.accent : colors.borderSubtle,
                );
              }),
            ),
        child: Padding(
          padding: const EdgeInsets.all(GrchatSpace.x3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(GrchatRadius.control),
                child: SizedBox(
                  height: 66,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: ThemePalettePreview(theme.previewColors)),
                      if (theme == GrchatTheme.system)
                        const Expanded(
                          child: ThemePalettePreview(grchatLightColors),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: GrchatSpace.x3),
              Row(
                children: [
                  Expanded(child: Text(theme.label)),
                  const SizedBox(width: GrchatSpace.x2),
                  ExcludeSemantics(
                    child: Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.circle_outlined,
                      size: 18,
                      color: selected ? colors.accent : colors.textMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ThemePalettePreview extends StatelessWidget {
  const ThemePalettePreview(this.colors, {super.key});

  final GrchatColors colors;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _WorkspacePreview(colors));
}

class _WorkspacePreview extends CustomPainter {
  const _WorkspacePreview(this.colors);

  final GrchatColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.scale(size.width / 160, size.height / 66);
    final paint = Paint();
    void block(
      Color color,
      double x,
      double y,
      double w,
      double h, [
      double radius = 0,
    ]) {
      paint.color = color;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h),
          Radius.circular(radius),
        ),
        paint,
      );
    }

    block(colors.bgApp, 0, 0, 160, 66);
    block(colors.bgSidebar, 4, 9, 43, 53, 5);
    block(colors.bgChat, 48, 9, 108, 53, 5);
    block(colors.textMuted, 9, 5, 16, 1, 1);
    block(colors.surfaceSelected, 8, 15, 34, 10, 3);
    block(colors.accent, 11, 18, 5, 4, 2);
    block(colors.textPrimary, 19, 19, 17, 1.5, 1);
    block(colors.textMuted, 11, 31, 23, 1.5, 1);
    block(colors.textMuted, 11, 41, 18, 1.5, 1);
    block(colors.accentMuted, 54, 15, 8, 8, 4);
    block(colors.textPrimary, 66, 15, 44, 2, 1);
    block(colors.textMuted, 66, 20, 66, 1.5, 1);
    block(colors.surface, 70, 27, 74, 16, 5);
    block(colors.textSecondary, 77, 32, 54, 1.5, 1);
    block(colors.textMuted, 77, 37, 39, 1.5, 1);
    block(colors.surfaceElevated, 54, 48, 96, 10, 4);
    block(colors.textMuted, 60, 52, 33, 1.5, 1);
    block(colors.accent, 139, 50, 7, 6, 3);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WorkspacePreview oldDelegate) =>
      oldDelegate.colors != colors;
}

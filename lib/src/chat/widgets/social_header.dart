part of 'social_home.dart';

typedef _MenuEntry = ({IconData icon, String label, VoidCallback run});

/// Keep navigation available while reading. Floating feed updates only
/// occupy the scrollable body, including with larger system text.
class _SocialPage extends StatelessWidget {
  const _SocialPage({required this.header, required this.body});

  final _SocialHeader header;
  final Widget body;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final bar = Padding(
        padding: box.maxWidth > 680
            ? const EdgeInsets.fromLTRB(26, 26, 26, 6)
            : const EdgeInsets.fromLTRB(12, 4, 12, 6),
        child: header,
      );
      return Column(
        children: [
          if (box.maxHeight < 120)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight),
              child: SingleChildScrollView(child: bar),
            )
          else
            bar,
          Expanded(
            child: ClipRect(
              child: AtlasEnter(
                alpha: 0,
                ms: 180,
                offset: const Offset(0, 8),
                child: body,
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// The compact workspace delegates its global commands to the active page.
/// There must be a way out while capabilities are still being negotiated.
class _SocialHeader extends StatelessWidget {
  const _SocialHeader({
    required this.home,
    this.refresh,
    this.actions = const [],
    this.entries = const [],
  });

  final SocialHome home;
  final VoidCallback? refresh;
  final List<Widget> actions;
  final List<_MenuEntry> entries;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    const title = 'Ваше пространство';
    return LayoutBuilder(
      builder: (context, box) {
        final scaled = MediaQuery.textScalerOf(context).scale(18);
        final search = home.onSearch;
        final searchVisible =
            search != null &&
            box.maxWidth >= 44 * (3 + actions.length) + scaled * 9.9 + 12;
        final options = <_MenuEntry>[
          if (search != null && !searchVisible)
            (icon: Icons.search_rounded, label: 'Поиск', run: search),
          if (home.onStart case final start?)
            (
              icon: Icons.add_circle_outline_rounded,
              label: 'Начать общение',
              run: start,
            ),
          ...entries,
          if (refresh case final update?)
            (icon: Icons.refresh_rounded, label: 'Обновить ленту', run: update),
          if (home.onSettings case final settings?)
            (
              icon: Icons.settings_outlined,
              label: 'Настройки приложения',
              run: settings,
            ),
        ];
        final font = box.maxWidth > 600 ? 26.0 : 18.0;
        final free =
            box.maxWidth -
            44 *
                (1 +
                    actions.length +
                    (searchVisible ? 1 : 0) +
                    (options.isNotEmpty ? 1 : 0)) -
            8;
        final large = MediaQuery.textScalerOf(context).scale(font);
        final short = free < large * 8.5;
        return IconButtonTheme(
          data: IconButtonThemeData(
            style: IconButton.styleFrom(
              minimumSize: const Size.square(44),
              padding: const EdgeInsets.all(10),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          child: Row(
            key: const ValueKey('social.header'),
            children: [
              IconButton(
                key: const ValueKey('social.back'),
                tooltip: home.backLabel,
                onPressed: home.onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Semantics(
                  header: true,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      short ? 'Лента' : title,
                      semanticsLabel: title,
                      maxLines: short ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: font,
                        height: 1.18,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.55,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              if (searchVisible)
                IconButton(
                  tooltip: 'Поиск',
                  onPressed: search,
                  icon: const Icon(Icons.search_rounded),
                ),
              ...actions,
              if (options.isNotEmpty)
                PopupMenuButton<_MenuEntry>(
                  popUpAnimationStyle: AtlasMotion.menu(context),
                  key: const ValueKey('social.more'),
                  tooltip: 'Ещё',
                  position: PopupMenuPosition.under,
                  icon: const Icon(Icons.more_horiz_rounded),
                  onSelected: (entry) {
                    if (context.mounted) entry.run();
                  },
                  itemBuilder: (_) => [
                    for (final item in options)
                      PopupMenuItem(
                        value: item,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            children: [
                              Icon(item.icon, size: 20),
                              const SizedBox(width: 12),
                              Expanded(child: Text(item.label)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }
}

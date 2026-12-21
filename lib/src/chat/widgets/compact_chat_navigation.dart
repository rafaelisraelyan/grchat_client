part of 'chat_view.dart';

/// The conversation inherits the layout selected by the workspace, including
/// the sidebar breakpoint and hysteresis. Keep the same child on every resize.
class CompactChatNavigation extends InheritedWidget {
  const CompactChatNavigation({
    super.key,
    required this.enabled,
    required this.onBack,
    required this.onSearch,
    required this.onStart,
    required this.onSettings,
    required this.searchFocus,
    required super.child,
  });

  final bool enabled;
  final VoidCallback onBack, onSearch, onStart, onSettings;
  final FocusNode searchFocus;

  static CompactChatNavigation? of(BuildContext context) {
    final nav = context
        .dependOnInheritedWidgetOfExactType<CompactChatNavigation>();
    return nav?.enabled == true ? nav : null;
  }

  @override
  bool updateShouldNotify(CompactChatNavigation oldWidget) =>
      enabled != oldWidget.enabled ||
      (enabled &&
          (onBack != oldWidget.onBack ||
              onSearch != oldWidget.onSearch ||
              onStart != oldWidget.onStart ||
              onSettings != oldWidget.onSettings ||
              searchFocus != oldWidget.searchFocus));

  Widget get back => IconButton(
    key: const ValueKey('chat.back'),
    style: _compactButton,
    tooltip: 'Открыть навигацию',
    onPressed: onBack,
    icon: const Icon(Icons.arrow_back_rounded),
  ).labelOnly;

  List<_ChatCommand> get _commands => [
    (label: 'Поиск', icon: Icons.search_rounded, run: onSearch),
    (
      label: 'Начать общение',
      icon: Icons.add_circle_outline_rounded,
      run: onStart,
    ),
    (
      label: 'Настройки приложения',
      icon: Icons.settings_outlined,
      run: onSettings,
    ),
  ];
}

typedef _ChatCommand = ({String label, IconData icon, VoidCallback run});

final _compactButton = IconButton.styleFrom(
  minimumSize: const Size.square(44),
  padding: const EdgeInsets.all(10),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

Widget _commandLabel(_ChatCommand command) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 8),
  child: Row(
    children: [
      Icon(command.icon, size: 20),
      const SizedBox(width: 12),
      Expanded(child: Text(command.label)),
    ],
  ),
);

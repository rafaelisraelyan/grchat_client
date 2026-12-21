import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../settings/settings_screen.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/avatar.dart';
import '../../widgets/scroll_fade.dart';
import '../home_state.dart';
import '../workspace_folders.dart';

const collectionIcons = [
  Icons.folder_outlined,
  Icons.work_outline,
  Icons.people_outline,
  Icons.sports_esports_outlined,
  Icons.star_outline,
  Icons.bookmark_outline,
];

const systemIcons = {
  SystemCollection.all: Icons.dashboard_outlined,
  SystemCollection.personal: Icons.forum_outlined,
  SystemCollection.servers: Icons.dns_outlined,
  SystemCollection.channels: Icons.campaign_outlined,
};
Future<void> editWorkspaceFolders(BuildContext context, WidgetRef ref) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsScreen.folders()),
    );

class FolderManager extends ConsumerWidget {
  const FolderManager({super.key, required this.onEdit});
  final ValueChanged<WorkspaceFolder?> onEdit;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(workspaceFoldersProvider);
    final account = ref.watch(sessionProvider)?.userId;
    final current = account != null;
    final colors = GrchatColors.of(context);
    final actions = ref.read(workspaceFoldersProvider.notifier);
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Системные разделы',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
          GrchatSurface(
            key: const ValueKey('folders.system'),
            radius: 16,
            color: colors.bgSidebar,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Wrap(
                alignment: WrapAlignment.spaceAround,
                spacing: 16,
                runSpacing: 12,
                children: [
                  for (final group in SystemCollection.values)
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          systemIcons[group],
                          size: 26,
                          color: colors.accent,
                        ),
                        const SizedBox(height: 6),
                        Text(group.title),
                      ],
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 26),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 8,
            children: [
              Text('Мои папки', style: Theme.of(context).textTheme.titleMedium),
              FilledButton.icon(
                key: const ValueKey('folders.new'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.standard,
                  minimumSize: const Size(100, 42),
                ),
                onPressed: current ? () => onEdit(null) : null,
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Новая папка'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (state.items.isEmpty)
            const Text(
              'Соберите переписки, серверы и каналы по темам. Одно место можно добавить в несколько папок.',
            ),
          for (final (index, folder) in state.items.indexed)
            ListTile(
              leading: CircleAvatar(
                backgroundColor: colors.accentMuted,
                child: Icon(collectionIcons[folder.icon], color: colors.accent),
              ),
              title: Text(
                folder.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text('Мест: ${folder.entries.length}'),
              onTap: current ? () => onEdit(folder) : null,
              trailing: PopupMenuButton<String>(
                popUpAnimationStyle: AtlasMotion.menu(context),
                tooltip: 'Действия папки ${folder.name}',
                enabled: current,
                onSelected: (action) {
                  if (ref.read(sessionProvider)?.userId != account) return;
                  switch (action) {
                    case 'edit':
                      onEdit(folder);
                    case 'up':
                      actions.move(index, -1);
                    case 'down':
                      actions.move(index, 1);
                    case 'delete':
                      actions.delete(index);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'edit',
                    child: Text('Редактировать'),
                  ),
                  if (index > 0)
                    const PopupMenuItem(value: 'up', child: Text('Выше')),
                  if (index + 1 < state.items.length)
                    const PopupMenuItem(value: 'down', child: Text('Ниже')),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Text('Удалить папку'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class FolderEditor extends ConsumerStatefulWidget {
  const FolderEditor({super.key, required this.folder, required this.close});
  final WorkspaceFolder? folder;
  final VoidCallback close;
  @override
  ConsumerState<FolderEditor> createState() => _FolderEditorState();
}

class _FolderEditorState extends ConsumerState<FolderEditor> {
  late final account = ref.read(sessionProvider)?.userId;
  late final connection = ref.read(connectionProvider);
  final _nameKey = GlobalKey(), _listKey = GlobalKey();
  final _search = TextEditingController();
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Map<String, String> get entryLabels {
    final home = ref.watch(homeStateProvider);
    return {
      for (final dm in home.dms)
        'd:${dm.id}':
            '${dm.isGroup ? 'Группа' : 'Личные'} · ${dm.title(account ?? '')}',

      for (final item in home.communities)
        'server:${item.id}': 'Сервер · ${item.name}',
      for (final item in home.myChannels)
        'channel:${item.id}': 'Канал · ${item.name}',
    };
  }

  void _commit() {
    if (account == null ||
        ref.read(sessionProvider)?.userId != account ||
        !identical(connection, ref.read(connectionProvider))) {
      return;
    }
    final original = widget.folder;
    final index = original == null
        ? null
        : ref
              .read(workspaceFoldersProvider)
              .items
              .indexWhere((f) => f.id == original.id);
    if (index == -1) return;
    ref.read(workspaceFoldersProvider.notifier).save(index, (
      id: original?.id ?? '',
      name: _name.trim(),
      icon: _icon,
      entries: List<String>.unmodifiable(_entries),
    ));
    widget.close();
  }

  late int _icon = widget.folder?.icon ?? 0;
  late String _name = widget.folder?.name ?? '';
  String _query = '';
  late final _entries = [...?widget.folder?.entries];
  void _move(int i, int shift) =>
      setState(() => _entries.insert(i + shift, _entries.removeAt(i)));

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);

    final labels = entryLabels;
    if (ref.watch(sessionProvider)?.userId != account ||
        !identical(connection, ref.watch(connectionProvider))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.close();
      });
      return const SizedBox.shrink();
    }
    final identity = GrchatSurface(
      key: _nameKey,
      radius: 18,
      color: colors.bgSidebar,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Название папки',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  '${_name.characters.length} / 40',
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                CircleAvatar(
                  radius: 32,
                  backgroundColor: colors.accentMuted,
                  child: Icon(
                    collectionIcons[_icon],
                    color: colors.accent,
                    size: 34,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    key: const ValueKey('folder.name'),
                    initialValue: _name,
                    autofocus: true,
                    maxLength: 40,
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: 'Например, Работа',
                    ),
                    onChanged: (v) => setState(() => _name = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 5,
              runSpacing: 6,
              children: [
                for (final (i, icon) in collectionIcons.indexed)
                  IconButton(
                    isSelected: i == _icon,
                    style: IconButton.styleFrom(
                      backgroundColor: i == _icon
                          ? Theme.of(context).colorScheme.primary
                                .withValues(alpha: .14)
                          : null,
                    ),
                    tooltip: const [
                      'Папка',
                      'Работа',
                      'Люди',
                      'Игры',
                      'Звезда',
                      'Закладка',
                    ][i],
                    onPressed: () => setState(() => _icon = i),
                    icon: Icon(icon),
                  ),
              ],
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
    final places = Column(
      key: _listKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _search,
          key: const ValueKey('folder.filter'),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Найти место',
          ),
          onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
        ),
        const SizedBox(height: 12),
        Text(
          'Выбрано · ${_entries.length}',
          style: TextStyle(color: colors.accent, fontWeight: FontWeight.w700),
        ),
        for (final (i, id) in _entries.indexed)
          Row(
            children: [
              Avatar((labels[id] ?? '?').split(' · ').last, radius: 16),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  labels[id] ?? 'Недоступное место',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: 'Выше',
                onPressed: i > 0 ? () => _move(i, -1) : null,
                icon: const Icon(Icons.arrow_upward, size: 18),
              ),
              IconButton(
                tooltip: 'Ниже',
                onPressed: i < _entries.length - 1 ? () => _move(i, 1) : null,
                icon: const Icon(Icons.arrow_downward, size: 18),
              ),
              IconButton(
                tooltip: 'Исключить из папки',
                onPressed: () => setState(() => _entries.removeAt(i)),
                icon: const Icon(Icons.remove_circle_outline, size: 18),
              ),
            ],
          ),
        for (final group in {
          'd:': 'Переписки',
          'server:': 'Серверы',
          'channel:': 'Каналы',
        }.entries)
          if (labels.entries.any(
            (e) =>
                e.key.startsWith(group.key) &&
                !_entries.contains(e.key) &&
                e.value.toLowerCase().contains(_query),
          )) ...[
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  group.value,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
            for (final e in labels.entries)
              if (e.key.startsWith(group.key) &&
                  !_entries.contains(e.key) &&
                  e.value.toLowerCase().contains(_query))
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Avatar(e.value.split(" · ").last, radius: 16),
                  title: Text(
                    e.value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: false,
                  onChanged: (_) => setState(() => _entries.add(e.key)),
                ),
          ],
        if (_query.isNotEmpty &&
            !labels.values.any((v) => v.toLowerCase().contains(_query)))
          const Text('Ничего не найдено'),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                key: const ValueKey('folder.back'),
                tooltip: 'К папкам',
                onPressed: widget.close,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.folder == null ? 'Новая папка' : 'Редактировать папку',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final wide =
                    box.maxWidth >= 720 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 21;
                if (!wide) {
                  return ScrollFoot(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(bottom: 18),
                      child: Column(
                        children: [
                          identity,
                          const SizedBox(height: 16),
                          places,
                        ],
                      ),
                    ),
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: (box.maxWidth * .43).clamp(320, 400),
                      child: SingleChildScrollView(
                        primary: false,
                        child: identity,
                      ),
                    ),
                    const SizedBox(width: 26),
                    Expanded(
                      child: SingleChildScrollView(
                        primary: false,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 10),
                          child: places,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              spacing: 12,
              children: [
                TextButton(
                  onPressed: widget.close,
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  key: const ValueKey('folder.save'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.standard,
                    minimumSize: const Size(124, 42),
                  ),
                  onPressed: _name.trim().isEmpty ? null : _commit,
                  child: const Text('Сохранить'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

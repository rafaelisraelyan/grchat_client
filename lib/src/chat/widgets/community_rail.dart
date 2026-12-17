import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/theme.dart';
import '../adaptive_workspace.dart';
import '../home_state.dart';
import '../workspace_folders.dart';
import 'workspace_folder_dialog.dart';

class CommunityRail extends ConsumerWidget {
  const CommunityRail({
    super.key,
    required this.onAddServer,
    this.expanded = false,
    this.drawer = false,
    this.onBrowse,
    this.onHome,
  });

  final VoidCallback onAddServer;
  final bool expanded;
  final bool drawer;
  final VoidCallback? onBrowse, onHome;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(homeStateProvider);
    final state = ref.read(homeStateProvider.notifier);
    final colors = GrchatColors.of(context);
    final folders = ref.watch(workspaceFoldersProvider);
    final prefs = ref.read(workspaceFoldersProvider.notifier);
    int unread(WorkspaceFolders scope) {
      final keys = {
        for (final dm in data.dms)
          if (scope.permits('d:${dm.id}')) 'd:${dm.id}',
        for (final server in data.communities)
          if (scope.permits('server:${server.id}'))
            for (final room in server.channels) 'c:${room.id}',
        for (final ch in data.myChannels)
          if (scope.permits('channel:${ch.id}')) 'c:${ch.id}',
      };
      return keys.fold(0, (sum, key) => sum + (data.unread[key] ?? 0));
    }

    void browse(int? index, [SystemCollection system = SystemCollection.all]) {
      prefs.select(index, system: system);
      state.browseCommunity(null);
      onBrowse?.call();
      if (index == null && system == SystemCollection.all) onHome?.call();
    }

    Widget item(
      String label,
      IconData icon,
      int count,
      bool selected,
      VoidCallback tap,
    ) {
      final ink = selected ? colors.accent : colors.textSecondary;
      if (drawer) {
        return ListTile(
          selected: selected,
          selectedColor: colors.accent,
          selectedTileColor: colors.surfaceSelected,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          leading: Icon(icon),
          title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: count == 0 ? null : Badge.count(count: count),
          onTap: tap,
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Material(
          color: selected ? colors.surfaceSelected : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: Tooltip(
            message: label,
            child: InkWell(
              onTap: tap,
              borderRadius: BorderRadius.circular(14),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  if (selected)
                    Positioned(
                      left: -4,
                      child: Container(
                        width: 3,
                        height: 26,
                        decoration: BoxDecoration(
                          color: colors.accent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: 10,
                      horizontal: expanded ? 5 : 1,
                    ),
                    child: Column(
                      children: [
                        Badge.count(
                          count: count,
                          isLabelVisible: count > 0,
                          backgroundColor: colors.accent,
                          textColor: colors.onAccent,
                          child: Icon(icon, color: ink, size: 25),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: selected
                                ? FontWeight.w700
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
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: drawer
          ? double.infinity
          : AdaptiveWorkspaceLayout.scaledRailWidth(
              expanded,
              MediaQuery.textScalerOf(context).scale(14) / 14,
            ),
      child: Material(
        color: Color.lerp(colors.bgSidebar, colors.surface, .48),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final pin =
                      !drawer &&
                      box.maxHeight >=
                          355 * MediaQuery.textScalerOf(context).scale(11) / 11;
                  final fixed = [
                    for (final group in SystemCollection.values)
                      item(
                        group.title,
                        systemIcons[group]!,
                        unread((
                          items: folders.items,
                          selected: null,
                          system: group,
                        )),
                        folders.selected == null && folders.system == group,
                        () => browse(null, group),
                      ),
                    const SizedBox(height: 10),
                  ];
                  final list = ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 8,
                    ),
                    children: [
                      if (!pin) ...fixed,
                      for (final (index, folder) in folders.items.indexed)
                        DragTarget<String>(
                          key: ValueKey(folder.id),
                          onWillAcceptWithDetails: (d) =>
                              !folder.entries.contains(d.data) &&
                              (d.data.startsWith('d:') ||
                                  d.data.startsWith('server:') ||
                                  d.data.startsWith('channel:')),
                          onAcceptWithDetails: (d) =>
                              prefs.include(folder.id, d.data),
                          builder: (_, incoming, _) => item(
                            folder.name,
                            collectionIcons[folder.icon],
                            unread((
                              items: folders.items,
                              selected: index,
                              system: folders.system,
                            )),
                            incoming.isNotEmpty || folders.selected == index,
                            () => browse(index),
                          ),
                        ),
                      const SizedBox(height: 12),
                      if (drawer)
                        ListTile(
                          leading: const Icon(Icons.create_new_folder_outlined),
                          title: const Text('Управление папками'),
                          onTap: () => editWorkspaceFolders(context, ref),
                        )
                      else
                        IconButton.filledTonal(
                          style: IconButton.styleFrom(
                            backgroundColor: colors.accentMuted,
                            foregroundColor: colors.accent,
                          ),
                          tooltip: 'Папки навигации',
                          onPressed: () => editWorkspaceFolders(context, ref),
                          icon: const Icon(
                            Icons.create_new_folder_outlined,
                            size: 21,
                          ),
                        ).labelOnly,
                    ],
                  );
                  if (!pin) return list;
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(5, 10, 5, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: fixed,
                        ),
                      ),
                      Expanded(child: list),
                    ],
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: drawer
                  ? FilledButton.tonalIcon(
                      onPressed: onAddServer,
                      icon: const Icon(Icons.add),
                      label: const Text('Создать пространство'),
                    )
                  : IconButton.filledTonal(
                      tooltip: 'Создать сервер / войти по инвайту',
                      onPressed: onAddServer,
                      icon: const Icon(Icons.add_rounded),
                    ).labelOnly,
            ),
          ],
        ),
      ),
    );
  }
}

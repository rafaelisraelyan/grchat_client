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

    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    final step = 70.0 + 20 * (scale - 1).clamp(0, 2);
    final reduce = MediaQuery.disableAnimationsOf(context);
    Widget item(
      String label,
      IconData icon,
      int count,
      bool selected,
      VoidCallback tap, {
      bool pinned = false,
    }) {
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
      return SizedBox(
        height: step,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 5),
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
                    if (selected && (folders.selected != null || !pinned))
                      Positioned(
                        left: -5,
                        child: Container(
                          width: 3,
                          height: 28,
                          color: colors.accent,
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: 7,
                        horizontal: expanded ? 5 : 1,
                      ),
                      child: Column(
                        children: [
                          Badge.count(
                            count: count,
                            maxCount: 99,
                            offset: const Offset(5, -5),
                            isLabelVisible: count > 0,
                            backgroundColor: colors.accent,
                            textColor: colors.onAccent,
                            child: Icon(icon, color: ink, size: 22),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 12,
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
        color: colors.bgRail,
        child: Column(
          children: [
            if (!drawer)
              SizedBox(
                height: 64,
                child: Center(
                  child: Semantics(
                    label: 'GRChat',
                    child: CircleAvatar(
                      radius: 17,
                      backgroundColor: colors.accent,
                      child: Icon(
                        Icons.graphic_eq_rounded,
                        color: colors.onAccent,
                        size: 23,
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final pin = !drawer && box.maxHeight >= step * 5;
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
                        pinned: pin,
                      ),
                    const Divider(height: 10, indent: 12, endIndent: 12),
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
                          builder: (_, incoming, _) => GestureDetector(
                            onSecondaryTap: () =>
                                editWorkspaceFolders(context, ref),
                            child: item(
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
                        ),
                      Tooltip(
                        message: 'Папки навигации',
                        child: item(
                          drawer ? 'Управление папками' : 'Добавить',
                          Icons.create_new_folder_outlined,
                          0,
                          false,
                          () => editWorkspaceFolders(context, ref),
                        ),
                      ),
                    ],
                  );
                  if (!pin) return list;
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: fixed,
                            ),
                            if (folders.selected == null)
                              AnimatedPositioned(
                                duration: reduce
                                    ? Duration.zero
                                    : const Duration(milliseconds: 180),
                                curve: const Cubic(0, 0, .58, 1),
                                left: -6,
                                top:
                                    folders.system.index * step +
                                    (step - 33) / 2,
                                child: Container(
                                  width: 3,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: colors.accent,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(child: list),
                    ],
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: drawer
                  ? FilledButton.tonalIcon(
                      onPressed: onAddServer,
                      icon: const Icon(Icons.add),
                      label: const Text('Создать пространство'),
                    )
                  : IconButton.filled(
                      style: IconButton.styleFrom(
                        backgroundColor: colors.accent,
                        foregroundColor: colors.onAccent,
                        fixedSize: const Size.square(48),
                        iconSize: 28,
                      ),
                      tooltip: 'Начать общение',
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

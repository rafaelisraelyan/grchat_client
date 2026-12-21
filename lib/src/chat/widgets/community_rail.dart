import '../../widgets/atlas_motion.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/action_hints.dart';
import '../../app/theme.dart';
import '../adaptive_workspace.dart';
import '../home_state.dart';
import '../workspace_folders.dart';
import 'atlas_navigation_item.dart';
import 'workspace_folder_dialog.dart';

class CommunityRail extends ConsumerWidget {
  const CommunityRail({
    super.key,
    required this.onAddServer,
    this.expanded = false,
    this.horizontal = false,
    this.onBrowse,
    this.onHome,
  });

  final VoidCallback onAddServer;
  final bool expanded;
  final bool horizontal;
  final VoidCallback? onBrowse, onHome;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(
      homeStateProvider.select(
        (s) => (
          dms: s.dms,
          communities: s.communities,
          myChannels: s.myChannels,
          unread: s.unread,
        ),
      ),
    );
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
    }

    final scaler = MediaQuery.textScalerOf(context);
    final step = AtlasNavigationItem.extent(scaler, horizontal: horizontal);
    final reduce = MediaQuery.disableAnimationsOf(context);
    Widget item(
      String label,
      IconData icon,
      int count,
      bool selected,
      VoidCallback tap, {
      String? hint,
      Key? key,
    }) => SizedBox(
      height: step,
      child: Padding(
        padding: horizontal
            ? const EdgeInsets.symmetric(horizontal: 1, vertical: 2)
            : const EdgeInsets.only(bottom: 5),
        child: AtlasNavigationItem(
          key: key,
          label: label,
          hint: hint,
          icon: icon,
          count: count,
          selected: selected,
          horizontal: horizontal,
          onTap: tap,
        ),
      ),
    );
    final groups = [
      for (final group in SystemCollection.values)
        item(
          group.title,
          systemIcons[group]!,
          unread((items: folders.items, selected: null, system: group)),
          folders.selected == null && folders.system == group ||
              horizontal &&
                  folders.selected != null &&
                  group == SystemCollection.personal,
          () => browse(null, group),
          key: ValueKey('atlas.section.${group.name}'),
        ),
    ];
    if (horizontal) {
      final actions = [
        ...groups,
        item(
          'Создать',
          Icons.add_rounded,
          0,
          false,
          onAddServer,
          key: const ValueKey('atlas.section.create'),
          hint: 'Начать общение',
        ),
      ];
      return Material(
        color: colors.bgRail,
        child: LayoutBuilder(
          key: const ValueKey('atlas.navigation.horizontal'),
          builder: (context, box) {
            // Reserve enough room for the corner badge and the longest Russian
            // label. Keep creation visible even at large text settings.
            final minCell = 2 + scaler.scale(11) * 4.6;
            final single = box.maxWidth >= minCell * actions.length;
            final columns = single ? actions.length : 3;
            final cell = box.maxWidth / columns;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (int i = 0; i < actions.length; i += columns)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final action in actions.skip(i).take(columns))
                        SizedBox(width: cell, child: action),
                    ],
                  ),
              ],
            );
          },
        ),
      );
    }
    return SizedBox(
      width: AdaptiveWorkspaceLayout.scaledRailWidth(
        expanded,
        scaler.scale(14) / 14,
      ),
      child: Material(
        color: colors.bgRail,
        child: Column(
          children: [
            SizedBox(
              height: 64,
              child: Center(
                child: AtlasInteraction(
                  child: IconButton.filled(
                    tooltip: 'Ваше пространство',
                    style: IconButton.styleFrom(
                      fixedSize: const Size.square(42),
                      backgroundColor: colors.accent,
                      foregroundColor: colors.onAccent,
                    ),
                    onPressed: onHome,
                    icon: const AtlasPart(
                      scale: 1.055,
                      press: .89,
                      ms: 190,
                      child: Icon(Icons.graphic_eq_rounded, size: 23),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final pin = box.maxHeight >= step * 5;
                  final fixed = [
                    ...groups,
                    const Divider(height: 10, indent: 12, endIndent: 12),
                  ];
                  final list = ListView(
                    padding: EdgeInsets.fromLTRB(
                      6,
                      pin && folders.items.isNotEmpty ? 0 : 8,
                      6,
                      8,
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
                      item(
                        'Добавить',
                        Icons.create_new_folder_outlined,
                        0,
                        false,
                        () => editWorkspaceFolders(context, ref),
                        hint: 'Папки навигации',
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
                                    : const Duration(milliseconds: 230),
                                curve: AtlasMotion.out,
                                left: -6,
                                top:
                                    folders.system.index * step +
                                    (step - 33) / 2,
                                child: AtlasEnter(
                                  key: const ValueKey('atlas.marker'),
                                  trigger: folders.system,
                                  onMount: false,
                                  ms: 230,
                                  alpha: 1,
                                  scaleY: .74,
                                  child: Container(
                                    width: 3,
                                    height: 28,
                                    decoration: BoxDecoration(
                                      color: colors.accent,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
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
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: AtlasInteraction(
                child: IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    fixedSize: const Size.square(48),
                    iconSize: 28,
                  ),
                  tooltip: 'Начать общение',
                  onPressed: onAddServer,
                  icon: const AtlasPart(
                    scale: 1.08,
                    angle: -9,
                    press: .89,
                    child: Icon(Icons.add_rounded),
                  ),
                ).labelOnly,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

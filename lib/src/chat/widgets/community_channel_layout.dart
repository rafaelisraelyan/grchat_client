import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../community_layout.dart';
import '../home_state.dart';
import '../models.dart';
import 'server_panel_style.dart';

class CommunityChannelLayoutView extends ConsumerStatefulWidget {
  const CommunityChannelLayoutView({
    super.key,
    required this.communityId,
    required this.channels,
    required this.channelBuilder,
    required this.fallback,
    this.onEditChannelAccess,
    this.collapsedCategories,
    this.management = false,
  });

  final String communityId;
  final List<Channel> channels;
  final Widget Function(Channel) channelBuilder;
  final Widget fallback;
  final ValueChanged<Channel>? onEditChannelAccess;
  final bool management;
  final Set<({String communityId, String? categoryId})>? collapsedCategories;

  @override
  ConsumerState<CommunityChannelLayoutView> createState() =>
      _CommunityChannelLayoutViewState();
}

class _CommunityChannelLayoutViewState
    extends ConsumerState<CommunityChannelLayoutView> {
  final _localCollapse = <({String communityId, String? categoryId})>{};
  Set<({String communityId, String? categoryId})> get _collapsed =>
      widget.collapsedCategories ?? _localCollapse;
  bool _creatingChannel = false;
  bool _editing = false;

  @override
  void didUpdateWidget(CommunityChannelLayoutView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final id = widget.communityId;
    if (oldWidget.communityId == id &&
        !setEquals(
          oldWidget.channels.map((channel) => channel.id).toSet(),
          widget.channels.map((channel) => channel.id).toSet(),
        )) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.communityId == id) {
          ref.read(communityLayoutProvider(id).notifier).refresh();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final supported = ref.watch(communityLayoutSupportedProvider).value == true;
    final provider = communityLayoutProvider(widget.communityId);
    final state = ref.watch(provider);
    final layout = state.snapshot;
    final actions = ref.read(provider.notifier);
    if (layout == null) {
      if (state.unavailable) {
        return Center(
          child: TextButton(
            onPressed: supported ? actions.reload : null,
            child: const Text('Повторить загрузку каналов'),
          ),
        );
      }
      if (!supported) return widget.fallback;
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: 'Загрузка каналов'),
      );
    }
    final groups = layout.groups(widget.channels);
    final editing = layout.canManage && (widget.management || _editing);
    final canEdit =
        supported &&
        layout.canManage &&
        !state.saving &&
        !state.loading &&
        !state.unavailable;

    final showControls = layout.canManage || state.unavailable;
    final controls = Wrap(
      spacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (layout.canManage && !widget.management)
          TextButton.icon(
            onPressed: canEdit
                ? () => setState(() => _editing = !_editing)
                : null,
            icon: const Icon(Icons.edit_outlined, size: 17),
            label: Text(editing ? 'Завершить' : 'Управление каналами'),
            style: TextButton.styleFrom(
              foregroundColor: GrchatColors.of(context).textSecondary,
              backgroundColor: editing
                  ? GrchatColors.of(context).surfaceSelected
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              textStyle: ServerPanelStyle.management,
            ),
          ),
        if (editing) ...[
          IconButton(
            style: _compactAction,
            onPressed: canEdit ? () => _save(actions) : null,
            tooltip: 'Создать категорию',
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
          ).labelOnly,
          IconButton(
            style: _compactAction,
            onPressed: canEdit ? () => _createChannel(actions) : null,
            tooltip: 'Создать канал',
            icon: const Icon(Icons.add, size: 18),
          ).labelOnly,
        ],
        if (state.unavailable)
          IconButton(
            style: _compactAction,
            onPressed: actions.reload,
            tooltip: 'Обновить категории',
            icon: const Icon(Icons.refresh, size: 18),
          ).labelOnly,
        if (state.saving)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                semanticsLabel: 'Сохранение структуры каналов',
              ),
            ),
          ),
      ],
    );
    final divider = Divider(
      height: 8,
      color: GrchatColors.of(context).borderSubtle,
    );
    final list = ListView(
      key: PageStorageKey('community-layout-${widget.communityId}'),
      primary: false,
      shrinkWrap: widget.management,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
      children: [
        for (final (index, group) in groups.indexed)
          ..._group(group, index - 1, layout, actions, canEdit, editing),
        if (editing && layout.categories.isNotEmpty)
          _LayoutDrop(
            accepts: (data) => canEdit && data.kind == _DragKind.category,
            onDrop: (data) =>
                _run(() => actions.moveCategory(data.id, beforeId: null)),
            child: const SizedBox(height: 12, width: double.infinity),
          ),
        if (widget.management && showControls) ...[divider, controls],
      ],
    );
    if (widget.management || !showControls) return list;

    // Scrolling rooms must not hide the edit/finish action. If a keyboard
    // or a large text scale leaves little height, allow the actions to
    // scroll independently and keep room for the channel list itself.
    return LayoutBuilder(
      builder: (context, box) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * .55),
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: controls,
            ),
          ),
          if (box.maxHeight >= 32) divider,
          Expanded(child: list),
        ],
      ),
    );
  }

  List<Widget> _group(
    CommunityChannelGroup group,
    int categoryIndex,
    CommunityLayoutSnapshot layout,
    CommunityLayout actions,
    bool canEdit,
    bool editing,
  ) {
    final category = group.category;
    if (category == null) {
      return [
        if (widget.management && group.channels.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Без категории',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        for (final (index, channel) in group.channels.indexed)
          _channel(channel, index, group, layout, actions, canEdit, editing),
        if (editing && layout.categories.isNotEmpty)
          _LayoutDrop(
            key: const ValueKey('community-uncategorized-end'),
            accepts: (data) => canEdit && data.kind == _DragKind.channel,
            onDrop: (data) => _run(
              () => actions.moveChannel(
                data.id,
                categoryId: null,
                beforeId: null,
              ),
            ),
            child: const SizedBox(height: 12, width: double.infinity),
          ),
      ];
    }

    final collapsedKey = (
      communityId: widget.communityId,
      categoryId: category.id,
    );
    final collapsed = _collapsed.contains(collapsedKey);
    final label = category.name;
    Widget heading = _LayoutActions<_CategoryAction>(
      enabled: canEdit,
      showMenu: editing,
      editing: editing,
      tooltip: 'Действия категории $label',
      onSelected: (action) => _categoryMenu(
        action,
        category,
        categoryIndex,
        layout.categories,
        actions,
      ),
      items: (_) => [
        const PopupMenuItem(
          value: _CategoryAction.createChannel,
          child: Text('Создать канал'),
        ),
        const PopupMenuItem(
          value: _CategoryAction.rename,
          child: Text('Переименовать'),
        ),
        PopupMenuItem(
          value: _CategoryAction.up,
          enabled: categoryIndex > 0,
          child: const Text('Выше'),
        ),
        PopupMenuItem(
          value: _CategoryAction.down,
          enabled: categoryIndex + 1 < layout.categories.length,
          child: const Text('Ниже'),
        ),
        const PopupMenuItem(
          value: _CategoryAction.delete,
          child: Text('Удалить категорию'),
        ),
      ],
      trailing: editing
          ? IconButton(
              tooltip: 'Создать канал в категории $label',
              onPressed: canEdit
                  ? () => _createChannel(actions, category)
                  : null,
              style: _compactAction,
              icon: const Icon(Icons.add, size: 17),
            ).labelOnly
          : null,
      height: ServerPanelStyle.categoryHeight(context),
      lead: editing
          ? _LayoutDragHandle(
              data: _LayoutDrag(_DragKind.category, category.id),
              label: label,
              hint: 'Перетащить категорию',
              enabled: canEdit,
              height: ServerPanelStyle.categoryHeight(context),
            )
          : null,
      child: Semantics(
        expanded: !collapsed,
        child: Tooltip(
          message: collapsed ? 'Развернуть $label' : 'Свернуть $label',
          child: InkWell(
            borderRadius: BorderRadius.circular(GrchatRadius.row),
            onTap: () => setState(() {
              if (collapsed) {
                _collapsed.remove(collapsedKey);
              } else {
                _collapsed.add(collapsedKey);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Row(
                children: [
                  Icon(
                    collapsed ? Icons.chevron_right : Icons.expand_more,
                    size: 16,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: ServerPanelStyle.category,
                        color: GrchatColors.of(context).textSecondary,
                        fontWeight: FontWeight.w600,
                        letterSpacing: widget.management ? 0 : .35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ).labelOnly,
      ),
    );
    if (editing) {
      heading = _LayoutDrop(
        groupTarget: true,
        accepts: (data) => switch (data.kind) {
          _DragKind.category => canEdit && data.id != category.id,
          _DragKind.channel => canEdit,
        },
        onDrop: (data) => _run(
          () => switch (data.kind) {
            _DragKind.category => actions.moveCategory(
              data.id,
              beforeId: category.id,
            ),
            _DragKind.channel => actions.moveChannel(
              data.id,
              categoryId: category.id,
              beforeId: null,
            ),
          },
        ),
        child: heading,
      );
    }
    return [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: KeyedSubtree(
          key: ValueKey(('channel-group', category.id)),
          child: heading,
        ),
      ),
      if (!collapsed)
        for (final (index, channel) in group.channels.indexed)
          _channel(channel, index, group, layout, actions, canEdit, editing),
    ];
  }

  Widget _channel(
    Channel channel,
    int index,
    CommunityChannelGroup group,
    CommunityLayoutSnapshot layout,
    CommunityLayout actions,
    bool canEdit,
    bool editing,
  ) {
    final row = widget.channelBuilder(channel);
    final categoryId = group.category?.id;
    if (!editing) {
      return KeyedSubtree(key: ValueKey(channel.id), child: row);
    }
    return _LayoutDrop(
      key: ValueKey(channel.id),
      accepts: (data) =>
          editing &&
          canEdit &&
          data.kind == _DragKind.channel &&
          data.id != channel.id,
      onDrop: (data) => _run(
        () => actions.moveChannel(
          data.id,
          categoryId: categoryId,
          beforeId: channel.id,
        ),
      ),
      child: _LayoutActions<_ChannelAction>(
        enabled: canEdit,
        showMenu: true,
        editing: editing,
        height: widget.management ? 56 : ServerPanelStyle.roomHeight(context),
        tooltip: 'Действия канала ${channel.name}',
        lead: editing
            ? _LayoutDragHandle(
                data: _LayoutDrag(_DragKind.channel, channel.id),
                label: channel.name,
                hint: 'Перетащить канал',
                enabled: canEdit,
                height: widget.management
                    ? 56
                    : ServerPanelStyle.roomHeight(context),
              )
            : null,
        onSelected: (action) => _channelMenu(
          action,
          channel,
          index,
          group,
          layout.categories,
          actions,
        ),
        items: (_) => [
          PopupMenuItem(
            value: _ChannelAction.up,
            enabled: index > 0,
            child: const Text('Выше'),
          ),
          PopupMenuItem(
            value: _ChannelAction.down,
            enabled: index + 1 < group.channels.length,
            child: const Text('Ниже'),
          ),
          PopupMenuItem(
            value: _ChannelAction.destination,
            enabled: layout.categories.isNotEmpty,
            child: const Text('Переместить в категорию'),
          ),
          if (channel.type == 'text' && widget.onEditChannelAccess != null)
            const PopupMenuItem(
              value: _ChannelAction.access,
              child: Text('Права доступа'),
            ),
        ],
        child: row,
      ),
    );
  }

  Future<void> _categoryMenu(
    _CategoryAction action,
    CommunityCategory category,
    int index,
    List<CommunityCategory> ordered,
    CommunityLayout actions,
  ) async {
    switch (action) {
      case _CategoryAction.createChannel:
        await _createChannel(actions, category);
      case _CategoryAction.rename:
        await _save(actions, category);
      case _CategoryAction.up:
        await _run(
          () => actions.moveCategory(
            category.id,
            beforeId: ordered[index - 1].id,
          ),
        );
      case _CategoryAction.down:
        await _run(
          () => actions.moveCategory(
            category.id,
            beforeId: index + 2 < ordered.length ? ordered[index + 2].id : null,
          ),
        );
      case _CategoryAction.delete:
        final confirmed = await showEscDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Удалить «${category.name}»?'),
            content: const Text(
              'Каналы останутся в начале списка без категории.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Удалить категорию'),
              ),
            ],
          ),
        );
        if (confirmed == true && mounted) {
          await _run(() => actions.deleteCategory(category.id));
        }
    }
  }

  Future<void> _channelMenu(
    _ChannelAction action,
    Channel channel,
    int index,
    CommunityChannelGroup group,
    List<CommunityCategory> categories,
    CommunityLayout actions,
  ) async {
    final categoryId = group.category?.id;
    switch (action) {
      case _ChannelAction.up:
        await _run(
          () => actions.moveChannel(
            channel.id,
            categoryId: categoryId,
            beforeId: group.channels[index - 1].id,
          ),
        );
      case _ChannelAction.down:
        await _run(
          () => actions.moveChannel(
            channel.id,
            categoryId: categoryId,
            beforeId: index + 2 < group.channels.length
                ? group.channels[index + 2].id
                : null,
          ),
        );
      case _ChannelAction.destination:
        final destination = await showEscDialog<({String? id})>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Переместить канал'),
            content: SizedBox(
              width: 300,
              height: math.min(320, (categories.length + 1) * 55.0),
              child: ListView(
                children: [
                  for (final option in <CommunityCategory?>[
                    null,
                    ...categories,
                  ])
                    ListTile(
                      title: Text(option?.name ?? 'Без категории'),
                      selected: option?.id == categoryId,
                      enabled: option?.id != categoryId,
                      onTap: () => Navigator.pop(context, (id: option?.id)),
                    ),
                ],
              ),
            ),
          ),
        );
        if (destination != null && mounted) {
          await _run(
            () => actions.moveChannel(
              channel.id,
              categoryId: destination.id,
              beforeId: null,
            ),
          );
        }
      case _ChannelAction.access:
        widget.onEditChannelAccess?.call(channel);
    }
  }

  Future<void> _createChannel(
    CommunityLayout actions, [
    CommunityCategory? category,
  ]) async {
    if (_creatingChannel) return;
    _creatingChannel = true;
    final id = widget.communityId;
    final provider = communityLayoutProvider(id);
    final repo = ref.read(chatRepositoryProvider);
    final home = ref.read(homeStateProvider.notifier);
    Future<void> refreshChannels() async {
      try {
        await home.refresh();
      } catch (_) {
        // The channel is already persisted. The next home refresh can retry.
      }
    }

    try {
      final success = await showEscDialog<bool>(
        context: context,
        builder: (_) => _CreateChannelDialog(
          category: category,
          create: (name, type) async {
            final channel = await repo.createChannel(
              communityId: id,
              name: name,
              type: type,
            );
            if (category == null && mounted) actions.refresh();
            unawaited(refreshChannels());
            return channel.channelId;
          },
          place: (channelId) async {
            if (!mounted || widget.communityId != id || category == null) {
              return false;
            }
            try {
              await actions.moveChannel(
                channelId,
                categoryId: category.id,
                beforeId: null,
              );
            } catch (_) {
              // The controller reloads the authoritative snapshot on failure.
            }
            if (!mounted || widget.communityId != id) return false;
            final positions = ref.read(provider).snapshot?.channels;
            return positions?.any(
                  (entry) =>
                      entry.channelId == channelId &&
                      entry.categoryId == category.id,
                ) ==
                true;
          },
        ),
      );
      if (success == false) {
        await refreshChannels();
        if (mounted && widget.communityId == id) actions.refresh();
      }
      if (mounted &&
          widget.communityId == id &&
          success == true &&
          category != null) {
        setState(
          () => _collapsed.remove((communityId: id, categoryId: category.id)),
        );
      }
    } finally {
      _creatingChannel = false;
    }
  }

  Future<void> _save(
    CommunityLayout actions, [
    CommunityCategory? category,
  ]) async {
    final name = await showEscDialog<String>(
      context: context,
      builder: (_) => _CategoryNameDialog(category: category),
    );
    if (name != null && mounted) {
      await _run(() => actions.saveCategory(name, categoryId: category?.id));
    }
  }

  Future<void> _run(Future<void> Function() task) async {
    try {
      await task();
    } on GrchatException catch (error) {
      if (!mounted) return;
      Toast.error(context, switch (error.code) {
        'FORBIDDEN' ||
        'NOT_MEMBER' ||
        'NO_PERMISSION' => 'Нет прав для изменения структуры',
        'CATEGORY_NOT_FOUND' ||
        'CHANNEL_NOT_FOUND' ||
        'NOT_FOUND' => 'Структура каналов уже изменилась',
        'INVALID_NAME' || 'BAD_NAME' => 'Название категории недопустимо',
        _ => 'Не удалось сохранить структуру каналов',
      });
    } catch (_) {
      if (mounted) {
        Toast.error(context, 'Не удалось сохранить структуру каналов');
      }
    }
  }
}

const _compactAction = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(28, 28)),
  padding: WidgetStatePropertyAll(EdgeInsets.zero),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

class _LayoutActions<T> extends StatefulWidget {
  const _LayoutActions({
    required this.enabled,
    required this.showMenu,
    required this.editing,
    required this.height,
    required this.tooltip,
    required this.items,
    required this.onSelected,
    required this.child,
    this.lead,
    this.trailing,
  });

  final bool enabled;
  final bool showMenu;
  final bool editing;
  final double height;
  final String tooltip;
  final PopupMenuItemBuilder<T> items;
  final PopupMenuItemSelected<T> onSelected;
  final Widget child;
  final Widget? lead;
  final Widget? trailing;

  @override
  State<_LayoutActions<T>> createState() => _LayoutActionsState<T>();
}

class _LayoutActionsState<T> extends State<_LayoutActions<T>> {
  final _menu = GlobalKey<PopupMenuButtonState<T>>();
  bool _hovered = false;
  bool _focused = false;

  Future<void> _openAt(TapDownDetails details) async {
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final point = overlay.globalToLocal(details.globalPosition);
    final action = await showMenu<T>(
      popUpAnimationStyle: AtlasMotion.menu(context),
      context: context,
      position: RelativeRect.fromSize(point & Size.zero, overlay.size),
      items: widget.items(context),
    );
    if (mounted && widget.enabled && action != null) {
      widget.onSelected(action);
    }
  }

  @override
  Widget build(BuildContext context) {
    final trailing = widget.trailing;
    final showActions = widget.editing || _hovered || _focused;
    return CallbackShortcuts(
      bindings: {
        if (widget.enabled && widget.showMenu) ...{
          const SingleActivator(LogicalKeyboardKey.contextMenu): () =>
              _menu.currentState?.showButtonMenu(),
          const SingleActivator(LogicalKeyboardKey.f10, shift: true): () =>
              _menu.currentState?.showButtonMenu(),
        },
      },
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onSecondaryTapDown: widget.enabled && widget.showMenu
                ? _openAt
                : null,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ?widget.lead,
                Expanded(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: widget.height),
                    child: widget.child,
                  ),
                ),
                if (trailing != null)
                  Visibility(
                    visible: showActions,
                    maintainState: true,
                    child: SizedBox(height: widget.height, child: trailing),
                  ),
                if (widget.showMenu)
                  Visibility(
                    visible: showActions,
                    maintainState: true,
                    child: SizedBox(
                      height: widget.height,
                      child: PopupMenuButton<T>(
                        popUpAnimationStyle: AtlasMotion.menu(context),
                        key: _menu,
                        tooltip: widget.tooltip,
                        icon: const Icon(Icons.more_horiz, size: 17),
                        padding: EdgeInsets.zero,
                        style: _compactAction,
                        enabled: widget.enabled,
                        onSelected: widget.onSelected,
                        itemBuilder: widget.items,
                      ).labelOnly,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _CategoryAction { createChannel, rename, up, down, delete }

enum _ChannelAction { up, down, destination, access }

enum _DragKind { category, channel }

class _LayoutDrag {
  const _LayoutDrag(this.kind, this.id);

  final _DragKind kind;
  final String id;
}

class _LayoutDragHandle extends StatelessWidget {
  const _LayoutDragHandle({
    required this.data,
    required this.label,
    required this.hint,
    required this.enabled,
    required this.height,
  });

  final _LayoutDrag data;
  final String label;
  final String hint;
  final bool enabled;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Draggable<_LayoutDrag>(
      data: data,
      maxSimultaneousDrags: enabled ? 1 : 0,
      feedback: Material(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(8),
        elevation: 3,
        child: SizedBox(
          width: 166,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
      ),
      child: Tooltip(
        message: hint,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.grab : SystemMouseCursors.basic,
          child: SizedBox(
            width: 19,
            height: height,
            child: Icon(
              Icons.drag_indicator,
              color: colors.textMuted,
              size: 15,
            ),
          ),
        ),
      ).labelOnly,
    );
  }
}

class _LayoutDrop extends StatelessWidget {
  const _LayoutDrop({
    super.key,
    required this.accepts,
    required this.onDrop,
    required this.child,
    this.groupTarget = false,
  });

  final bool Function(_LayoutDrag) accepts;
  final ValueChanged<_LayoutDrag> onDrop;
  final Widget child;
  final bool groupTarget;

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return DragTarget<_LayoutDrag>(
      onWillAcceptWithDetails: (details) => accepts(details.data),
      onAcceptWithDetails: (details) => onDrop(details.data),
      builder: (context, candidates, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: candidates.isEmpty
            ? const BoxDecoration()
            : BoxDecoration(
                color:
                    groupTarget && candidates.first?.kind == _DragKind.channel
                    ? colors.accent.withValues(alpha: 0.18)
                    : null,
                border: Border(top: BorderSide(color: colors.accent, width: 2)),
              ),
        child: child,
      ),
    );
  }
}

class _CreateChannelDialog extends StatefulWidget {
  const _CreateChannelDialog({
    this.initialType = "text",
    required this.category,
    required this.create,
    required this.place,
  });

  final CommunityCategory? category;
  final String initialType;
  final Future<String> Function(String name, String type) create;
  final Future<bool> Function(String channelId) place;

  @override
  State<_CreateChannelDialog> createState() => _CreateChannelDialogState();
}

class _CreateChannelDialogState extends State<_CreateChannelDialog> {
  final _name = TextEditingController();
  late String _type = widget.initialType;
  String? _createdId;
  String? _error;
  bool _confirmationLost = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _confirmationLost) return;
    final name = _name.text.trim();
    if (_createdId == null && (name.length < 2 || name.length > 32)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = _createdId ?? await widget.create(name, _type);
      _createdId = id;
      if (!mounted) return;
      if (widget.category == null || await widget.place(id)) {
        if (mounted) Navigator.pop(context, true);
        return;
      }
      if (!mounted) return;
      setState(
        () => _error = 'Канал создан. Перенос в категорию не подтверждён.',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _confirmationLost = _createdId == null && error is! GrchatException;
        _error = switch (error) {
          GrchatException(
            code: 'NO_PERMISSION' || 'FORBIDDEN' || 'NOT_MEMBER',
          ) =>
            'Нет прав для создания канала.',
          GrchatException(code: 'BAD_NAME' || 'INVALID_NAME') =>
            'Укажите название от 2 до 32 символов.',
          _ =>
            _confirmationLost
                ? 'Подтверждение потеряно. Проверьте список каналов.'
                : 'Не удалось создать канал.',
        };
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final category = widget.category;
    final canEdit = !_busy && _createdId == null && !_confirmationLost;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Создать канал'),
        scrollable: true,
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (category != null) ...[
                Text(category.name),
                const SizedBox(height: 8),
              ],
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(
                    value: 'text',
                    label: Text('Текстовый'),
                    icon: Icon(Icons.tag, size: 17),
                  ),
                  ButtonSegment(
                    value: 'voice',
                    label: Text('Голосовой'),
                    icon: Icon(Icons.volume_up_outlined, size: 17),
                  ),
                ],
                selected: {_type},
                onSelectionChanged: canEdit
                    ? (choice) => setState(() => _type = choice.single)
                    : null,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                autofocus: true,
                enabled: canEdit,
                maxLength: 32,
                decoration: const InputDecoration(labelText: 'Название канала'),
                onSubmitted: (_) => _submit(),
              ),
              if (_error case final error?)
                Semantics(liveRegion: true, child: Text(error)),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(_createdId == null ? 'Отмена' : 'Закрыть'),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _name,
            builder: (_, value, _) => FilledButton(
              onPressed: _busy
                  ? null
                  : _confirmationLost
                  ? () => Navigator.pop(context, false)
                  : (_createdId != null || value.text.trim().length >= 2)
                  ? _submit
                  : null,
              child: Text(
                _confirmationLost
                    ? 'Проверить список'
                    : _createdId == null
                    ? 'Создать'
                    : 'Повторить перенос',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryNameDialog extends StatefulWidget {
  const _CategoryNameDialog({required this.category});

  final CommunityCategory? category;

  @override
  State<_CategoryNameDialog> createState() => _CategoryNameDialogState();
}

class _CategoryNameDialogState extends State<_CategoryNameDialog> {
  late final _name = TextEditingController(text: widget.category?.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.category == null ? 'Создать категорию' : 'Переименовать категорию',
    ),
    content: TextField(
      controller: _name,
      autofocus: true,
      maxLength: 64,
      decoration: const InputDecoration(labelText: 'Название', counterText: ''),
      onSubmitted: (_) => _submit(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _name,
        builder: (_, value, _) => FilledButton(
          onPressed: value.text.trim().isEmpty ? null : _submit,
          child: const Text('Сохранить'),
        ),
      ),
    ],
  );
}

Future<void> launchRoom(
  BuildContext context,
  WidgetRef ref,
  String id,
  String kind,
) async {
  final provider = communityLayoutProvider(id);
  final actions = ref.read(provider.notifier);
  bool allowed() =>
      context.mounted &&
      ref.read(homeStateProvider).activeCommunityId == id &&
      ref.read(provider).snapshot?.canManage == true;
  if (!allowed()) return;
  if (kind == 'categories') {
    final name = await showEscDialog<String>(
      context: context,
      builder: (_) => const _CategoryNameDialog(category: null),
    );
    if (name != null && allowed()) await actions.saveCategory(name);
    return;
  }
  await showEscDialog<bool>(
    context: context,
    builder: (_) => _CreateChannelDialog(
      initialType: kind == 'voice' ? 'voice' : 'text',
      category: null,
      place: (_) async => false,
      create: (name, type) async {
        if (!allowed()) throw StateError('Права или сервер изменились');
        final channel = await ref
            .read(chatRepositoryProvider)
            .createChannel(communityId: id, name: name, type: type);
        if (allowed()) {
          actions.refresh();
          unawaited(ref.read(homeStateProvider.notifier).refresh());
        }
        return channel.channelId;
      },
    ),
  );
}

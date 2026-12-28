import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../auth/auth_repository.dart';
import '../../transport/grchat_connection.dart';
import '../discovery_repository.dart';
import '../home_state.dart';
import '../social_notifications.dart';
import 'atlas_unread_badge.dart';

/// The feed and the panel share one counter and one authenticated queue.
class SocialNotificationBell extends ConsumerStatefulWidget {
  const SocialNotificationBell({super.key, this.onSource});

  final void Function(DiscoveryItem)? onSource;

  @override
  ConsumerState<SocialNotificationBell> createState() => _BellState();
}

String? _source(HomeData data, DiscoveryItem item, String me) {
  final id = item.targetId;
  if (id == null || id.isEmpty) return null;
  if (item.kind == 'community') {
    for (final group in data.communities) {
      if (group.id == id) return group.name;
    }
  } else if (item.kind == 'group') {
    for (final thread in data.dms) {
      if (thread.id == id && thread.isGroup && !thread.isSaved) {
        return thread.title(me);
      }
    }
  }
  return null;
}

bool _online(WidgetRef ref) {
  final status = ref.read(connStatusProvider).value;
  return status == null || status == ConnStatus.connected;
}

class _BellState extends ConsumerState<SocialNotificationBell> {
  final _focus = FocusNode(debugLabel: 'Social notifications');
  bool _open = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Future<void> _show() async {
    final session = ref.read(sessionProvider);
    if (_open || session == null) return;
    final connection = ref.read(connectionProvider);
    final generation = connection.socketGeneration;
    final navigator = Navigator.of(context);
    final scope = ProviderScope.containerOf(context, listen: false);
    final canOpen = widget.onSource != null;
    final route = DialogRoute<DiscoveryItem>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .12),
      requestFocus: true,
      builder: (context) => UncontrolledProviderScope(
        container: scope,
        child: _Panel(
          account: session,
          connection: connection,
          canOpen: canOpen,
          anchor: () {
            if (!mounted) return null;
            final box = this.context.findRenderObject();
            if (box is! RenderBox || !box.attached || !box.hasSize) return null;
            return box.localToGlobal(box.size.bottomRight(Offset.zero));
          },
        ),
      ),
    );
    _open = true;
    try {
      final item = await navigator.push(route);
      // Do not open a chat behind a closing modal barrier.
      await route.completed;
      if (!mounted ||
          !identical(session, ref.read(sessionProvider)) ||
          !identical(connection, ref.read(connectionProvider))) {
        return;
      }
      _focus.requestFocus();
      if (item == null ||
          !_online(ref) ||
          connection.socketGeneration != generation) {
        return;
      }
      final center = ref.read(socialNotificationsProvider);
      if (center.error != null ||
          !center.history.contains(item) && !center.pending.contains(item)) {
        return;
      }
      if (_source(ref.read(homeStateProvider), item, session.userId) != null) {
        widget.onSource?.call(item);
      }
    } finally {
      _open = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep the latest connectivity state even while the panel is closed.
    // A broadcast stream does not repeat an earlier disconnect on open.
    ref.watch(connStatusProvider);
    final (available, loading, error, pending, unread, exact) = ref.watch(
      socialNotificationsProvider.select(
        (s) => (
          s.available,
          s.loading,
          s.error,
          s.pendingCount,
          s.unreadCount,
          s.countsExact,
        ),
      ),
    );
    if (!available && !loading && error == null) return const SizedBox.shrink();
    final colors = GrchatColors.of(context);
    final scale = MediaQuery.textScalerOf(context);
    final badge = unread > 0
        ? AtlasUnreadBadge(
            key: const ValueKey<String>('social.center.badge'),
            count: unread,
            partial: !exact && error == null,
            surround: colors.bgChat,
          )
        : null;
    final width = badge?.width(scale, 62) ?? 0;
    final height = math.min(44.0, AtlasUnreadBadge.height(scale));
    final beside = height > 24 || width > 28;
    final dot = pending > 0 || !exact && !loading;
    final counts = exact
        ? 'Непрочитанных $unread. Ожидают решения $pending.'
        : error != null
        ? 'Данные могут быть устаревшими.'
        : loading
        ? 'Загрузка'
        : 'Загружено непрочитанных $unread. Есть ещё события.';
    return MergeSemantics(
      child: SizedBox(
        width: math.max(44.0, width + (beside ? 26 : 20)),
        height: 44,
        child: Stack(
          children: [
            Positioned.fill(
              child: IconButton(
                key: const ValueKey<String>('social.center.bell'),
                focusNode: _focus,
                padding: EdgeInsets.zero,
                tooltip: 'Уведомления',
                alignment: badge == null
                    ? Alignment.center
                    : beside
                    ? Alignment.centerLeft
                    : const Alignment(-.30, .25),
                onPressed: _show,
                icon: Semantics(
                  value: counts,
                  child: const Icon(Icons.notifications_none_rounded, size: 24),
                ),
              ),
            ),
            if (badge != null)
              Positioned(
                right: 0,
                top: beside ? (44 - height) / 2 : 0,
                width: width,
                height: height,
                child: badge,
              )
            else if (dot)
              Positioned(
                right: 6,
                top: 6,
                child: IgnorePointer(
                  child: Container(
                    key: const ValueKey<String>('social.center.pending'),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: colors.accent,
                      shape: BoxShape.circle,
                      border: Border.all(color: colors.bgChat, width: 1.5),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Panel extends ConsumerStatefulWidget {
  const _Panel({
    required this.account,
    required this.connection,
    required this.canOpen,
    required this.anchor,
  });
  final Session account;
  final GrchatConnection connection;
  final bool canOpen;
  final Offset? Function() anchor;

  @override
  ConsumerState<_Panel> createState() => _PanelState();
}

const _target = Size(44, 44);
const _actions = {
  'accept': 'Принять',
  'decline': 'Отклонить',
  'revoke': 'Отозвать',
  'remove': 'Удалить из друзей',
};

class _PanelState extends ConsumerState<_Panel> {
  bool _history = false;
  DiscoveryItem? _confirm;
  String? _notice;

  bool get _owned =>
      mounted &&
      identical(widget.account, ref.read(sessionProvider)) &&
      identical(widget.connection, ref.read(connectionProvider));

  void _switch(bool history) {
    if (_history == history) return;
    setState(() {
      _history = history;
      _confirm = null;
      _notice = null;
    });
    if (history) {
      unawaited(ref.read(socialNotificationsProvider.notifier).loadHistory());
    }
  }

  Future<void> _act(DiscoveryItem item, String action) async {
    if (!_owned || !_online(ref)) return;
    if (action == 'remove' && !identical(_confirm, item)) {
      setState(() => _confirm = item);
      return;
    }
    setState(() {
      _confirm = null;
      _notice = null;
    });
    final result = await ref
        .read(socialNotificationsProvider.notifier)
        .act(item, action);
    if (!_owned || result == null) return;
    if (result == 'accepted' && item.kind != 'friend') {
      try {
        await ref.read(homeStateProvider.notifier).refresh();
      } catch (_) {
        if (_owned) {
          setState(
            () => _notice =
                'Приглашение принято. Список чатов пока не обновился.',
          );
        }
        return;
      }
    }
    if (!_owned) return;
    setState(
      () => _notice = switch (result) {
        'accepted' =>
          item.kind == 'friend' ? 'Теперь вы друзья' : 'Приглашение принято',
        'declined' => 'Запрос отклонён',
        'removed' => 'Пользователь удалён из друзей',
        'revoked' => 'Запрос отозван',
        'expired' => 'Срок приглашения истёк',
        _ => null,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final connection = ref.watch(connectionProvider);
    if (!identical(widget.account, session) ||
        !identical(widget.connection, connection)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context);
        }
      });
      return const SizedBox.shrink();
    }
    final inbox = ref.watch(socialNotificationsProvider);
    // A subsequent snapshot may reflect an opposite action on another device.
    // The watch above already schedules the corresponding rebuild.
    ref.listen(socialNotificationsProvider, (_, _) {
      _notice = null;
    });
    final status = ref.watch(connStatusProvider).value;
    final online = status == null || status == ConnStatus.connected;
    final colors = GrchatColors.of(context);
    final rows = _history ? inbox.history : inbox.pending;
    final ordered = [
      for (final kind in const ['friend', 'community', 'group'])
        for (final item in rows)
          if (item.kind == kind) item,
    ];
    final hasMore = _history ? inbox.hasMoreHistory : inbox.hasMorePending;
    final ready = !inbox.loading && inbox.error == null;
    final openHistory = inbox.modern ? 'История' : 'Связи';

    Widget tab(bool history, String text) {
      final current = _history == history;
      return Expanded(
        child: Semantics(
          selected: current,
          child: TextButton(
            key: ValueKey<String>(
              history ? 'social.center.history' : 'social.center.incoming',
            ),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.standard,
              minimumSize: _target,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              backgroundColor: current
                  ? colors.accentMuted
                  : Colors.transparent,
              foregroundColor: current
                  ? colors.textPrimary
                  : colors.textSecondary,
              side: BorderSide(
                color: current ? colors.accent : Colors.transparent,
                width: 1.5,
              ),
              textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: current ? FontWeight.w700 : FontWeight.w500,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(GrchatRadius.control),
              ),
            ),
            onPressed: () => _switch(history),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(text, maxLines: 1, textAlign: TextAlign.center),
            ),
          ),
        ),
      );
    }

    final heading = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Уведомления',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey<String>('social.center.close'),
              autofocus: true,
              tooltip: 'Закрыть уведомления',
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            tab(false, 'Входящие'),
            const SizedBox(width: 4),
            tab(true, openHistory),
          ],
        ),
        const SizedBox(height: 6),
      ],
    );

    Widget note(String message) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Semantics(
        liveRegion: true,
        child: Text(message, style: TextStyle(color: colors.textSecondary)),
      ),
    );
    final lead = <Widget>[
      if (_history && inbox.available && !inbox.modern)
        note(
          'Этот сервер показывает только друзей и отправленные заявки без архива решений.',
        ),
      if (_notice case final notice?) note(notice),
      if (inbox.error case final message?) ...[
        note(message),
        TextButton.icon(
          key: const ValueKey<String>('social.center.retry'),
          onPressed: online && !inbox.loading
              ? () => ref.read(socialNotificationsProvider.notifier).refresh()
              : null,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Обновить список'),
        ),
      ],
      if (inbox.loading) const LinearProgressIndicator(),
      if (ready && !inbox.available)
        note('Сервер не поддерживает уведомления.'),
      if (ready && ordered.isEmpty && inbox.available)
        note(
          hasMore
              ? 'Здесь пока нет загруженных событий.'
              : _history
              ? inbox.modern
                    ? 'История пока пуста'
                    : 'Нет друзей и отправленных заявок'
              : 'Нет ожидающих запросов',
        ),
    ];

    Widget content(double height) {
      final compact =
          height < 230 || MediaQuery.textScalerOf(context).scale(14) > 35;
      final before = [if (compact) heading, ...lead];
      return Column(
        children: [
          if (!compact) heading,
          Expanded(
            child: ListView.builder(
              key: PageStorageKey<String>(
                _history ? 'social.history.rows' : 'social.incoming.rows',
              ),
              padding: EdgeInsets.zero,
              itemCount:
                  before.length + ordered.length + (hasMore && ready ? 1 : 0),
              itemBuilder: (context, index) {
                if (index < before.length) return before[index];
                final i = index - before.length;
                if (i == ordered.length) {
                  return OutlinedButton(
                    key: const ValueKey<String>('social.center.more'),
                    onPressed: online
                        ? () => ref
                              .read(socialNotificationsProvider.notifier)
                              .more(history: _history)
                        : null,
                    child: const Text('Загрузить ещё'),
                  );
                }
                final item = ordered[i];
                return _Notice(
                  key: ValueKey<String>('social.center.item.${item.id}'),
                  item: item,
                  userId: widget.account.userId,
                  canOpen: widget.canOpen && inbox.error == null && online,
                  enabled:
                      online &&
                      inbox.error == null &&
                      !inbox.changing.contains(item.id),
                  confirming: identical(_confirm, item),
                  cancel: () => setState(() => _confirm = null),
                  act: (action) => _act(item, action),
                );
              },
            ),
          ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 560;
        final anchor = widget.anchor();
        final overlay = Navigator.of(context).overlay?.context
            .findRenderObject();
        final point = anchor != null && overlay is RenderBox
            ? overlay.globalToLocal(anchor)
            : null;
        final width = compact
            ? box.maxWidth
            : math.max(424.0, box.maxWidth * .25);
        final right = compact
            ? 0.0
            : (box.maxWidth - (point?.dx ?? box.maxWidth)).clamp(
                12.0,
                box.maxWidth - width - 12,
              );
        final top = compact
            ? 0.0
            : ((point?.dy ?? 60.0) + 4).clamp(
                0.0,
                math.max(0.0, box.maxHeight - 270),
              );
        final available = math.max(
          0.0,
          box.maxHeight - top - (compact ? 0 : 12),
        );
        final height = compact
            ? available
            : math.min(
                available,
                math.max(392.0, math.min(584.0, 140 + ordered.length * 120.0)),
              );
        return Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: EdgeInsets.only(top: top.toDouble(), right: right),
            child: SizedBox(
              key: const ValueKey<String>('social.center.panel'),
              width: width,
              height: height,
              child: GrchatSurface(
                color: colors.surfaceElevated,
                radius: compact ? 0 : GrchatRadius.row,
                depth: GrchatDepth.overlay,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    compact ? 12 : 18,
                    8,
                    compact ? 12 : 18,
                    8,
                  ),
                  child: FocusTraversalGroup(child: content(height)),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Notice extends ConsumerWidget {
  const _Notice({
    super.key,
    required this.item,
    required this.userId,
    required this.canOpen,
    required this.enabled,
    required this.confirming,
    required this.cancel,
    required this.act,
  });
  final DiscoveryItem item;
  final String userId;
  final bool canOpen, enabled, confirming;
  final VoidCallback cancel;
  final void Function(String) act;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final target = canOpen && item.targetId != null
        ? ref.watch(
            homeStateProvider.select((data) => _source(data, item, userId)),
          )
        : null;
    final (label, icon) = switch (item.kind) {
      'community' => ('Приглашение на сервер', Icons.dns_outlined),
      'group' => ('Приглашение в группу', Icons.group_outlined),
      _ => ('Запрос дружбы', Icons.person_add_alt_1_outlined),
    };
    final detail = switch (item.status) {
      'pending' => item.outgoing ? 'Отправлено' : null,
      'accepted' => item.kind == 'friend' ? 'В друзьях' : 'Принято',
      'joined' => 'Уже в составе',
      'declined' => 'Отклонено',
      'removed' => 'Дружба завершена',
      'revoked' => 'Отозвано',
      'expired' => 'Срок истёк',
      _ => null,
    };
    final title = target ?? item.title;
    final person = '@${item.nick}';
    String two(int value) => value.toString().padLeft(2, '0');
    final subtitle = [
      if (title != null && title.trim().isNotEmpty) title,
      person,
      ?detail,
      if (item.expires case final until? when item.status == 'pending')
        'до ${two(until.day)}.${two(until.month)} ${two(until.hour)}:${two(until.minute)}',
    ].join(' · ');
    ValueKey<String> actionKey(String action) =>
        ValueKey('social.center.$action.${item.id}');
    Widget button(String action) {
      final text = _actions[action]!;
      final run = enabled ? () => act(action) : null;
      final key = actionKey(action);
      if (action == 'accept' || confirming) {
        return FilledButton(
          key: key,
          onPressed: run,
          style: FilledButton.styleFrom(
            minimumSize: const Size(102, 44),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            backgroundColor: confirming ? colors.danger : null,
          ),
          child: Text(confirming ? 'Удалить' : text),
        );
      }
      return OutlinedButton(
        key: key,
        onPressed: run,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(102, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          foregroundColor: colors.textSecondary,
          backgroundColor: colors.surface,
          side: BorderSide(color: colors.borderSubtle),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(GrchatRadius.control),
          ),
        ),
        child: Text(text),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.borderSubtle)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (MediaQuery.textScalerOf(context).scale(14) < 21) ...[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.accentMuted,
                  borderRadius: BorderRadius.circular(GrchatRadius.control),
                ),
                child: Icon(icon, color: colors.textPrimary, size: 20),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              label,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              subtitle,
                              style: TextStyle(color: colors.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      if (!item.seen)
                        IconButton(
                          key: actionKey('read'),
                          tooltip: 'Отметить прочитанным',
                          constraints: const BoxConstraints.tightFor(
                            width: 44,
                            height: 44,
                          ),
                          icon: Icon(
                            Icons.mark_email_read_outlined,
                            size: 20,
                            color: enabled ? colors.accent : null,
                          ),
                          onPressed: enabled ? () => act('read') : null,
                        ),
                    ],
                  ),
                  if (confirming) Text('Удалить $person из друзей?'),
                  if (item.actions.isNotEmpty || target != null) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final action in item.actions) button(action),
                        if (confirming)
                          OutlinedButton(
                            onPressed: cancel,
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.standard,
                              minimumSize: _target,
                            ),
                            child: const Text('Отмена'),
                          ),
                        if (target != null && !confirming)
                          TextButton(
                            key: actionKey('source'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.standard,
                              minimumSize: _target,
                            ),
                            onPressed: enabled
                                ? () => Navigator.pop(context, item)
                                : null,
                            child: const Text('Открыть источник'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

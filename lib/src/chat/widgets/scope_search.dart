import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../widgets/toast.dart';
import '../discovery_repository.dart';
import '../home_state.dart';
import '../post_repository.dart';
import '../workspace_folders.dart';
import 'message_context.dart';

@immutable
class SearchScope {
  const SearchScope(this.title, this.keys);
  final String title;
  final List<String>? keys;
  String get key => keys?.join(',') ?? 'all';

  static Iterable<SearchScope> choices(
    HomeData home,
    WorkspaceFolders folders,
  ) sync* {
    yield const SearchScope('Везде', null);
    if (home.scope case final scope?) {
      if (scope is DmScope ||
          scope is ChannelScope && scope.channel.type != 'voice') {
        yield SearchScope('Здесь · ${scope.title}', [scope.key]);
      }
    }
    for (final community in home.communities) {
      yield SearchScope('Сервер · ${community.name}', [
        'server:${community.id}',
      ]);
    }
    for (final folder in folders.items) {
      final entries = [
        for (final key in folder.entries)
          if (key.startsWith('channel:'))
            key.replaceFirst('channel:', 'c:')
          else if (key.startsWith('server:') || key.startsWith('d:'))
            key,
      ];
      if (entries.isNotEmpty) {
        yield SearchScope('Папка · ${folder.name}', entries);
      }
    }
  }
}

class ScopeSearch extends ConsumerStatefulWidget {
  const ScopeSearch({super.key, required this.query, required this.onPost});
  final String query;
  final void Function(ChannelScope, String)? onPost;
  @override
  ConsumerState<ScopeSearch> createState() => ScopeSearchState();
}

class ScopeSearchState extends ConsumerState<ScopeSearch> {
  final _scroll = ScrollController();
  final hits = <String, DiscoveryItem>{};
  String? cursor, error;
  bool busy = false, searched = false;
  int revision = 0;
  String selected = 'all';
  StreamSubscription<Map<String, dynamic>>? push;
  DialogRoute<void>? _preview;

  void _dismissPreview() {
    final route = _preview;
    if (route == null) return;
    _preview = null;
    scheduleMicrotask(() {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void initState() {
    super.initState();
    push = ref.read(connectionProvider).pushes.listen((event) {
      final type = event['type'];
      if (!mounted) return;
      if (discoveryAccessChanged(event)) {
        setState(_reset);
      } else if (type == 'message_deleted' || type == 'message_edited') {
        if (_preview?.settings.arguments == event['message_id']) {
          _dismissPreview();
        }
        setState(() {
          if (busy) {
            revision++;
            busy = false;
          }
          hits.remove(event['message_id']);
        });
      }
    });
  }

  @override
  void dispose() {
    _dismissPreview();
    push?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ScopeSearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) _reset();
  }

  void _reset() {
    _dismissPreview();
    revision++;
    hits.clear();
    cursor = null;
    busy = false;
    searched = false;
    error = null;
  }

  Future<void> search({bool more = false}) async {
    if (busy || widget.query.trim().isEmpty) return;
    final scope = SearchScope.choices(
      ref.read(homeStateProvider),
      ref.read(workspaceFoldersProvider),
    ).where((s) => s.key == selected).firstOrNull;
    if (scope == null) return;
    if (widget.query.length > 120) {
      setState(() => error = 'Сократите запрос до 120 символов.');
      return;
    }
    final check = ++revision;
    setState(() {
      if (!more) {
        hits.clear();
        cursor = null;
        if (_scroll.hasClients) _scroll.jumpTo(0);
      }
      busy = true;
      error = null;
    });
    try {
      final result = await ref
          .read(discoveryRepositoryProvider)
          .search(
            widget.query.trim(),
            scopes: scope.keys,
            cursor: cursor,
            active: () => mounted && revision == check,
          );
      if (!mounted || revision != check) return;
      setState(() {
        searched = true;
        for (final hit in result.items) {
          hits[hit.id] = hit;
        }
        cursor = result.cursor;
      });
    } catch (e) {
      if (mounted && check == revision) {
        setState(() => error = discoveryError(e));
      }
    } finally {
      if (mounted && check == revision) setState(() => busy = false);
    }
  }

  Future<void> _open(DiscoveryItem hit) async {
    if (hit.kind != 'post') {
      final check = revision;
      final position = _scroll.offset;
      await showMessageContext(
        context,
        ref,
        messageId: hit.id,
        dmId: hit.dmId,
        channelId: hit.channelId,
      );
      if (mounted && revision == check) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || revision != check || !_scroll.hasClients) return;
          final max = _scroll.position.maxScrollExtent;
          _scroll.jumpTo(position.clamp(0.0, max).toDouble());
        });
      }
      return;
    }
    try {
      final check = revision;
      final connection = ref.read(connectionProvider);
      final generation = connection.socketGeneration;
      final channelId = hit.channelId!;
      final channel = ref
          .read(homeStateProvider)
          .myChannels
          .where((c) => c.id == channelId)
          .firstOrNull;
      final post = await ref
          .read(postRepositoryProvider)
          .getPost(channelId, hit.id);
      if (!mounted ||
          check != revision ||
          connection.socketGeneration != generation ||
          !hits.containsKey(hit.id)) {
        return;
      }
      final callback = widget.onPost;
      if (channel != null && callback != null) {
        await ref
            .read(homeStateProvider.notifier)
            .selectStandaloneChannel(channel);
        if (mounted &&
            check == revision &&
            connection.socketGeneration == generation &&
            hits.containsKey(hit.id)) {
          callback(ChannelScope(null, channel), hit.id);
        }
      } else {
        final preview = DialogRoute<void>(
          context: context,
          settings: RouteSettings(arguments: hit.id),
          builder: (context) => AlertDialog(
            title: Text(channel?.name ?? hit.title ?? 'Публикация'),
            scrollable: true,
            content: SelectableText(post.text),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        );
        _preview = preview;
        await Navigator.of(context, rootNavigator: true).push(preview);
        if (identical(_preview, preview)) _preview = null;
      }
    } catch (_) {
      if (mounted) {
        setState(() => hits.remove(hit.id));
        Toast.warning(context, 'Публикация недоступна');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionProvider, (previous, next) {
      if (previous != next) setState(_reset);
    });
    ref.listen(connStatusProvider, (previous, next) {
      if (previous?.value != next.value) setState(_reset);
    });
    final home = ref.watch(homeStateProvider);
    final folders = ref.watch(workspaceFoldersProvider);
    final user = ref.watch(sessionProvider)?.userId ?? '';
    final colors = GrchatColors.of(context);
    final choices = SearchScope.choices(home, folders).toList();
    final names = {
      for (final thread in home.dms) thread.id: thread.title(user),
      for (final group in home.communities)
        for (final channel in group.channels)
          channel.id: '${group.name} · ${channel.name}',
      for (final channel in home.myChannels) channel.id: channel.name,
    };
    final groups = <String, List<DiscoveryItem>>{};
    final valid = choices.any((s) => s.key == selected);
    if (valid) {
      for (final hit in hits.values) {
        final scope = hit.channelId ?? hit.dmId;
        if (scope != null) {
          names[scope] ??=
              hit.title ?? (hit.dmId == null ? 'Канал' : 'Переписка');
          (groups[scope] ??= []).add(hit);
        }
      }
    }
    return ListView(
      controller: _scroll,
      key: const ValueKey('search.content.results'),
      padding: const EdgeInsets.only(top: 6, right: 8),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final choice in choices)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    showCheckmark: false,
                    selectedColor: colors.surfaceSelected,
                    backgroundColor: Colors.transparent,
                    side: BorderSide.none,
                    selected: choice.key == selected,
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 225),
                      child: Text(
                        choice.title,
                        style: TextStyle(
                          color: choice.key == selected
                              ? colors.textPrimary
                              : colors.textSecondary,
                          fontWeight: choice.key == selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    onSelected: (_) {
                      setState(() {
                        selected = choice.key;
                        _reset();
                      });
                      if (widget.query.isNotEmpty) search();
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (!valid)
          const Text('Выберите доступную область поиска')
        else if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          )
        else if (!busy && groups.isEmpty)
          Text(
            searched ? 'Совпадений нет' : 'Введите слова и нажмите Enter. Поиск по сообщениям и публикациям.',
            style: TextStyle(color: colors.textSecondary),
          ),
        for (final group in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
            child: Text(
              names[group.key]!,
              style: TextStyle(
                color: colors.accent,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final hit in group.value)
            ListTile(
              key: ValueKey(hit.id),
              onTap: () => _open(hit),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              title: Text(
                '@${hit.nick}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text.rich(
                TextSpan(
                  children: [
                    for (final match in RegExp(
                      r'‹[^›]+›|[^‹]+|‹',
                    ).allMatches(hit.snippet))
                      if (match[0]!.startsWith('‹') && match[0]!.endsWith('›'))
                        TextSpan(
                          text: match[0]!.substring(1, match[0]!.length - 1),
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: colors.accent,
                          ),
                        )
                      else
                        TextSpan(text: match[0]),
                  ],
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.arrow_forward_rounded, size: 18),
            ),
        ],
        if (busy) const LinearProgressIndicator(),
        if (cursor != null && !busy && valid)
          OutlinedButton(
            onPressed: () => search(more: true),
            child: const Text('Загрузить ещё'),
          ),
      ],
    );
  }
}

part of 'social_home.dart';

class _ServerSocialFeed extends ConsumerStatefulWidget {
  const _ServerSocialFeed({
    super.key,
    required this.home,
    required this.channels,
  });
  final SocialHome home;
  final Map<String, Channel> channels;

  @override
  ConsumerState<_ServerSocialFeed> createState() => _ServerSocialFeedState();
}

class _ServerSocialFeedState extends ConsumerState<_ServerSocialFeed> {
  final items = <String, DiscoveryItem>{};
  final _scroll = ScrollController();
  final _viewport = GlobalKey();
  final _rows = <String, GlobalKey>{};
  String? filter, cursor, error;
  bool loading = false, changing = false;
  int generation = 0;
  bool updatesAvailable = false;
  StreamSubscription<Map<String, dynamic>>? push;
  Timer? debounce, expiry;

  ({GlobalKey key, double y})? _anchor() {
    if (!_scroll.hasClients || _scroll.offset < 1) return null;
    final viewport = _viewport.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final top = viewport.localToGlobal(Offset.zero).dy;
    for (final id in items.keys) {
      final key = _rows[id];
      final box = key?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final y = box.localToGlobal(Offset.zero).dy;
      if (y + box.size.height > top && y < top + viewport.size.height) {
        return (key: key!, y: y);
      }
    }
    return null;
  }

  Timer? _recheck;

  void _scheduleExpiry() {
    expiry?.cancel();
    final dates = [
      for (final item in items.values)
        if (item.status == 'pending' && item.expires != null) item.expires!,
    ]..sort();
    if (dates.isEmpty) return;
    final delay = dates.first.difference(DateTime.now());
    // A client clock ahead of the server must not trigger a retry loop.
    expiry = Timer(
      delay.isNegative
          ? const Duration(minutes: 1)
          : delay + const Duration(seconds: 1),
      () {
        if (mounted) _load();
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _recheck = Timer.periodic(const Duration(seconds: 53), (_) {
      if (mounted &&
          !loading &&
          ref.read(connectionProvider).isOpen &&
          ref
                  .read(messageFeaturesProvider)
                  .value
                  ?.contains('snapshot_sync_v') ==
              true) {
        _load();
      }
    });
    push = ref.read(connectionProvider).pushes.listen((event) {
      final type = event['type'];
      final access = discoveryAccessChanged(event);
      if (!mounted) return;
      if (type == 'message_new') {
        final user = ref.read(sessionProvider);
        final body = (event['text'] as String? ?? '').toLowerCase();
        final mention =
            user != null &&
            user.userId != event['author_id'] &&
            body
                .split(RegExp(r'[^a-z0-9_@.]+'))
                .any(
                  (token) =>
                      token == '@${user.nick.toLowerCase()}' ||
                      token.replaceFirst(RegExp(r'[.]+$'), '') ==
                          '@${user.nick.toLowerCase()}',
                );
        if ((filter == null || filter == 'activity' || filter == 'posts') &&
            (event['kind'] == 'post' || (mention && filter != 'posts')) &&
            !updatesAvailable) {
          setState(() => updatesAvailable = true);
        }
        return;
      }
      if (access) {
        generation++;
        expiry?.cancel();
        setState(() {
          items.clear();
          _rows.clear();
          cursor = null;
          loading = true;
        });
      }
      final edited = type == 'message_deleted' || type == 'message_edited';
      if (edited && items.containsKey(event['message_id'])) {
        setState(() {
          items.remove(event['message_id']);
          updatesAvailable = true;
        });
      }
      if (access || type == 'social_changed' || (edited && loading)) {
        if (edited && loading) generation++;
        debounce ??= Timer(const Duration(milliseconds: 260), () {
          debounce = null;
          if (mounted) _load();
        });
      }
    });
    _load();
  }

  @override
  void dispose() {
    _recheck?.cancel();
    debounce?.cancel();
    expiry?.cancel();
    _scroll.dispose();
    push?.cancel();
    super.dispose();
  }

  Future<void> _load({bool more = false, bool reset = false}) async {
    final current = ++generation;
    final oldest = more || reset ? null : items.values.lastOrNull;
    if (reset) {
      expiry?.cancel();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    setState(() {
      if (!more) updatesAvailable = false;
      if (reset) {
        items.clear();
        _rows.clear();
        cursor = null;
      }
      loading = true;
      error = null;
    });
    try {
      final repo = ref.read(discoveryRepositoryProvider);
      final fresh = <String, DiscoveryItem>{};
      String? next = more ? cursor : null;
      final requested = <String?>{};
      // Re-read through the oldest displayed key. An insertion can push a
      // previously visible row onto an additional page, even at equal times.
      while (true) {
        if (!requested.add(next)) throw StateError('Repeated social cursor');
        final page = await repo.feed(cursor: next, filter: filter);
        if (!mounted || current != generation) return;
        for (final item in page.items) {
          fresh[item.id] = item;
        }
        next = page.cursor;
        if (next == null ||
            oldest == null ||
            page.items.isEmpty ||
            DiscoveryItem.newestFirst(page.items.last, oldest) >= 0) {
          break;
        }
      }
      final anchor = more ? null : _anchor();
      setState(() {
        if (!more) items.clear();
        items.addAll(fresh);
        _rows.removeWhere((id, _) => !items.containsKey(id));
        cursor = next;
      });
      _scheduleExpiry();
      if (anchor != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || current != generation || !_scroll.hasClients) return;
          final box = anchor.key.currentContext?.findRenderObject();
          if (box is! RenderBox || !box.hasSize) return;
          final offset =
              _scroll.offset + box.localToGlobal(Offset.zero).dy - anchor.y;
          _scroll.jumpTo(
            offset.clamp(0, _scroll.position.maxScrollExtent).toDouble(),
          );
        });
      }
    } catch (e) {
      if (mounted && current == generation) {
        setState(() => error = discoveryError(e));
      }
    } finally {
      if (mounted && current == generation) setState(() => loading = false);
    }
  }

  Future<void> _decide(DiscoveryItem item, String action) async {
    if (changing) return;
    if (action == 'remove') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Удалить @${item.nick} из друзей?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      );
      if (!mounted || yes != true) return;
    }
    setState(() => changing = true);
    try {
      final repo = ref.read(discoveryRepositoryProvider);
      if (action == 'read') {
        await repo.read(item.id);
      } else {
        final status = await repo.decide(item.id, action);
        if (!mounted) return;
        if (status == 'expired') Toast.warning(context, 'Приглашение истекло');
        if (status == 'accepted' && item.kind != 'friend') {
          await ref.read(homeStateProvider.notifier).refresh();
        }
      }
    } catch (e) {
      if (mounted) Toast.error(context, discoveryError(e));
    } finally {
      if (mounted) {
        setState(() => changing = false);
        debounce?.cancel();
        debounce = null;
        await _load();
      }
    }
  }

  Future<void> _open(DiscoveryItem item) async {
    try {
      if (item.kind == 'mention') {
        await showMessageContext(
          context,
          ref,
          messageId: item.id,
          channelId: item.channelId,
          dmId: item.dmId,
        );
        return;
      }
      final channel = widget.channels[item.channelId];
      if (channel == null) return;
      await ref.read(postRepositoryProvider).getPost(channel.id, item.id);
      if (!mounted) return;
      final open = widget.home.onPost;
      await ref
          .read(homeStateProvider.notifier)
          .selectStandaloneChannel(channel);
      open(ChannelScope(null, channel), item.id);
    } catch (_) {
      if (mounted) {
        Toast.warning(context, 'Материал недоступен');
        _load();
      }
    }
  }

  Future<void> _compose() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _AddressedRequest(account: ref.read(sessionProvider)!.userId),
    );
    if (mounted && accepted == true) {
      Toast.success(context, 'Запрос отправлен');
      final reset = filter != null;
      filter = null;
      _load(reset: reset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final data = ref.watch(homeStateProvider);
    final me = ref.watch(sessionProvider)?.userId ?? '';
    final home = ref.read(homeStateProvider.notifier);
    final unread = [
      for (final thread in data.dms)
        if ((data.unread['d:${thread.id}'] ?? 0) > 0)
          (
            title: thread.title(me),
            count: data.unread['d:${thread.id}']!,
            tap: () => home.selectDm(thread),
          ),
      for (final group in data.communities)
        for (final room in group.channels)
          if ((data.unread['c:${room.id}'] ?? 0) > 0)
            (
              title: '${group.name} · ${room.name}',
              count: data.unread['c:${room.id}']!,
              tap: () => home.selectChannel(group, room),
            ),
    ];
    Widget activity() => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Непрочитанные сообщения',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (unread.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              'Нет непрочитанных сообщений',
              style: TextStyle(color: colors.textSecondary),
            ),
          ),
        for (final row in unread.take(filter == null ? 4 : unread.length))
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              row.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Badge.count(count: row.count),
            onTap: row.tap,
          ),
        if (filter == null && unread.length > 4)
          TextButton(
            onPressed: () {
              filter = 'activity';
              _load(reset: true);
            },
            child: const Text('Показать все'),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final split =
            box.maxWidth >= 780 &&
            filter == null &&
            MediaQuery.textScalerOf(context).scale(14) < 21;
        return Stack(
          fit: StackFit.expand,
          children: [
            ListView(
              key: _viewport,
              controller: _scroll,
              padding: EdgeInsets.all(box.maxWidth > 680 ? 26 : 14),
              children: [
                Row(
                  key: const ValueKey('social.header'),
                  children: [
                    IconButton(
                      tooltip: 'Вернуться к переписке',
                      onPressed: widget.home.onBack,
                      icon: const Icon(Icons.arrow_back),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Ваше пространство',
                        style: TextStyle(
                          fontSize: box.maxWidth > 600 ? 26 : 21,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -.6,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Обновить ленту',
                      onPressed: loading ? null : _load,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final entry in const <String?, String>{
                      null: 'Всё',
                      'posts': 'Подписки',
                      'activity': 'Активность',
                      'friends': 'Друзья',
                      'invitations': 'Приглашения',
                    }.entries)
                      ChoiceChip(
                        showCheckmark: false,
                        selected: filter == entry.key,
                        label: Text(entry.value),
                        onSelected: (_) {
                          if (entry.key == filter) return;
                          filter = entry.key;
                          _load(reset: true);
                        },
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        TextButton.icon(
                          onPressed: () =>
                              showServerDialog(context, ref, joining: true),
                          icon: const Icon(Icons.link),
                          label: const Text('Войти по приглашению'),
                        ),
                        TextButton.icon(
                          onPressed: _compose,
                          icon: const Icon(Icons.person_add_alt_1_outlined),
                          label: const Text('Пригласить'),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        key: const ValueKey('social.feed'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (error case final problem?)
                            TextButton.icon(
                              onPressed: _load,
                              icon: const Icon(Icons.refresh),
                              label: Text(problem),
                            ),
                          if (!loading && error == null && items.isEmpty)
                            GrchatSurface(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  children: [
                                    Icon(
                                      Icons.auto_stories_outlined,
                                      size: 38,
                                      color: colors.accent,
                                    ),
                                    const SizedBox(height: 16),
                                    Text(switch (filter) {
                                      'friends' =>
                                        'Добавьте первого друга по нику',
                                      'posts' => 'Здесь появятся публикации из ваших подписок',
                                      'invitations' =>
                                        'Нет активных приглашений',
                                      'activity' => 'Здесь появятся упоминания и события друзей',
                                      _ => 'Пока нет новых событий',
                                    }),
                                    if (filter == 'posts' || filter == null)
                                      TextButton(
                                        onPressed: () =>
                                            showQuickNav(context, ref),
                                        child: const Text('Найти канал'),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          for (final item in items.values)
                            Padding(
                              key: ValueKey(item.id),
                              padding: const EdgeInsets.only(bottom: 14),
                              child: KeyedSubtree(
                                key: _rows.putIfAbsent(
                                  item.id,
                                  () => GlobalKey(),
                                ),
                                child: _card(item),
                              ),
                            ),
                          if (loading) const LinearProgressIndicator(),
                          if (!loading && cursor != null && error == null)
                            OutlinedButton(
                              onPressed: () => _load(more: true),
                              child: const Text('Загрузить ещё'),
                            ),
                        ],
                      ),
                    ),
                    if (split) ...[
                      const SizedBox(width: 24),
                      SizedBox(width: 220, child: activity()),
                    ],
                  ],
                ),
                if (!split && (filter == null || filter == 'activity')) ...[
                  const SizedBox(height: 20),
                  activity(),
                ],
              ],
            ),
            if (updatesAvailable)
              Positioned(
                top: 8,
                left: 12,
                right: 12,
                child: Center(
                  child: FilledButton.icon(
                    key: const ValueKey("social.updates"),
                    onPressed: loading ? null : _load,
                    icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                    label: const Text(
                      "Обновить ленту",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _card(DiscoveryItem item) {
    final colors = GrchatColors.of(context);
    final channel = widget.channels[item.channelId];
    final expiry = item.expires;
    final label = switch (item.kind) {
      'friend' => item.status == 'accepted' ? 'В друзьях' : 'Запрос дружбы',
      'community' => 'Приглашение на сервер',
      'group' => 'Приглашение в группу',
      'mention' => 'Вас упомянули',
      _ => item.activity ? 'Публикация друга' : 'Публикация',
    };
    final detail = switch (item.status) {
      'pending' => item.outgoing ? 'Отправлено' : 'Ожидает ответа',
      'accepted' => item.kind == 'friend' ? '' : 'Принято',
      'joined' => 'Уже в составе',
      'expired' => 'Срок истёк',
      'declined' => 'Отклонено',
      'removed' => 'Дружба завершена',
      'revoked' => 'Отозвано',
      _ => '',
    };
    final read = IconButton(
      tooltip: 'Отметить прочитанным',
      icon: Icon(Icons.mark_email_read_outlined, color: colors.textSecondary),
      onPressed: changing ? null : () => _decide(item, 'read'),
    );
    if (item.kind == 'post' && channel != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (item.activity || !item.seen)
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.activity ? label : 'Новое',
                    style: TextStyle(color: colors.accent),
                  ),
                ),
                if (!item.seen) read,
              ],
            ),
          _Story(
            channel: channel,
            post: Message(
              id: item.id,
              channelId: item.channelId,
              authorId: '',
              authorNick: item.nick,
              text: item.snippet.isEmpty ? 'Открыть вложение' : item.snippet,
              createdAt: item.created,
              kind: 'post',
            ),
            open: () => _open(item),
          ),
        ],
      );
    }
    return GrchatSurface(
      color: colors.surfaceElevated,
      depth: GrchatDepth.card,
      radius: 18,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: colors.accentMuted,
                  foregroundColor: colors.accent,
                  child: Icon(
                    item.kind == 'friend'
                        ? Icons.people_outline
                        : item.kind == 'mention'
                        ? Icons.alternate_email
                        : Icons.mail_outline,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        [
                          if (!item.seen) 'Новое',
                          if (item.outgoing)
                            'Вы → @${item.nick}'
                          else
                            '@${item.nick}',
                          ?item.title,
                          if (detail.isNotEmpty) detail,
                        ].join(' · '),
                        style: TextStyle(color: colors.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (!item.seen) read,
              ],
            ),
            if (expiry != null && item.status == 'pending')
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  'До ${expiry.day.toString().padLeft(2, '0')}.${expiry.month.toString().padLeft(2, '0')}.${expiry.year}',
                ),
              ),
            if (item.snippet.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  item.snippet,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (item.kind == 'mention')
              TextButton(
                onPressed: () => _open(item),
                child: const Text('К сообщению'),
              ),
            if (item.actions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final action in item.actions)
                      if (action == 'accept')
                        FilledButton(
                          onPressed: changing
                              ? null
                              : () => _decide(item, action),
                          child: const Text('Принять'),
                        )
                      else
                        TextButton(
                          onPressed: changing
                              ? null
                              : () => _decide(item, action),
                          child: Text(switch (action) {
                            'decline' => 'Отклонить',
                            'revoke' => 'Отозвать',
                            _ => 'Удалить из друзей',
                          }),
                        ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AddressedRequest extends ConsumerStatefulWidget {
  const _AddressedRequest({required this.account});
  final String account;
  @override
  ConsumerState<_AddressedRequest> createState() => _AddressedRequestState();
}

class _AddressedRequestState extends ConsumerState<_AddressedRequest> {
  final nick = TextEditingController();
  String selected = 'friend';
  String? problem;
  bool busy = false;
  String keyId = newClientRequestId();
  @override
  void dispose() {
    nick.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (busy || ref.read(sessionProvider)?.userId != widget.account) return;
    final name = nick.text.trim().replaceFirst(RegExp('^@'), '');
    if (name.isEmpty) {
      setState(() => problem = 'Введите ник');
      return;
    }
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      final parts = selected.split(':');
      await ref
          .read(discoveryRepositoryProvider)
          .send(
            name,
            parts.first,
            parts.length == 1 ? null : parts.last,
            keyId,
          );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          problem = discoveryError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(homeStateProvider);
    final choices = {
      'friend': 'Добавить в друзья',
      for (final thread in data.dms.where((d) => d.isGroup))
        'group:${thread.id}':
            'Группа №${thread.id.split('-').first.toUpperCase()} · ${thread.title(widget.account)}',
      for (final community in data.communities.where((c) => c.canModerate))
        'community:${community.id}': 'Сервер · ${community.name}',
    };
    final valid =
        choices.containsKey(selected) &&
        ref.watch(sessionProvider)?.userId == widget.account;
    return AlertDialog(
      backgroundColor: GrchatColors.of(context).surfaceElevated,
      scrollable: true,
      title: const Text('Пригласить по нику'),
      content: SizedBox(
        width: 390,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              autofocus: true,
              controller: nick,
              enabled: !busy,
              maxLength: 25,
              decoration: const InputDecoration(
                labelText: 'Ник',
                prefixIcon: Icon(Icons.alternate_email),
              ),
              onChanged: (_) => keyId = newClientRequestId(),
              onSubmitted: valid ? (_) => _submit() : null,
            ),
            const SizedBox(height: 10),
            DropdownButton<String>(
              isExpanded: true,
              value: valid ? selected : null,
              items: [
                for (final option in choices.entries)
                  DropdownMenuItem(
                    value: option.key,
                    child: Text(
                      option.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: busy
                  ? null
                  : (value) {
                      if (value != null) {
                        setState(() {
                          selected = value;
                          keyId = newClientRequestId();
                        });
                      }
                    },
            ),
            if (!valid) const Text('Выбранная цель недоступна'),
            if (problem != null)
              Text(
                problem!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: busy || !valid ? null : _submit,
          child: const Text('Отправить'),
        ),
      ],
    );
  }
}

Future<bool?> requestContact(BuildContext context, String account) =>
    showDialog<bool>(
      context: context,
      builder: (_) => _AddressedRequest(account: account),
    );

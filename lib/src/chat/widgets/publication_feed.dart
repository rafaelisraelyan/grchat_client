part of 'social_home.dart';

class _PublicationFeed extends ConsumerStatefulWidget {
  const _PublicationFeed({
    super.key,
    required this.home,
    required this.channels,
  });
  final SocialHome home;
  final Map<String, Channel> channels;
  @override
  ConsumerState<_PublicationFeed> createState() => _PublicationFeedState();
}

class _PublicationFeedState extends ConsumerState<_PublicationFeed> {
  final _items = <String, DiscoveryItem>{};
  final _removals = GlobalKey<HistoryMotionState>();
  final _details = <String, Future<Message?>>{};
  final _waiting = <String, Completer<Message?>>{};
  final _copying = <String>{};
  int _revision = 0, _active = 0;
  bool _loading = false, _updates = false;
  String? _error, _cursor;
  PublicationMode _mode = PublicationMode.forYou;
  DateTime _stamp = DateTime.now().toUtc();
  late final StreamSubscription<Map<String, dynamic>> _push;
  Timer? _timer;
  PublicationRanking get _ranking =>
      ref.read(publicationPreferencesProvider.notifier);

  @override
  void initState() {
    super.initState();
    _push = ref.read(connectionProvider).pushes.listen(_event);
    _load();
  }

  void _event(Map<String, dynamic> event) {
    if (!mounted) return;
    final type = event['type'];
    final id = event['message_id'];
    final changed = type == 'message_deleted' || type == 'message_edited';
    if (discoveryAccessChanged(event) || (changed && _loading)) {
      _removals.currentState?.cancel();
      setState(() {
        _clear();
        _loading = true;
      });
      _timer ??= Timer(const Duration(milliseconds: 260), () {
        _timer = null;
        if (mounted) _load();
      });
    } else if (changed && id is String && _items.containsKey(id)) {
      final deleted = type == 'message_deleted';
      if (deleted) _removals.currentState?.removing({id});
      setState(() {
        _items.remove(id);
        _details.remove(id);
        _waiting.remove(id)?.complete(null);
        // An authoritative deletion needs no refresh. Inserting a banner
        // now would also push the reading position down by a full row.
        if (!deleted) _updates = true;
      });
    } else if (!_updates && type == 'message_new' && event['kind'] == 'post') {
      setState(() => _updates = true);
    }
  }

  void _clear() {
    _revision++;
    _items.clear();
    _details.clear();
    for (final job in _waiting.values) {
      job.complete(null);
    }
    _waiting.clear();
    _cursor = null;
    _updates = false;
    _error = null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _push.cancel();
    _clear();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (more && (_loading || _cursor == null)) return;
    _timer?.cancel();
    _timer = null;
    setState(() {
      if (!more) _clear();
      _error = null;
      _loading = true;
    });
    final revision = _revision;
    try {
      final page = await ref
          .read(socialPublicationsRepositoryProvider)
          .page(_mode, cursor: _cursor);
      if (!mounted || revision != _revision) return;
      setState(() {
        if (!more) _stamp = page.asOf;
        for (final row in page.items) {
          if (widget.channels.containsKey(row.channelId)) {
            _items.putIfAbsent(row.id, () => row);
          }
        }
        _cursor = page.cursor;
      });
    } catch (error) {
      if (mounted && revision == _revision) {
        setState(() => _error = discoveryError(error));
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  // Fetch only cards the viewport builds. Both densities share the same
  // request, including requests still in flight. Drop old decoded details.
  Future<Message?> _detail(DiscoveryItem item) {
    final cached = _details.remove(item.id);
    if (cached != null) {
      _details[item.id] = cached;
      return cached;
    }
    final job = Completer<Message?>();
    _details[item.id] = job.future;
    _waiting[item.id] = job;
    _pump();
    return job.future;
  }

  void _pump() {
    while (mounted && _active < 2 && _waiting.isNotEmpty) {
      final id = _waiting.keys.first;
      final job = _waiting.remove(id)!;
      final item = _items[id];
      if (item == null) {
        job.complete(null);
        continue;
      }
      _active++;
      _fetch(item, _revision).then(job.complete).whenComplete(() {
        _active--;
        if (!mounted) return;
        if (_details.length > 96) {
          final oldest = _details.keys
              .where((id) => !_waiting.containsKey(id))
              .firstOrNull;
          if (oldest != null) _details.remove(oldest);
        }
        _pump();
      });
    }
  }

  Future<Message?> _fetch(DiscoveryItem row, int revision) async {
    try {
      final channel = row.channelId!;
      final message = await ref
          .read(postRepositoryProvider)
          .getPost(channel, row.id);
      if (mounted &&
          revision == _revision &&
          identical(_items[row.id], row) &&
          message.id == row.id &&
          message.channelId == channel &&
          message.dmId == null &&
          message.isPost) {
        return message;
      }
    } catch (_) {
      // A stale snippet must not replace a denied full post.
    }
    return null;
  }

  void _source(DiscoveryItem item) {
    final state = ref.read(homeStateProvider);
    final home = ref.read(homeStateProvider.notifier);
    if (item.kind == 'group') {
      final dm = state.dms
          .where((d) => d.id == item.targetId && d.isGroup && !d.isSaved)
          .firstOrNull;
      if (dm != null) unawaited(home.selectDm(dm));
    } else if (item.kind == 'community') {
      final group = state.communities
          .where((c) => c.id == item.targetId)
          .firstOrNull;
      if (group == null) return;
      final room = group.channels.where((c) => c.type == 'text').firstOrNull;
      if (room != null) {
        unawaited(home.selectChannel(group, room));
      } else {
        home.browseCommunity(group.id);
        widget.home.onBack();
      }
    }
  }

  Future<void> _open(DiscoveryItem item) async {
    final channel = widget.channels[item.channelId];
    if (channel == null) return;
    final navigator = Navigator.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    final home = ref.read(homeStateProvider.notifier);
    final account = ref.read(sessionProvider);
    final callback = widget.home.onPost;
    final revision = home.selectionRevision;
    final source = await _fetch(item, _revision);
    if (!mounted || home.selectionRevision != revision) return;
    if (source == null) {
      Toast.warning(context, 'Публикация недоступна');
      _load();
      return;
    }
    _ranking.visit(channel.id);
    await home.selectStandaloneChannel(channel);
    if (!navigator.mounted ||
        !identical(account, container.read(sessionProvider))) {
      return;
    }
    final scope = ChannelScope(null, channel);
    if (container.read(homeStateProvider).scope?.key == scope.key) {
      callback(scope, item.id);
    }
  }

  Future<void> _copy(
    DiscoveryItem row,
    Message post, {
    required bool save,
  }) async {
    if (!_copying.add(row.id)) return;
    PublicationSource? source;
    try {
      source = await PublicationSource.verify(ref, post);
      if (!mounted || !identical(row, _items[row.id])) return;
      if (source == null || !source.valid) {
        Toast.warning(context, 'Публикация изменилась. Обновите ленту.');
        setState(() => _updates = true);
        return;
      }
      if (save) {
        await saveMessage(
          context,
          ref,
          post,
          publication: source,
          onSaved: () => _ranking.saved(row, active: true),
        );
      } else {
        await showForwardCopy(context, post, publication: source);
      }
    } catch (error) {
      if (mounted) Toast.warning(context, discoveryError(error));
    } finally {
      source?.close();
      _copying.remove(row.id);
    }
  }

  Future<void> _invite() async {
    final user = ref.read(sessionProvider);
    if (user == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _AddressedRequest(account: user.userId),
    );
    if (mounted && ok == true && identical(user, ref.read(sessionProvider))) {
      Toast.success(context, 'Запрос отправлен');
    }
  }

  void _hide(DiscoveryItem item) {
    final ranking = _ranking;
    final owner = ref.read(sessionProvider);
    ranking.hide(item);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Публикация скрыта'),
        action: SnackBarAction(
          label: 'Отменить',
          onPressed: () {
            if (mounted && identical(owner, ref.read(sessionProvider))) {
              ranking.unhide(item);
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(publicationPreferencesProvider);
    final density = ref.watch(feedDensityProvider);
    final compact = density.density == FeedDensity.compact;
    final ranked = _ranking.rank(_items.values, mode: _mode, asOf: _stamp);
    final rows = {for (final row in ranked) row.item.id: row};
    final colors = GrchatColors.of(context);
    return _SocialPage(
      header: _SocialHeader(
        home: widget.home,
        refresh: _loading ? null : _load,
        actions: [
          IconButton(
            key: const ValueKey('social.density'),
            tooltip: compact ? 'Развернуть публикации' : 'Компактная лента',
            icon: Icon(
              compact ? Icons.view_agenda_outlined : Icons.view_list_outlined,
            ),
            onPressed: ref.read(feedDensityProvider.notifier).toggle,
          ),
          SocialNotificationBell(onSource: _source),
        ],
        entries: [
          (
            icon: Icons.tune_rounded,
            label: 'Настройки ленты',
            run: () => showPublicationPreferences(context),
          ),
          (
            icon: Icons.alternate_email,
            label: 'Упоминания',
            run: () => _showMentions(context),
          ),
          (
            icon: Icons.link_rounded,
            label: 'Войти по приглашению',
            run: () => showServerDialog(context, ref, joining: true),
          ),
          (
            icon: Icons.person_add_alt_1_outlined,
            label: 'Пригласить',
            run: _invite,
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, box) {
          final pad = box.maxWidth > 680 ? 26.0 : 12.0;
          return Column(
            children: [
              if (_updates && box.maxHeight > 110)
                TextButton.icon(
                  key: const ValueKey('social.updates'),
                  onPressed: _load,
                  icon: const Icon(Icons.arrow_upward_rounded),
                  label: const Text('Обновить публикации'),
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: pad),
                  key: const ValueKey('social.feed'),
                  child: ReactionStage(
                    scope: (_mode, _revision, compact),
                    child: HistoryMotion(
                      key: _removals,
                      scope: (_mode, _revision, compact),
                      surface: colors.surface,
                      accent: colors.accentMuted,
                      ink: colors.textSecondary,
                      child: PublicationViewport(
                        key: ValueKey(_mode),
                        ids: rows.keys.toList(growable: false),
                        density: density.density,
                        onMore: _cursor == null || _loading || _error != null
                            ? null
                            : () => _load(more: true),
                        header: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final (mode, label) in const [
                                  (PublicationMode.forYou, 'Для вас'),
                                  (PublicationMode.subscriptions, 'Подписки'),
                                  (PublicationMode.friends, 'Друзья'),
                                ])
                                  ChoiceChip(
                                    key: ValueKey('social.mode.${mode.name}'),
                                    label: Text(label),
                                    showCheckmark: false,
                                    selected: mode == _mode,
                                    onSelected: (_) {
                                      if (_mode != mode) {
                                        _mode = mode;
                                        _load();
                                      }
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            const SocialMomentsStrip(),
                            if (!density.saved && !density.saving)
                              const Text('Не удалось запомнить вид ленты'),
                            const SizedBox(height: 8),
                          ],
                        ),
                        buildPost: (context, id) {
                          final row = rows[id]!;
                          return FutureBuilder<Message?>(
                            key: ObjectKey(row.item),
                            future: _detail(row.item),
                            builder: (context, snapshot) {
                              final message = snapshot.data;
                              if (message == null) {
                                if (snapshot.connectionState ==
                                    ConnectionState.waiting) {
                                  return SizedBox(
                                    height: compact ? 90 : 164,
                                    child: Center(
                                      child: Text(
                                        'Загрузка публикации…',
                                        style: TextStyle(
                                          color: colors.textMuted,
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                return ListTile(
                                  title: const Text('Публикация недоступна'),
                                  trailing: IconButton(
                                    tooltip: 'Повторить',
                                    icon: const Icon(Icons.refresh),
                                    onPressed: () =>
                                        setState(() => _details.remove(id)),
                                  ),
                                );
                              }
                              return HistoryMotionRow(
                                id: id,
                                child: _PublicationCard(
                                  key: ValueKey('social.post.$id'),
                                  post: message,
                                  source:
                                      widget.channels[row.item.channelId]!.name,
                                  reason: row.reason.label,
                                  compact: compact,
                                  open: () => _open(row.item),
                                  hide: _mode == PublicationMode.forYou
                                      ? () => _hide(row.item)
                                      : null,
                                  react: (active) => _ranking.reaction(
                                    row.item,
                                    active: active,
                                  ),
                                  save: () =>
                                      _copy(row.item, message, save: true),
                                  forward: () =>
                                      _copy(row.item, message, save: false),
                                ),
                              );
                            },
                          );
                        },
                        footer: Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 22),
                          child: Column(
                            children: [
                              if (_loading)
                                const LinearProgressIndicator()
                              else if (_error != null)
                                TextButton.icon(
                                  onPressed: () => _load(more: _cursor != null),
                                  icon: const Icon(Icons.refresh),
                                  label: Text(_error!),
                                )
                              else ...[
                                if (rows.isEmpty) ...[
                                  Text(switch (_mode) {
                                    PublicationMode.friends => 'Здесь появятся публикации, которыми поделятся друзья.',
                                    PublicationMode.forYou => 'Пока нет рекомендаций. Подпишитесь на интересные каналы.',
                                    PublicationMode.subscriptions => 'Здесь будут новые публикации ваших каналов.',
                                  }),
                                  TextButton.icon(
                                    onPressed:
                                        widget.home.onSearch ??
                                        () => showQuickNav(context, ref),
                                    icon: const Icon(Icons.search_rounded),
                                    label: const Text('Найти канал'),
                                  ),
                                ],
                                if (_cursor != null)
                                  TextButton(
                                    onPressed: () => _load(more: true),
                                    child: const Text('Загрузить ещё'),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PublicationCard extends ConsumerWidget {
  const _PublicationCard({
    super.key,
    required this.post,
    required this.source,
    required this.reason,
    required this.compact,
    required this.open,
    required this.hide,
    required this.react,
    required this.save,
    required this.forward,
  });
  final Message post;
  final String source, reason;
  final bool compact;
  final VoidCallback open, save, forward;
  final VoidCallback? hide;
  final ValueChanged<bool> react;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = GrchatColors.of(context);
    final when = DateTime.tryParse(post.createdAt)?.toLocal();
    final date = when == null
        ? ''
        : '${when.day}.${when.month.toString().padLeft(2, '0')} · ${TimeOfDay.fromDateTime(when).format(context)}';
    final media = post.attachments
        .where(
          (a) => a.mime.startsWith('image/') || a.mime.startsWith('video/'),
        )
        .firstOrNull;
    final features = ref.watch(messageFeaturesProvider).value;
    final canCopy = canForwardMessage(post, features);
    final channel = post.channelId!;
    // Keep acknowledged reactions alive when only the footer is hidden.
    if (compact && ref.watch(channelPostsSupportedProvider).value == true) {
      ref.watch(postEngagementProvider(channel).notifier);
    }
    final info = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                source,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                date,
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
        if (hide != null)
          IconButton(
            icon: const Icon(Icons.visibility_off_outlined, size: 18),
            onPressed: hide,
            tooltip: 'Скрыть из рекомендаций',
          ),
      ],
    );
    final caption = Text(
      reason,
      style: TextStyle(fontSize: 12, color: colors.textSecondary),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? 7 : 14),
      child: GrchatSurface(
        depth: GrchatDepth.card,
        color: colors.surface,
        radius: 16,
        child: AtlasInteraction(
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: open,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12 : 16,
                vertical: compact ? 8 : 14,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  info,
                  const SizedBox(height: 8),
                  if (compact)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            post.text.isEmpty ? 'Вложение' : post.text,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (media != null) ...[
                          const SizedBox(width: 10),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox.square(
                              dimension: 64,
                              child: ExcludeFocus(
                                child: IgnorePointer(
                                  child: ExcludeSemantics(
                                    child: AttachmentView(
                                      attachment: media,
                                      message: post,
                                      tile: true,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    )
                  else ...[
                    PostViewTracker(
                      channelId: channel,
                      postId: post.id,
                      child: PostBody(message: post),
                    ),
                    PostEngagementFooter(
                      channelId: channel,
                      post: post,
                      canModerate: false,
                      onOpenComments: open,
                      onReaction: react,
                    ),
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(child: caption),
                      if (!compact && canCopy) ...[
                        IconButton(
                          tooltip: 'Переслать',
                          icon: const Icon(Icons.forward_outlined, size: 20),
                          onPressed: forward,
                        ),
                        if (features?.contains('saved_messages_v') == true)
                          IconButton(
                            tooltip: 'В избранное',
                            icon: const Icon(Icons.bookmark_border, size: 20),
                            onPressed: save,
                          ),
                      ],
                      IconButton(
                        tooltip: 'Открыть публикацию',
                        icon: const AtlasPart(
                          offset: Offset(3, 0),
                          ms: 190,
                          child: Icon(Icons.arrow_forward_rounded, size: 20),
                        ),
                        onPressed: open,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _showMentions(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _Mentions());

class _Mentions extends ConsumerStatefulWidget {
  const _Mentions();
  @override
  ConsumerState<_Mentions> createState() => _MentionsState();
}

class _MentionsState extends ConsumerState<_Mentions> {
  late final _repo = ref.read(discoveryRepositoryProvider);
  final _items = <String, DiscoveryItem>{};
  late final StreamSubscription<Map<String, dynamic>> _events;
  String? _next, _issue;
  bool _busy = false;
  int _revision = 0;
  @override
  void initState() {
    super.initState();
    _events = ref.read(connectionProvider).pushes.listen((event) {
      if (!mounted) return;
      if (discoveryAccessChanged(event)) {
        _items.clear();
        _next = null;
        _load();
      } else if (event['type'] == 'message_deleted' ||
          event['type'] == 'message_edited') {
        setState(() => _items.remove(event['message_id']));
      }
    });
    _load();
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _issue = null;
    });
    try {
      final page = await _repo.feed(filter: 'timeline', cursor: _next);
      if (!mounted || revision != _revision) return;
      for (final item in page.items.where((i) => i.kind == 'mention')) {
        _items[item.id] = item;
      }
      _next = page.cursor;
    } catch (error) {
      if (mounted && revision == _revision) _issue = discoveryError(error);
    } finally {
      if (mounted && revision == _revision) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current =
        identical(ref.watch(discoveryRepositoryProvider), _repo) &&
        _repo.isActive;
    return AlertDialog(
      insetPadding: const EdgeInsets.all(14),
      title: const Text('Упоминания'),
      content: SizedBox(
        width: 480,
        height: 380,
        child: ListView(
          children: [
            if (current) ...[
              for (final item in _items.values)
                ListTile(
                  title: Text(item.title ?? '@${item.nick}'),
                  subtitle: Text(
                    item.snippet,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => showMessageContext(
                    context,
                    ref,
                    messageId: item.id,
                    channelId: item.channelId,
                    dmId: item.dmId,
                  ),
                ),
              if (_busy)
                const LinearProgressIndicator()
              else if (_issue != null || _next != null)
                TextButton(
                  onPressed: _load,
                  child: Text(_issue ?? 'Загрузить ещё'),
                )
              else if (_items.isEmpty)
                const Text('Упоминаний пока нет'),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

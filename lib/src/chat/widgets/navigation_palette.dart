part of 'dialogs.dart';

enum _NavigationMode { places, people, content }

enum _NavigationAction { openPlace, writeUser, openCatalog }

typedef _NavigationAnswer = ({_NavigationAction action, String value});

class _NavigationPlace {
  const _NavigationPlace(this.scope, this.label, this.hint)
    : community = null,
      contact = null;
  _NavigationPlace.contact(DiscoveryItem peer)
    : scope = null,
      community = null,
      contact = peer,
      label = peer.nick,
      hint = 'Друг · начать переписку';
  _NavigationPlace.community(Community item)
    : scope = null,
      community = item,
      contact = null,
      label = item.name,
      hint = 'Сервер · комнат: ${item.channels.length}';

  String get group => community != null
      ? 'Серверы'
      : scope is DmScope
      ? 'Переписки'
      : 'Каналы';
  String? get folderKey {
    if (community != null) return key;
    final destination = scope;
    if (destination is DmScope) return destination.key;
    if (destination is! ChannelScope) return null;
    return destination.community == null
        ? 'channel:${destination.channel.id}'
        : 'server:${destination.community!.id}';
  }

  final Scope? scope;
  final Community? community;
  final DiscoveryItem? contact;
  final String label;
  final String hint;

  String get key => contact != null
      ? 'friend:${contact!.id}'
      : scope?.key ?? (community == null ? 'saved' : 'server:${community!.id}');
}

Iterable<_NavigationPlace> _availableNavigationPlaces(
  HomeData data,
  String myId,
) sync* {
  for (final thread in data.dms) {
    final scope = DmScope(thread, myId);
    yield _NavigationPlace(
      scope,
      scope.title,
      thread.isGroup ? 'Группа' : 'Личные сообщения',
    );
  }
  for (final community in data.communities) {
    yield _NavigationPlace.community(community);
    for (final channel in community.channels) {
      final scope = ChannelScope(community, channel);
      if (channel.type == 'text') {
        yield _NavigationPlace(
          scope,
          channel.name,
          '${community.name} · Текстовый канал',
        );
      } else if (channel.type == 'voice') {
        yield _NavigationPlace(
          scope,
          channel.name,
          '${community.name} · Голосовая комната',
        );
      }
    }
  }
  for (final channel in data.myChannels) {
    yield _NavigationPlace(ChannelScope(null, channel), channel.name, 'Канал');
  }
}

/// Shared entry field. The local constructor has no submit callback, history
/// or remote suggestions. A private query never enters the global controller.
class UniversalSearchField extends StatelessWidget {
  const UniversalSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.hint,
    this.focusNode,
    this.onSubmit,
    this.suffix,
  }) : local = false;
  const UniversalSearchField.local({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.focusNode,
    this.suffix,
  }) : local = true,
       hint = 'Поиск на этом устройстве',
       onSubmit = null;

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hint;
  final VoidCallback onChanged;
  final VoidCallback? onSubmit;
  final bool local;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) => TextField(
    key: ValueKey(local ? 'search.private' : 'search.input'),
    controller: controller,
    focusNode: focusNode,
    autofocus: !local,
    autocorrect: !local,
    enableSuggestions: !local,
    enableIMEPersonalizedLearning: !local,
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(
      prefixIcon: const Icon(Icons.search_rounded),
      suffixIcon: suffix,
      filled: true,
      fillColor: GrchatColors.of(context).bgChat,
      hintText: hint,
    ),
    onChanged: (_) => onChanged(),
    onSubmitted: onSubmit == null ? null : (_) => onSubmit!(),
  );
}

class UniversalSearchPage extends ConsumerWidget {
  const UniversalSearchPage({
    super.key,
    required this.recentKeys,
    required this.onBack,
    this.backLabel,
    this.onPost,
  });

  final List<String> recentKeys;
  final VoidCallback onBack;
  final String? backLabel;
  final void Function(ChannelScope, String)? onPost;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(sessionProvider)?.userId;
    return Material(
      color: GrchatColors.of(context).bgChat,
      child: FocusTraversalGroup(
        child: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.escape): onBack},
          child: _NavigationPalette(
            key: ValueKey(account),
            initialMode: _NavigationMode.places,
            recentKeys: recentKeys,
            onBack: onBack,
            backLabel: backLabel,
            onPost: onPost,
            onAnswer: (answer) async {
              await _applyNavigationAnswer(context, ref, answer, account);
              if (context.mounted) onBack();
            },
          ),
        ),
      ),
    );
  }
}

class _NavigationPalette extends ConsumerStatefulWidget {
  const _NavigationPalette({
    required this.initialMode,
    required this.recentKeys,
    super.key,
    this.onBack,
    this.backLabel,
    this.onAnswer,
    this.onPost,
  });

  final _NavigationMode initialMode;
  final List<String> recentKeys;
  final VoidCallback? onBack;
  final String? backLabel;
  final void Function(ChannelScope, String)? onPost;
  final ValueChanged<_NavigationAnswer>? onAnswer;

  @override
  ConsumerState<_NavigationPalette> createState() => _NavigationPaletteState();
}

class _NavigationPaletteState extends ConsumerState<_NavigationPalette> {
  late _NavigationMode _mode = widget.initialMode;
  final _input = TextEditingController();
  final _focus = FocusNode(debugLabel: 'Navigation query');
  final _placesScroll = ScrollController();
  final _contentKey = GlobalKey<ScopeSearchState>();
  String? _group;
  int _selection = 0;
  int _searchGeneration = 0;
  bool _searching = false;
  bool _completed = false;
  String? _found;
  String? _error;

  @override
  void dispose() {
    _placesScroll.dispose();
    _focus.dispose();
    _input.dispose();
    super.dispose();
  }

  void _resetResult() {
    _selection = 0;
    _searchGeneration++;
    _searching = false;
    _found = null;
    _error = null;
    if (_placesScroll.hasClients) _placesScroll.jumpTo(0);
  }

  void _setMode(_NavigationMode mode) {
    if (_mode != mode) {
      setState(() {
        _mode = mode;
        _resetResult();
      });
    }
    _focus.requestFocus();
  }

  void _complete(_NavigationAction action, String value) {
    if (_completed || ModalRoute.of(context)?.isCurrent != true) return;
    _completed = true;
    final _NavigationAnswer result = (action: action, value: value);
    final callback = widget.onAnswer;
    if (callback == null) {
      Navigator.pop(context, result);
    } else {
      callback(result);
    }
  }

  String get _nick {
    final address = parseSearchAddress(_input.text);
    return address?.type == SearchTargetType.user
        ? address!.query
        : _input.text.trim();
  }

  Future<void> _findPerson() async {
    final query = _nick;
    if (query.isEmpty || _searching) return;
    final generation = ++_searchGeneration;
    setState(() {
      _found = null;
      _error = null;
      _searching = true;
    });
    try {
      final person = await ref.read(chatRepositoryProvider).findUser(query);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _searching = false;
        _found = person.nick;
      });
    } catch (error) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _searching = false;
        _error = searchErrorText(SearchTargetType.user, error);
      });
    }
  }

  void _moveSelection(int delta, List<double> offsets) {
    final length = offsets.length - 1;
    if (length == 0) return;
    final index = (_selection.clamp(0, length - 1) + delta).clamp(
      0,
      length - 1,
    );
    setState(() => _selection = index);
    if (!_placesScroll.hasClients) return;
    final position = _placesScroll.position;
    final firstPixel = offsets[index];
    final lastPixel = offsets[index + 1];
    final offset = firstPixel < position.pixels
        ? firstPixel
        : lastPixel > position.pixels + position.viewportDimension
        ? lastPixel - position.viewportDimension
        : position.pixels;
    if (offset != position.pixels) {
      _placesScroll.jumpTo(
        offset.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(homeStateProvider);
    final myId = ref.watch(sessionProvider)?.userId ?? '';
    final places = {
      for (final entry in _availableNavigationPlaces(data, myId))
        entry.key: entry,
    };
    final recent = <String>{
      if (data.scope case final scope?) scope.key,
      ...widget.recentKeys,
    }.where(places.containsKey).toSet();
    final query = _input.text.trim().toLowerCase().replaceFirst(
      RegExp(r'^#\s*'),
      '',
    );
    final folders = ref.watch(workspaceFoldersProvider);
    bool matches(_NavigationPlace entry) {
      if (_group != null && entry.group != _group) return false;
      return _matchesPlace(entry, query, folders);
    }

    final candidates = <_NavigationPlace>[];
    final headings = <int, String>{};
    void section(String heading, Iterable<_NavigationPlace> items) {
      final group = items.where(matches).toList();
      if (group.isEmpty) return;
      headings[candidates.length] = heading;
      candidates.addAll(group);
    }

    if (query.isEmpty) section('Недавние', recent.map((key) => places[key]!));
    for (final group in ['Переписки', 'Серверы', 'Каналы']) {
      section(
        group,
        places.values.where(
          (e) =>
              e.group == group && (query.isNotEmpty || !recent.contains(e.key)),
        ),
      );
    }
    final scaler = MediaQuery.textScalerOf(context);
    final offsets = <double>[0];
    for (var i = 0; i < candidates.length; i++) {
      offsets.add(
        offsets.last +
            scaler.scale(54) +
            (headings.containsKey(i) ? scaler.scale(26) : 0),
      );
    }
    final selected = candidates.isEmpty
        ? 0
        : _selection.clamp(0, candidates.length - 1);
    // Keep local navigation usable offline. Ctrl+K must also discover server
    // search on first use, before either Social Home or full search was opened.
    final capabilities =
        widget.onBack != null ||
            ref.read(discoveryCapabilitiesProvider.exists) ||
            ref.watch(connectionProvider).isOpen
        ? ref.watch(discoveryCapabilitiesProvider)
        : null;
    final supportsContent =
        capabilities != null &&
        !capabilities.isLoading &&
        capabilities.value?.search == true;
    final contentMode = supportsContent && _mode == _NavigationMode.content;
    final placesMode =
        _mode == _NavigationMode.places ||
        (!supportsContent && _mode == _NavigationMode.content);
    final atlas = GrchatColors.of(context);
    final colors = Theme.of(context).colorScheme;

    void submit() {
      if (contentMode) {
        _contentKey.currentState?.search();
        return;
      }
      if (placesMode) {
        if (candidates.isNotEmpty) {
          final index = _selection.clamp(0, candidates.length - 1);
          _complete(_NavigationAction.openPlace, candidates[index].key);
        }
      } else {
        _findPerson();
      }
    }

    final embedded = widget.onBack != null;
    final actions = <Widget>[
      TextButton(
        onPressed: () {
          final address = parseSearchAddress(_input.text);
          _complete(
            _NavigationAction.openCatalog,
            address?.type == SearchTargetType.server ? address!.query : '',
          );
        },
        child: const Text('Каталог сообществ'),
      ),
      if (!embedded)
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      if (!placesMode && !contentMode)
        TextButton(
          onPressed: _nick.isEmpty || _searching ? null : _findPerson,
          child: const Text('Найти'),
        ),
      if (!placesMode && _found != null)
        FilledButton(
          onPressed: () => _complete(_NavigationAction.writeUser, _found!),
          child: const Text('Написать'),
        ),
    ];
    final filters = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final label in [
            'Мои места',
            if (supportsContent) 'Сообщения',
            'Люди',
            'Каналы',
            'Серверы',
          ])
            Padding(
              padding: const EdgeInsets.only(right: 5),
              child: ChoiceChip(
                showCheckmark: false,
                side: BorderSide.none,
                selectedColor: atlas.surfaceSelected,
                backgroundColor: Colors.transparent,
                label: Text(label, style: TextStyle(color: atlas.textPrimary)),
                selected: placesMode
                    ? (_group ?? 'Мои места') == label
                    : label == (contentMode ? 'Сообщения' : 'Люди'),
                onSelected: (_) {
                  setState(() {
                    _group = ['Каналы', 'Серверы'].contains(label)
                        ? label
                        : null;
                    _resetResult();
                  });
                  _setMode(
                    label == 'Люди'
                        ? _NavigationMode.people
                        : label == 'Сообщения'
                        ? _NavigationMode.content
                        : _NavigationMode.places,
                  );
                },
              ),
            ),
        ],
      ),
    );
    final results = ListView.builder(
      key: const ValueKey('search.results'),
      controller: _placesScroll,
      padding: const EdgeInsets.only(right: 8),
      itemCount: candidates.length,
      itemBuilder: (context, index) {
        final place = candidates[index];
        final selectedRow = selected == index;
        final scope = place.scope;
        final icon = scope is ChannelScope
            ? (scope.channel.type == 'voice'
                  ? Icons.graphic_eq
                  : scope.community == null
                  ? Icons.campaign_outlined
                  : Icons.tag)
            : Icons.hub_outlined;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (headings[index] case final heading?)
              SizedBox(
                height: scaler.scale(26),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Text(
                      heading.toUpperCase(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1,
                        color: atlas.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            SizedBox(
              height: scaler.scale(54),
              child: Material(
                color: selectedRow ? atlas.surfaceSelected : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  key: ValueKey(place.key),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () =>
                      _complete(_NavigationAction.openPlace, place.key),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        scope is DmScope
                            ? Avatar(place.label, radius: 17)
                            : CircleAvatar(
                                radius: 17,
                                backgroundColor: atlas.bgSidebar,
                                child: Icon(
                                  icon,
                                  color: atlas.accent,
                                  size: 18,
                                ),
                              ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                place.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                place.hint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: atlas.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (selectedRow)
                          Icon(
                            Icons.keyboard_return_rounded,
                            size: 17,
                            color: atlas.accent,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (embedded)
              IconButton(
                tooltip: widget.backLabel ?? 'Назад к переписке',
                icon: const Icon(Icons.arrow_back),
                onPressed: widget.onBack,
              ).labelOnly,
            Expanded(
              child: Text(
                'Поиск и переход',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (!embedded)
              Text(
                'Esc',
                style: TextStyle(color: atlas.textMuted, fontSize: 12),
              ),
          ],
        ),
        const SizedBox(height: 10),
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter): submit,
            const SingleActivator(LogicalKeyboardKey.numpadEnter): submit,
            if (placesMode) ...{
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _moveSelection(1, offsets),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _moveSelection(-1, offsets),
            },
          },
          child: UniversalSearchField(
            controller: _input,
            focusNode: _focus,
            suffix: contentMode
                ? Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(4, 5, 6, 5),
                    child: FilledButton.tonal(
                      onPressed: _input.text.trim().isEmpty ? null : submit,
                      child: const Text('Найти'),
                    ),
                  )
                : null,
            hint: contentMode
                ? 'Слова из сообщения…'
                : placesMode
                ? 'Чат, сообщество, канал…'
                : 'Точный ник',
            onChanged: () => setState(_resetResult),
            onSubmit: submit,
          ),
        ),

        const SizedBox(height: 6),
        filters,
      ],
    );
    final footer = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (placesMode)
          Text(
            embedded
                ? supportsContent
                      ? 'Поиск по тексту — «Сообщения»'
                      : 'Поиск публикаций — в открытом канале'
                : '↑ ↓  Выбор     Enter  Открыть',
            style: TextStyle(color: atlas.textSecondary, fontSize: 12),
          ),
        ...actions,
      ],
    );
    Widget preview(_NavigationPlace place) {
      final scope = place.scope;
      final description =
          place.community?.description ??
          (scope is ChannelScope ? scope.channel.description : '');
      final groups = folders.items
          .where((item) => item.entries.contains(place.folderKey))
          .map((item) => item.name);
      return SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: atlas.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: atlas.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (scope is DmScope)
                Avatar(place.label, radius: 25)
              else
                CircleAvatar(
                  radius: 25,
                  backgroundColor: atlas.surfaceSelected,
                  child: Icon(
                    place.community != null
                        ? Icons.hub_outlined
                        : scope is ChannelScope && scope.channel.type == 'voice'
                        ? Icons.graphic_eq
                        : scope is ChannelScope && scope.community != null
                        ? Icons.tag
                        : Icons.campaign_outlined,
                    color: atlas.accent,
                  ),
                ),
              const SizedBox(height: 14),
              Text(
                place.label,
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(place.hint, style: TextStyle(color: atlas.textSecondary)),
              if (description.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(description, maxLines: 6, overflow: TextOverflow.ellipsis),
              ],
              if (groups.isNotEmpty) ...[
                const Divider(height: 28),
                Text(
                  groups.join(' · '),
                  style: TextStyle(color: atlas.textSecondary),
                ),
              ],
              const SizedBox(height: 18),
              FilledButton.tonalIcon(
                onPressed: submit,
                icon: const Icon(Icons.arrow_forward, size: 17),
                label: Text(
                  place.community != null
                      ? 'Открыть сообщество'
                      : scope is DmScope
                      ? 'Открыть переписку'
                      : scope is ChannelScope && scope.channel.type == 'voice'
                      ? 'Открыть лобби'
                      : 'Открыть канал',
                ),
              ),
            ],
          ),
        ),
      );
    }

    final body = LayoutBuilder(
      builder: (context, box) {
        final dense = box.maxHeight < 450 || scaler.scale(14) > 19;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: embedded ? MainAxisSize.max : MainAxisSize.min,
          children: [
            if (dense)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .45),
                child: SingleChildScrollView(child: header),
              )
            else
              header,
            const SizedBox(height: 6),
            Flexible(
              fit: embedded ? FlexFit.tight : FlexFit.loose,
              child: contentMode
                  ? SizedBox(
                      height: embedded ? double.infinity : 280,
                      child: ScopeSearch(
                        key: _contentKey,
                        query: _input.text,
                        onPost: widget.onPost,
                      ),
                    )
                  : placesMode && candidates.isNotEmpty
                  ? SizedBox(
                      height: embedded
                          ? double.infinity
                          : offsets.last.clamp(0, 242),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Scrollbar(
                              controller: _placesScroll,
                              child: results,
                            ),
                          ),
                          if (embedded && box.maxWidth >= 880 && !dense) ...[
                            const SizedBox(width: 20),
                            SizedBox(
                              width: box.maxWidth * .33,
                              child: preview(candidates[selected]),
                            ),
                          ],
                        ],
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: Column(
                        children: [
                          if (placesMode)
                            Text(
                              query.isEmpty
                                  ? 'Доступных мест пока нет'
                                  : 'В доступных местах нет совпадений',
                            )
                          else if (_searching)
                            const LinearProgressIndicator()
                          else if (_error case final error?)
                            Text(error, style: TextStyle(color: colors.error))
                          else if (_found case final nick?)
                            Text('Найден: $nick')
                          else
                            const Text(
                              'Укажите точный ник для поиска человека.',
                            ),
                        ],
                      ),
                    ),
            ),
            if (!contentMode) Divider(height: 10, color: atlas.borderSubtle),
            if (dense)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: footer,
              )
            else
              footer,
          ],
        );
      },
    );
    if (embedded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 16, 10),
        child: body,
      );
    }
    return Dialog(
      key: const ValueKey('search.palette'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      backgroundColor: atlas.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: atlas.borderSubtle),
      ),
      child: SizedBox(
        width: 660,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
          child: body,
        ),
      ),
    );
  }
}

bool _matchesPlace(
  _NavigationPlace entry,
  String query,
  WorkspaceFolders folders,
) {
  if (query.isEmpty) return true;
  final destination = entry.scope;
  final alias =
      entry.community?.alias ??
      (destination is ChannelScope ? destination.channel.alias : null);
  return (alias != null &&
          alias.isNotEmpty &&
          (alias.toLowerCase().contains(query) ||
              query ==
                  '${entry.community == null ? 'channel' : 'server'}/${alias.toLowerCase()}')) ||
      entry.label.toLowerCase().contains(query) ||
      entry.hint.toLowerCase().contains(query) ||
      folders.items.any(
        (f) =>
            f.name.toLowerCase().contains(query) &&
            f.entries.contains(entry.folderKey),
      );
}

class ScopedPlaces extends ConsumerWidget {
  const ScopedPlaces({super.key, required this.query, required this.scope});
  final String query;
  final WorkspaceFolders scope;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = ref.watch(sessionProvider)?.userId;
    final places =
        _availableNavigationPlaces(ref.watch(homeStateProvider), id ?? '')
            .where(
              (p) =>
                  p.folderKey != null &&
                  scope.permits(p.folderKey!) &&
                  _matchesPlace(
                    p,
                    query.trim().toLowerCase().replaceFirst(
                      RegExp(r'^#\s*'),
                      '',
                    ),
                    scope,
                  ),
            )
            .toList();
    if (places.isEmpty) return const Center(child: Text('Ничего не найдено'));
    return ListView.builder(
      itemCount: places.length,
      itemBuilder: (context, i) {
        final p = places[i];
        final icon = switch (p.scope) {
          DmScope(:final thread) =>
            thread.isGroup ? Icons.groups_outlined : Icons.person_outline,
          ChannelScope(:final channel, :final community) =>
            community == null
                ? Icons.campaign_outlined
                : channel.type == 'voice'
                ? Icons.volume_up_outlined
                : Icons.tag,
          _ => Icons.dns_outlined,
        };
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
          horizontalTitleGap: 8,
          minLeadingWidth: 20,
          leading: Icon(icon, size: 20),
          title: Text(p.label, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(p.hint, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: () => _applyNavigationAnswer(context, ref, (
            action: _NavigationAction.openPlace,
            value: p.key,
          ), id),
        );
      },
    );
  }
}

bool canForwardMessage(Message m, Set<String>? features) =>
    features?.contains('forward_privacy_v') == true &&
    !m.isCall &&
    m.id.isNotEmpty &&
    (m.text.isNotEmpty || m.attachments.isNotEmpty);

Future<void> showForwardCopy(
  BuildContext context,
  Message message, {
  ValueNotifier<bool>? galleryActive,
  bool verified = false,
  List<Message>? selection,
  PublicationSource? publication,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final session = container.read(sessionProvider);
  final source = container.read(homeStateProvider).scope?.key;
  final connection = container.read(connectionProvider);
  final access = container.read(forwardAccessProvider);
  final generation = connection.socketGeneration;
  final messages = selection ?? [message];
  if (publication != null &&
      (!publication.valid ||
          !identical(publication.post, message) ||
          selection != null ||
          galleryActive != null)) {
    return;
  }
  final flags = container.read(messageFeaturesProvider).asData?.value;
  if (session == null ||
      (publication == null && source == null) ||
      messages.isEmpty ||
      messages.any((m) => !canForwardMessage(m, flags))) {
    return;
  }
  final result = await showEscDialog<(Scope, ForwardDraft)>(
    context: context,
    builder: (_) => _ForwardCopy(
      messages,
      session.userId,
      source,
      connection,
      generation,
      access,
      galleryActive,
      verified,
      publication,
    ),
  );
  if (result == null ||
      !context.mounted ||
      container.read(sessionProvider) != session ||
      !identical(container.read(connectionProvider), connection) ||
      container.read(forwardAccessProvider) != access ||
      connection.socketGeneration != generation ||
      container.read(homeStateProvider).scope?.key != source ||
      galleryActive?.value == false ||
      publication?.valid == false) {
    return;
  }
  final (scope, draft) = result;
  if (container.read(forwardDraftsProvider).containsKey(scope.key)) {
    Toast.warning(context, 'В этом чате уже есть пересылка.');
    return;
  }
  final home = container.read(homeStateProvider.notifier);
  container.read(forwardDraftsProvider.notifier).begin(draft);
  // A gallery route is dismissed by its own scope listener.
  switch (scope) {
    case DmScope(:final thread):
      await home.selectDm(thread);
    case ChannelScope(:final community, :final channel):
      if (community == null) {
        await home.selectStandaloneChannel(channel);
      } else {
        await home.selectChannel(community, channel);
      }
  }
}

bool _sameForwardSource(Message before, Message now) =>
    identical(before, now) ||
    before.id == now.id &&
        before.dmId == now.dmId &&
        before.channelId == now.channelId &&
        before.editedAt == now.editedAt &&
        before.text == now.text &&
        listEquals(
          before.attachments.map((a) => a.fileId).toList(),
          now.attachments.map((a) => a.fileId).toList(),
        );

void _dismissStaleForward(BuildContext context) {
  final route = ModalRoute.of(context);
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (context.mounted && route?.isActive == true) {
      Navigator.of(context).removeRoute(route!);
    }
  });
}

Future<void> selectForwardMessages(
  BuildContext context,
  WidgetRef ref,
  Message initial,
) async {
  final source = ref.read(homeStateProvider).scope?.key;
  final session = ref.read(sessionProvider);
  final connection = ref.read(connectionProvider);
  final generation = connection.socketGeneration;
  final access = ref.read(forwardAccessProvider);
  if (source == null || session == null) return;
  final selected = {initial.id: initial};
  final result = await showEscDialog<List<Message>>(
    context: context,
    builder: (_) => Consumer(
      builder: (context, watch, _) {
        final home = watch.watch(
          homeStateProvider.select(
            (h) => (source: h.scope?.key, messages: h.messages),
          ),
        );
        final flags = watch.watch(messageFeaturesProvider).asData?.value;
        final messages = home.messages
            .where((m) => canForwardMessage(m, flags))
            .toList(growable: false);
        // Keep only current rows in the dialog. Losing a selected source
        // invalidates consent to the batch, including while a route is open.
        if (home.source != source ||
            watch.watch(sessionProvider) != session ||
            !identical(watch.watch(connectionProvider), connection) ||
            watch.watch(forwardAccessProvider) != access ||
            connection.socketGeneration != generation ||
            messages.where((m) {
                  final original = selected[m.id];
                  return original != null && _sameForwardSource(original, m);
                }).length !=
                selected.length) {
          _dismissStaleForward(context);
          return const SizedBox.shrink();
        }
        return StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: Text('Переслать · ${selected.length} из 7'),
            content: SizedBox(
              width: 430,
              height: 340,
              child: ListView.builder(
                reverse: true,
                itemCount: messages.length,
                itemBuilder: (_, i) {
                  final m = messages[messages.length - i - 1];
                  final checked = selected.containsKey(m.id);
                  return CheckboxListTile(
                    value: checked,
                    title: Text(
                      forwardSummary(m),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      m.authorNick,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onChanged: !checked && selected.length >= 7
                        ? null
                        : (next) => update(() {
                            if (next == true) {
                              selected[m.id] = m;
                            } else {
                              selected.remove(m.id);
                            }
                          }),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.pop(
                        context,
                        messages
                            .where((m) => selected.containsKey(m.id))
                            .toList(growable: false),
                      ),
                child: const Text('Получатель'),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (context.mounted &&
      result != null &&
      result.isNotEmpty &&
      ref.read(sessionProvider) == session &&
      identical(ref.read(connectionProvider), connection) &&
      connection.socketGeneration == generation &&
      ref.read(forwardAccessProvider) == access &&
      ref.read(homeStateProvider).scope?.key == source) {
    await showForwardCopy(context, result.first, selection: result);
  }
}

class _ForwardCopy extends ConsumerStatefulWidget {
  const _ForwardCopy(
    this.messages,
    this.account,
    this.source,
    this.connection,
    this.generation,
    this.access,
    this.galleryActive,
    this.verified,
    this.publication,
  );
  final PublicationSource? publication;
  final ValueNotifier<bool>? galleryActive;
  final bool verified;
  final List<Message> messages;
  final String account;
  final String? source;
  final Object connection;
  final int generation, access;
  @override
  ConsumerState<_ForwardCopy> createState() => _ForwardCopyState();
}

class _ForwardCopyState extends ConsumerState<_ForwardCopy> {
  String _query = '';
  String? _target, _folder, _error;
  bool _sending = false;
  final _contacts = <String, DiscoveryItem>{};
  String? _nextContacts;
  bool _loadingContacts = false, _contactsFailed = false;

  Future<void> _fetchContacts() async {
    if (_loadingContacts || !mounted) return;
    _loadingContacts = true;
    try {
      final capabilities = await ref.read(discoveryCapabilitiesProvider.future);
      if (!mounted || !capabilities.social || !_valid()) return;
      final rows = await ref
          .read(discoveryRepositoryProvider)
          .feed(filter: 'friends', cursor: _nextContacts);
      if (!_valid()) return;
      for (final contact in rows.items) {
        if (contact.kind == 'friend' &&
            contact.status == 'accepted' &&
            contact.nick.trim().isNotEmpty) {
          _contacts[contact.id] = contact;
        }
      }
      _contactsFailed = false;
      _nextContacts = rows.cursor;
    } catch (_) {
      _contactsFailed = true;
    } finally {
      if (mounted) setState(() => _loadingContacts = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _fetchContacts();
    widget.galleryActive?.addListener(_galleryChanged);
    widget.publication?.alive.addListener(_galleryChanged);
  }

  @override
  void dispose() {
    widget.galleryActive?.removeListener(_galleryChanged);
    widget.publication?.alive.removeListener(_galleryChanged);
    super.dispose();
  }

  void _galleryChanged() {
    if (widget.galleryActive?.value == false ||
        widget.publication?.valid == false) {
      _dismissStaleForward(context);
    }
  }

  Iterable<_NavigationPlace> _places(HomeData data) sync* {
    if (ref
                .read(messageFeaturesProvider)
                .asData
                ?.value
                .contains('saved_messages_v') ==
            true &&
        !(data.scope is DmScope && (data.scope as DmScope).thread.isSaved)) {
      yield const _NavigationPlace(null, 'Избранное', 'Личное пространство');
    }
    final known = {
      for (final d in data.dms)
        if (!d.isGroup)
          for (final member in d.members)
            if (member.userId != widget.account) member.nick.toLowerCase(),
    };
    for (final p in _availableNavigationPlaces(data, widget.account)) {
      final scope = p.scope;
      if (p.key ==
          (widget.publication == null
              ? widget.source
              : 'c:${widget.publication!.post.channelId}')) {
        continue;
      }
      if (scope is DmScope ||
          scope is ChannelScope &&
              (scope.community == null
                  ? scope.channel.canPublish
                  : scope.channel.type == 'text')) {
        yield p;
      }
    }
    for (final entry in _contacts.values) {
      if (!known.contains(entry.nick.toLowerCase())) {
        yield _NavigationPlace.contact(entry);
      }
    }
  }

  bool _valid() {
    if (!mounted ||
        ref.read(sessionProvider)?.userId != widget.account ||
        !identical(ref.read(connectionProvider), widget.connection) ||
        ref.read(connectionProvider).socketGeneration != widget.generation ||
        ref.read(forwardAccessProvider) != widget.access ||
        widget.galleryActive?.value == false ||
        ref
                .read(messageFeaturesProvider)
                .asData
                ?.value
                .contains('forward_privacy_v') !=
            true) {
      return false;
    }
    final home = ref.read(homeStateProvider);
    if (home.scope?.key != widget.source) return false;
    return _sourcesPresent(home);
  }

  bool _sourcesPresent(HomeData home) {
    if (widget.publication case final source?) {
      return source.valid &&
          widget.messages.length == 1 &&
          identical(widget.messages.single, source.post);
    }
    return widget.messages.every((m) {
      final matching = home.messages.where((v) => v.id == m.id).firstOrNull;
      if (matching != null) return _sameForwardSource(m, matching);
      return widget.verified &&
          widget.galleryActive?.value == true &&
          ((m.dmId != null && widget.source == 'd:${m.dmId}') ||
              (m.channelId != null && widget.source == 'c:${m.channelId}'));
    });
  }

  Future<void> _prepare() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      if (!_valid()) throw GrchatException('NOT_FOUND');
      final repo = ref.read(chatRepositoryProvider);
      _NavigationPlace? place() =>
          _places(ref.read(homeStateProvider))
              .where((v) => v.key == _target)
              .firstOrNull;
      final selected = place();
      if (selected == null) throw GrchatException('NO_PERMISSION');
      final Scope dest;
      final contact = selected.contact;
      if (contact != null) {
        // Only the explicit confirmation opens a thread. Do not send anything.
        final id = await repo.openDm(contact.nick);
        if (!_valid()) return;
        final home = ref.read(homeStateProvider.notifier);
        await home.refreshDms();
        if (!_valid()) return;
        final thread = ref
            .read(homeStateProvider)
            .dms
            .where(
              (d) =>
                  d.id == id &&
                  !d.isSaved &&
                  !d.isGroup &&
                  d.members.where((m) => m.userId != widget.account).length ==
                      1 &&
                  d.members.any(
                    (m) => m.userId != widget.account && m.nick == contact.nick,
                  ),
            )
            .firstOrNull;
        if (thread == null) throw GrchatException('NOT_FOUND');
        dest = DmScope(thread, widget.account);
        ref
            .read(forwardPinsProvider.notifier)
            .replaceContact(selected.key, dest.key);
        _target = dest.key;
      } else {
        dest =
            selected.scope ?? DmScope(await repo.openSaved(), widget.account);
      }
      if (!_valid()) return;
      if (ref.read(forwardDraftsProvider).containsKey(dest.key)) {
        setState(
          () => _error =
              'В этом чате уже есть пересылка. Завершите её или отмените.',
        );
        return;
      }
      final allowed = await repo.previewForward(dest.key, widget.messages);
      if (!_valid() || place() == null) throw GrchatException('NOT_FOUND');
      if (mounted) {
        Navigator.pop(context, (
          dest,
          preparedForward(dest.key, widget.messages, allowed),
        ));
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is GrchatException
              ? forwardFailure(error)
              : 'Не удалось подготовить пересылку. Проверьте соединение.',
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = ref.watch(homeStateProvider);
    if (ref.watch(sessionProvider)?.userId != widget.account ||
        home.scope?.key != widget.source ||
        ref.watch(forwardAccessProvider) != widget.access ||
        ref.watch(connectionProvider).socketGeneration != widget.generation ||
        !identical(ref.watch(connectionProvider), widget.connection) ||
        !_sourcesPresent(home)) {
      _dismissStaleForward(context);
      return const SizedBox.shrink();
    }
    final folders = ref.watch(workspaceFoldersProvider);
    final colors = GrchatColors.of(context);
    final pins = ref.watch(forwardPinsProvider);
    final matching = _places(home)
        .where(
          (p) =>
              _matchesPlace(p, _query, folders) &&
              (_folder == null ||
                  folders.items.any(
                    (f) => f.id == _folder && f.entries.contains(p.folderKey),
                  )),
        )
        .toList();
    final byKey = {for (final p in matching) p.key: p};
    final places = [
      ?byKey.remove('saved'),
      for (final key in pins) ?byKey.remove(key),
      ...byKey.values,
    ];
    final selected = places.where((v) => v.key == _target).firstOrNull;
    final m = widget.messages.first;
    final media = MediaQuery.of(context);
    final available =
        media.size.height - media.viewInsets.vertical - media.padding.vertical;
    final compact =
        available < 460 || (available < 560 && media.textScaler.scale(16) > 24);
    final close = IconButton(
      tooltip: 'Закрыть',
      onPressed: _sending ? null : () => Navigator.pop(context),
      icon: const Icon(Icons.close),
    );
    final filters = folders.items.isEmpty
        ? null
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final f in folders.items)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(
                        f.name,
                        style: TextStyle(
                          color: f.id == _folder
                              ? colors.accent
                              : colors.textSecondary,
                        ),
                      ),
                      selectedColor: colors.accentMuted,
                      checkmarkColor: colors.accent,
                      selected: f.id == _folder,
                      onSelected: _sending
                          ? null
                          : (v) => setState(() {
                              _folder = v ? f.id : null;
                              _target = null;
                            }),
                    ),
                  ),
              ],
            ),
          );
    final actions = <Widget>[
      if ((_contactsFailed || _nextContacts != null) && _folder == null)
        TextButton(
          key: const ValueKey('forward.contacts.more'),
          onPressed: _loadingContacts || _sending
              ? null
              : () {
                  setState(() {});
                  _fetchContacts();
                },
          child: Text(
            _contactsFailed ? 'Повторить загрузку друзей' : 'Ещё друзья',
          ),
        ),
      if (_error != null) Text(_error!, style: TextStyle(color: colors.danger)),
    ];
    // When the IME is visible, keep the same focused input and put optional
    // controls in the scrolling list so a recipient always has room.
    final prefix = <Widget>[if (compact) ?filters];
    final count = places.isEmpty ? 1 : places.length;
    return PopScope(
      canPop: !_sending,
      child: Dialog(
        backgroundColor: colors.surfaceElevated,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        child: SizedBox(
          width: 540,
          height: 582,
          child: Padding(
            padding: compact
                ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
                : const EdgeInsets.fromLTRB(20, 14, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.messages.length == 1
                              ? 'Переслать сообщение'
                              : 'Переслать · ${widget.messages.length}',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      close,
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 14),
                    child: Text(
                      [
                        for (final file in m.attachments) file.filename,
                        m.text,
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ),
                ],
                Row(
                  key: const ValueKey('forward.searchRow'),
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('forward.search'),
                        enabled: !_sending,
                        autofocus: true,
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search),
                          hintText: 'Имя, группа или канал',
                        ),
                        onChanged: (v) => setState(() {
                          _query = v.trim().toLowerCase();
                          _target = null;
                        }),
                      ),
                    ),
                    if (compact) close,
                  ],
                ),
                if (!compact) ?filters,
                SizedBox(height: compact ? 4 : 8),
                Expanded(
                  child: ScrollFoot(
                    color: colors.surfaceElevated,
                    child: ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.only(bottom: 18),
                      itemCount:
                          prefix.length +
                          count +
                          (compact ? actions.length : 0),
                      itemBuilder: (_, index) {
                        if (index < prefix.length) return prefix[index];
                        final i = index - prefix.length;
                        if (i >= count) return actions[i - count];
                        if (places.isEmpty) {
                          return const Center(
                            child: Text('Нет доступных получателей'),
                          );
                        }
                        final p = places[i];
                        return ListTile(
                          key: ValueKey('dest.${p.key}'),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          selectedTileColor: colors.accentMuted,
                          selected: p == selected,
                          leading: p.key == 'saved'
                              ? Icon(
                                  Icons.bookmark_outline,
                                  color: colors.accent,
                                )
                              : Avatar(p.label, radius: 18),
                          title: Text(
                            p.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            p.hint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (p == selected)
                                AtlasEnter(
                                  ms: 185,
                                  alpha: .45,
                                  scale: .76,
                                  peak: 1.07,
                                  peakAt: .65,
                                  child: Icon(
                                    Icons.check_circle,
                                    color: colors.accent,
                                    size: 20,
                                  ),
                                ),
                              if (p.key != 'saved')
                                IconButton(
                                  key: ValueKey('forward.pin.${p.key}'),
                                  style: IconButton.styleFrom(
                                    minimumSize: const Size.square(44),
                                  ),
                                  tooltip: pins.contains(p.key)
                                      ? 'Открепить получателя'
                                      : 'Закрепить получателя',
                                  icon: Icon(
                                    pins.contains(p.key)
                                        ? Icons.push_pin
                                        : Icons.push_pin_outlined,
                                    color: pins.contains(p.key)
                                        ? colors.accent
                                        : colors.textMuted,
                                    size: 18,
                                  ),
                                  onPressed: _sending
                                      ? null
                                      : () {
                                          if (_valid()) {
                                            ref
                                                .read(
                                                  forwardPinsProvider.notifier,
                                                )
                                                .toggle(p.key);
                                          }
                                        },
                                ),
                            ],
                          ),
                          onTap: _sending
                              ? null
                              : () {
                                  if (compact) FocusScope.of(context).unfocus();
                                  setState(() => _target = p.key);
                                },
                        );
                      },
                    ),
                  ),
                ),
                if (!compact) ...actions,
                SizedBox(height: compact ? 4 : 10),
                Row(
                  children: [
                    Expanded(
                      child: selected == null
                          ? const Text(
                              'Выберите получателя',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            )
                          : AtlasEnter(
                              ms: 225,
                              alpha: .45,
                              scale: .84,
                              peak: 1.1,
                              trigger: selected.key,
                              child: Tooltip(
                                message:
                                    '${selected.label}\nОткроется черновик',
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      selected.label,
                                      key: const ValueKey(
                                        'forward.destination',
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      compact
                                          ? 'В черновик'
                                          : 'Откроется черновик',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      key: const ValueKey('forward.confirm'),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.standard,
                        minimumSize: const Size(100, 44),
                      ),
                      onPressed: selected == null || _sending ? null : _prepare,
                      icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                      label: Text(_sending ? 'Проверка…' : 'Далее'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

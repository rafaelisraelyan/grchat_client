part of 'social_moments_strip.dart';

Future<void> _viewMoments(
  BuildContext context,
  SocialMomentsRepository repo,
  List<SocialMoment> items, {
  int start = 0,
  ValueChanged<SocialMoment>? onViewed,
}) async {
  final edit = await showDialog<SocialMoment>(
    context: context,
    builder: (_) => _MomentViewer(
      repo: repo,
      items: items,
      start: start,
      onViewed: onViewed,
    ),
  );
  if (edit != null && context.mounted && !edit.expired) {
    await _editMoment(context, repo, status: edit);
  }
}

class _MomentViewer extends ConsumerStatefulWidget {
  const _MomentViewer({
    required this.repo,
    required this.items,
    required this.start,
    this.onViewed,
  });
  final SocialMomentsRepository repo;
  final List<SocialMoment> items;
  final int start;
  final ValueChanged<SocialMoment>? onViewed;
  @override
  ConsumerState<_MomentViewer> createState() => _MomentViewerState();
}

class _MomentViewerState extends ConsumerState<_MomentViewer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _revision = 0;
  late int _index = widget.start;
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 8500),
  );
  late final StreamSubscription<bool> _changes;
  final _reply = TextEditingController();
  Timer? _expiry, _check;
  SocialMoment? _current;
  MomentMediaLease? _lease;
  MomentVideo? _clip;
  MomentVideoPlayback? _manager;
  ui.Image? _frame;
  String? _notice, _unavailable;
  bool _sending = false,
      _writing = false,
      _loading = true,
      _reactions = false,
      _paused = true;
  bool _playingCommand = false;
  double? _scrub;

  bool get _hasNext => _index + 1 < widget.items.length;
  bool get _active =>
      mounted &&
      ref.read(sessionProvider) != null &&
      identical(widget.repo, ref.read(socialMomentsRepositoryProvider));
  bool _live(int revision) =>
      _revision == revision && _active && _unavailable == null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _changes = widget.repo.changes.listen((clear) {
      if (clear && mounted) _revoke();
    });
    _clock.addStatusListener((status) {
      if (status != AnimationStatus.completed ||
          !mounted ||
          _loading ||
          _paused) {
        return;
      }
      if (_hasNext) {
        unawaited(_open(_index + 1));
      } else {
        setState(() => _paused = true);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _active) unawaited(_open(_index));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _revoke();
    } else if (state == AppLifecycleState.inactive && !_paused) {
      _pause();
    }
  }

  void _release() {
    _revision++;
    _expiry?.cancel();
    _check?.cancel();
    _lease?.close();
    _lease = null;
    _frame?.dispose();
    _frame = null;
    final old = _clip;
    _clip = null;
    if (old != null) {
      unawaited(old.close());
    } else if (_loading && _manager != null) {
      unawaited(_manager!.close());
    }
    _manager = null;
    _clock.reset();
    _current = null;
    _notice = null;
    _scrub = null;
    _paused = true;
    _playingCommand = false;
    _sending = false;
    _writing = false;
    _reactions = false;
    _reply.clear();
  }

  void _revoke([String message = 'Запись уже недоступна.']) {
    if (!mounted || _unavailable != null) return;
    _release();
    setState(() {
      _unavailable = message;
      _loading = false;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_changes.cancel());
    _release();
    _clock.dispose();
    _reply.dispose();
    super.dispose();
  }

  Future<void> _open(int index) async {
    if (!_active ||
        _sending ||
        _unavailable != null ||
        index < 0 ||
        index >= widget.items.length) {
      return;
    }
    _release();
    final revision = _revision;
    setState(() {
      _loading = true;
      _index = index;
    });
    try {
      final item = await widget.repo.get(widget.items[index]);
      if (!_live(revision)) return;
      _expiry = Timer(item.remaining, _revoke);
      if (item.mime == 'video/mp4') {
        final manager = ref.read(momentVideoProvider);
        _manager = manager;
        final clip = await manager.open(item);
        if (!_live(revision) || !clip.valid) {
          await clip.close();
          return;
        }
        _clip = clip;
        unawaited(
          clip.closed.then((_) {
            if (_live(revision)) _revoke('Просмотр завершён.');
          }),
        );
      } else if (item.mime != null) {
        final lease = await widget.repo.media(
          item,
          cancelled: () => !_live(revision),
        );
        if (!_live(revision) || !lease.valid) {
          lease.close();
          return;
        }
        _lease = lease;
        unawaited(
          lease.revoked.then((_) {
            if (_live(revision)) _revoke();
          }),
        );
        final image = await _decodeMoment(lease.bytes, item.mime!);
        if (!_live(revision) || !lease.valid) {
          image.dispose();
          return;
        }
        _frame = image;
      } else {
        _renewText(revision, item);
      }
      if (!_live(revision)) return;
      if (item.expired) {
        _revoke();
        return;
      }
      if (!mounted) return;
      final auto =
          item.kind == MomentKind.story &&
          _clip == null &&
          !MediaQuery.disableAnimationsOf(context) &&
          !MediaQuery.accessibleNavigationOf(context);
      setState(() {
        _current = item;
        _loading = false;
        _paused = !auto;
      });
      widget.onViewed?.call(item);
      if (auto) unawaited(_clock.forward());
    } on MediaTransferCancelled {
      if (_live(revision)) _revoke();
    } catch (error) {
      if (_live(revision)) _revoke(_momentError(error));
    }
  }

  void _renewText(int revision, SocialMoment item) {
    _check = Timer(const Duration(seconds: 20), () async {
      if (!_live(revision)) return;
      try {
        await widget.repo.get(item);
        if (_live(revision)) _renewText(revision, item);
      } catch (_) {
        if (_live(revision)) _revoke();
      }
    });
  }

  void _pause() {
    _clock.stop();
    final clip = _clip;
    if (clip != null) unawaited(clip.pause());
    if (!_paused) setState(() => _paused = true);
  }

  Future<void> _toggle() async {
    if (_current == null || _writing || _sending || _playingCommand) return;
    if (!_paused) {
      _pause();
      return;
    }
    final revision = _revision;
    setState(() {
      _playingCommand = true;
      _reactions = false;
    });
    try {
      final clip = _clip;
      if (clip != null) {
        await clip.play();
      } else {
        await widget.repo.get(_current!);
        if (_live(revision)) {
          unawaited(_clock.forward(from: _clock.isCompleted ? 0 : null));
        }
      }
      if (_live(revision)) setState(() => _paused = false);
    } catch (_) {
      if (_live(revision)) _revoke();
    } finally {
      if (_live(revision)) setState(() => _playingCommand = false);
    }
  }

  Future<void> _act(Future<void> Function(SocialMoment) action) async {
    final item = _current;
    final revision = _revision;
    if (item == null || _sending || !_live(revision)) return;
    if (item.expired) {
      _revoke();
      return;
    }
    _pause();
    setState(() {
      _sending = true;
      _notice = null;
    });
    try {
      await action(item);
    } on GrchatException catch (error) {
      if (!_live(revision)) return;
      if (const {
        'NOT_FOUND',
        'FORBIDDEN',
        'CONFLICT',
        'NOT_AUTHENTICATED',
      }.contains(error.code)) {
        _revoke();
      } else {
        _notice = _momentError(error);
      }
    } catch (_) {
      if (_live(revision)) {
        _notice = 'Не удалось подтвердить действие. Проверьте результат перед повтором.';
      }
    } finally {
      if (_live(revision)) setState(() => _sending = false);
    }
  }

  Future<void> _reaction(String reaction) {
    final revision = _revision;
    return _act((item) async {
      await widget.repo.react(
        item,
        item.myReaction == reaction ? null : reaction,
      );
      if (!_live(revision)) return;
      final updated = await widget.repo.get(item);
      if (!_live(revision)) return;
      _current = updated;
      _reactions = false;
    });
  }

  Future<void> _seek(double position) async {
    final clip = _clip;
    if (clip == null || _playingCommand) return;
    final revision = _revision;
    setState(() => _playingCommand = true);
    try {
      await clip.seek(Duration(milliseconds: position.round()));
    } catch (_) {
      if (_live(revision)) _revoke();
    } finally {
      if (_live(revision)) {
        setState(() {
          _scrub = null;
          _playingCommand = false;
        });
      }
    }
  }

  Widget _seekBar() {
    final state = ref.watch(mediaPlaybackProvider);
    final end = state.duration.inMilliseconds.toDouble();
    if (end <= 0 || state.id != _clip?.id) return const SizedBox.shrink();
    return Semantics(
      label: 'Позиция видео',
      child: Slider(
        key: const ValueKey<String>('moments.seek'),
        min: 0,
        max: end,
        value: (_scrub ?? state.position.inMilliseconds.toDouble()).clamp(
          0.0,
          end,
        ),
        onChangeStart: (_) => _pause(),
        onChanged: _playingCommand
            ? null
            : (value) => setState(() => _scrub = value),
        onChangeEnd: _seek,
      ),
    );
  }

  Future<void> _answer() {
    final revision = _revision;
    final text = _reply.text.trim();
    if (text.isEmpty || text.length > 2000) {
      setState(() => _notice = 'Напишите сообщение до 2000 символов.');
      return Future.value();
    }
    return _act((item) async {
      await widget.repo.reply(item, text);
      if (!_live(revision)) return;
      _reply.clear();
      _writing = false;
      _notice = 'Личное сообщение отправлено.';
    });
  }

  Future<void> _delete() {
    final revision = _revision;
    return _act((item) async {
      final agreed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Удалить запись?'),
          content: const SingleChildScrollView(
            child: Text(
              'Она исчезнет из ленты. Ранее полученные копии могут остаться у друзей.',
            ),
          ),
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
      if (agreed != true || !_live(revision)) return;
      await widget.repo.remove(item);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    });
  }

  Widget _header(SocialMoment item, GrchatColors c) {
    final count = widget.items.length;
    final age = Duration(hours: item.hours) - item.remaining;
    final when = age.inHours > 0
        ? '${age.inHours} ч назад'
        : age.inMinutes > 0
        ? '${age.inMinutes} мин назад'
        : 'Только что';
    final compact = MediaQuery.textScalerOf(context).scale(12) > 16;
    final playback = _clip == null ? null : ref.watch(mediaPlaybackProvider);
    final duration = playback?.duration.inMilliseconds ?? 0;
    final videoProgress = duration > 0
        ? (playback!.position.inMilliseconds / duration).clamp(0.0, 1.0)
        : 0.0;
    return Material(
      color: c.bgSidebar.withValues(alpha: .96),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.kind == MomentKind.story || count > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Row(
                children: [
                  for (int i = 0; i < count; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: AnimatedBuilder(
                          animation: _clock,
                          builder: (_, _) => LinearProgressIndicator(
                            borderRadius: BorderRadius.circular(4),
                            value: i < _index
                                ? 1.0
                                : i > _index
                                ? 0.0
                                : item.kind == MomentKind.status
                                ? 1.0
                                : _clip != null
                                ? videoProgress
                                : _clock.value,
                            minHeight: 3,
                            color: c.accent,
                            backgroundColor: c.borderSubtle,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
            child: Row(
              children: [
                Avatar(item.nick, radius: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.nick,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        compact ? _until(item) : '$when · ${_until(item)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (item.kind == MomentKind.story)
                  _MomentButton(
                    'pause',
                    _paused ? 'Продолжить' : 'Пауза',
                    _paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    _writing || _sending || _playingCommand ? null : _toggle,
                  ),
                _exit(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _exit() => _MomentButton(
    'exit',
    'Закрыть',
    Icons.close_rounded,
    () => Navigator.pop(context),
  );

  static const _reactionOptions = <String, (IconData, String)>{
    'like': (Icons.thumb_up_alt_outlined, 'Нравится'),
    'love': (Icons.favorite_outline_rounded, 'Люблю'),
    'fire': (Icons.local_fire_department_outlined, 'Огонь'),
    'celebrate': (Icons.celebration_outlined, 'Поздравляю'),
    'eyes': (Icons.visibility_outlined, 'Вижу'),
  };

  Widget _actions(SocialMoment item, GrchatColors c) {
    if (item.mine) {
      return Wrap(
        alignment: WrapAlignment.center,
        children: [
          if (item.kind == MomentKind.status)
            TextButton.icon(
              key: const ValueKey<String>('moments.edit'),
              onPressed: _sending ? null : () => Navigator.pop(context, item),
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Изменить'),
            ),
          for (final e in item.reactions.entries)
            Tooltip(
              message: _reactionOptions[e.key]!.$2,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_reactionOptions[e.key]!.$1),
                  Text(' ${e.value} '),
                ],
              ),
            ),
          _MomentButton(
            'delete',
            'Удалить запись',
            Icons.delete_outline_rounded,
            _sending ? null : _delete,
            color: c.danger,
          ),
        ],
      );
    }
    if (item.kind != MomentKind.story) return const SizedBox.shrink();
    final chosen = item.myReaction;
    if (_writing) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Личное сообщение для ${item.nick} останется в чате после окончания истории.',
            style: TextStyle(fontSize: 13, color: c.textSecondary),
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey<String>('moments.replyText'),
                  controller: _reply,
                  autofocus: true,
                  enabled: !_sending,
                  maxLength: 2000,
                  decoration: const InputDecoration(
                    hintText: 'Ответить…',
                    counterText: '',
                  ),
                ),
              ),
              _MomentButton(
                'cancelReply',
                'Отмена',
                Icons.close_rounded,
                _sending
                    ? null
                    : () {
                        _reply.clear();
                        setState(() {
                          _writing = false;
                          _notice = null;
                        });
                      },
              ),
              _MomentButton(
                'send',
                'Отправить личное сообщение',
                Icons.send_rounded,
                _sending ? null : _answer,
                color: c.accent,
              ),
            ],
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_reactions)
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              for (final option in _reactionOptions.entries)
                _MomentButton(
                  'react.${option.key}',
                  chosen == option.key ? 'Убрать реакцию' : option.value.$2,
                  option.value.$1,
                  _sending ? null : () => _reaction(option.key),
                  color: chosen == option.key ? c.accent : c.textSecondary,
                ),
            ],
          ),
        Material(
          color: c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextButton(
                  key: const ValueKey<String>('moments.reply'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 48),
                    alignment: Alignment.centerLeft,
                    foregroundColor: c.textSecondary,
                  ),
                  onPressed: _sending
                      ? null
                      : () {
                          _pause();
                          setState(() {
                            _writing = true;
                            _reactions = false;
                            _notice = null;
                          });
                        },
                  child: const Text(
                    'Ответить…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              _MomentButton(
                'reactions',
                chosen == null ? 'Добавить реакцию' : 'Изменить реакцию',
                chosen == null
                    ? Icons.favorite_border_rounded
                    : _reactionOptions[chosen]!.$1,
                _sending
                    ? null
                    : () {
                        _pause();
                        setState(() => _reactions = !_reactions);
                      },
                color: c.accent,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _body(
    SocialMoment item,
    GrchatColors c,
    VideoPlayerController? movie,
  ) {
    final image = _frame;
    final caption = item.text;
    return Column(
      children: [
        _header(item, c),
        Expanded(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final footer = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (caption.isNotEmpty && !_writing)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      child: Text(
                        caption,
                        style: TextStyle(
                          fontSize: 16,
                          color: c.textPrimary,
                          height: 1.35,
                        ),
                      ),
                    ),
                  if (movie != null && !_writing) _seekBar(),
                  if (_notice case final notice?)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        notice,
                        style: TextStyle(color: c.textSecondary),
                      ),
                    ),
                  if (widget.items.length > 1 && !_writing)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _MomentButton(
                          'previous',
                          'Предыдущая запись',
                          Icons.chevron_left_rounded,
                          _index > 0 && !_sending
                              ? () => _open(_index - 1)
                              : null,
                        ),
                        Text('${_index + 1} из ${widget.items.length}'),
                        _MomentButton(
                          'next',
                          'Следующая запись',
                          Icons.chevron_right_rounded,
                          _hasNext && !_sending
                              ? () => _open(_index + 1)
                              : null,
                        ),
                      ],
                    ),
                  _actions(item, c),
                ],
              );
              if (_writing || (image == null && movie == null)) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: footer,
                );
              }
              if (bounds.maxHeight < 218) {
                return SingleChildScrollView(
                  child: Column(
                    children: [
                      SizedBox(
                        height: 144,
                        width: double.infinity,
                        child: image != null
                            ? _MomentImage(image)
                            : _MomentVideoFrame(movie!),
                      ),
                      Padding(padding: const EdgeInsets.all(12), child: footer),
                    ],
                  ),
                );
              }
              return Column(
                children: [
                  Expanded(
                    child: ColoredBox(
                      color: c.bgApp,
                      child: image != null
                          ? _MomentImage(image)
                          : _MomentVideoFrame(movie!),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: bounds.maxHeight * .58,
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      child: footer,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final active =
        ref.watch(sessionProvider) != null &&
        identical(widget.repo, ref.watch(socialMomentsRepositoryProvider));
    final item = _current;
    final clip = _clip;
    final video = active && widget.items[_index].mime == 'video/mp4';
    if (active && widget.items.any((e) => e.mime == 'video/mp4')) {
      ref.watch(momentVideoProvider);
    }
    final playback = video ? ref.watch(mediaPlaybackProvider) : null;
    final movie =
        clip != null &&
            clip.valid &&
            playback?.id == clip.id &&
            playback?.protectedSource == true
        ? playback?.videoController
        : null;
    final inaccessible =
        !active ||
        _unavailable != null ||
        item?.expired == true ||
        _lease?.valid == false ||
        (clip != null && movie == null);
    return CallbackShortcuts(
      bindings: {
        if (!_writing && !_sending && !_loading && !inaccessible) ...{
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _open(_index + 1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _open(_index - 1),
          if (item?.kind == MomentKind.story)
            const SingleActivator(LogicalKeyboardKey.space): _toggle,
        },
      },
      child: Focus(
        autofocus: true,
        child: _MomentDialog(
          target: 'moments.viewer',
          child: inaccessible || item == null
              ? Column(
                  children: [
                    Align(alignment: Alignment.centerRight, child: _exit()),
                    Expanded(
                      child: Center(
                        child: inaccessible
                            ? Text(_unavailable ?? 'Запись уже недоступна.')
                            : const CircularProgressIndicator(),
                      ),
                    ),
                  ],
                )
              : _body(item, c, movie),
        ),
      ),
    );
  }
}

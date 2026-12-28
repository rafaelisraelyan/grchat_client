part of 'social_moments_strip.dart';

Future<void> _editMoment(
  BuildContext context,
  SocialMomentsRepository repo, {
  SocialMoment? status,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _MomentEditor(repo: repo, status: status),
);

class _MomentEditor extends ConsumerStatefulWidget {
  const _MomentEditor({required this.repo, this.status});
  final SocialMomentsRepository repo;
  final SocialMoment? status;
  @override
  ConsumerState<_MomentEditor> createState() => _MomentEditorState();
}

class _MomentEditorState extends ConsumerState<_MomentEditor> {
  late final _text = TextEditingController(text: widget.status?.text ?? '');
  final _permissions = GlobalKey();
  var _kind = MomentKind.status;
  late var _audience = widget.status?.audience ?? MomentAudience.self;
  int _hours = 24;
  bool _sending = false, _picking = false, _stale = false;
  bool _checking = true;
  SocialMoment? _previous;
  MomentSelection? _selection;
  _VideoPreview? _video;
  ui.Image? _frame;
  MomentMediaLease? _lease;
  String? _error;
  late final StreamSubscription<bool> _changes;
  Timer? _expiry;

  bool get _story => _kind == MomentKind.story;
  bool get _editing => widget.status != null;
  bool get _busy => _sending || _picking;
  bool get _active =>
      mounted &&
      !_stale &&
      ref.read(sessionProvider) != null &&
      identical(widget.repo, ref.read(socialMomentsRepositoryProvider));

  @override
  void initState() {
    super.initState();
    _changes = widget.repo.changes.listen((clear) {
      if (clear && _editing && !_sending) _invalidate();
    });
    unawaited(_prepare());
  }

  void _invalidate() {
    if (!mounted || _stale) return;
    _stale = true;
    _clearMedia();
    _text.clear();
    setState(() {});
  }

  Future<void> _prepare() async {
    final status = widget.status;
    try {
      if (!_active) return;
      if (status != null) {
        final current = await widget.repo.get(status);
        if (!_active) return;
        _expiry = Timer(current.remaining, _invalidate);
        if (current.mime != null) {
          final lease = await widget.repo.media(
            current,
            cancelled: () => !_active,
          );
          if (!_active) {
            lease.close();
            return;
          }
          _lease = lease;
          unawaited(lease.revoked.then((_) => _invalidate()));
          final image = await _decodeMoment(lease.bytes, current.mime!);
          if (!_active || !lease.valid) {
            image.dispose();
            return;
          }
          _frame = image;
        }
      } else {
        _previous = await widget.repo.statusFor(
          ref.read(sessionProvider)!.userId,
        );
      }
      if (_active) setState(() => _checking = false);
    } catch (error) {
      if (!mounted) return;
      if (_editing) {
        _invalidate();
        return;
      }
      setState(() => _error = _momentError(error));
    }
  }

  void _clearMedia() {
    _video?.close();
    _video = null;
    _frame?.dispose();
    _frame = null;
    _lease?.close();
    _lease = null;
    final bytes = _selection?.bytes;
    bytes?.fillRange(0, bytes.length, 0);
    _selection = null;
  }

  @override
  void dispose() {
    _stale = true;
    _expiry?.cancel();
    unawaited(_changes.cancel());
    _clearMedia();
    _text.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    if (_busy || _editing || !_active) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    MomentSelection? pending;
    _VideoPreview? video;
    ui.Image? frame;
    try {
      pending = await ref.read(momentMediaPickerProvider)(
        _story && Platform.isWindows,
      );
      if (pending == null || !_active) return;
      if (pending.mime == 'video/mp4') {
        if (!_story) {
          throw const MomentMediaException('Для статуса подходит только фото.');
        }
        video = _VideoPreview(ref.read(mediaPlaybackProvider.notifier));
        await video.start(pending.bytes);
        if (!_active) return;
        final state = ref.read(mediaPlaybackProvider);
        if (state.id != video.id ||
            state.videoController == null ||
            !state.protectedSource) {
          throw const MomentMediaException(
            'Не удалось показать это видео. Выберите другой MP4.',
          );
        }
      } else {
        frame = await _decodeMoment(pending.bytes, pending.mime, local: true);
      }
      if (!_active) return;
      _clearMedia();
      _selection = pending;
      _video = video;
      _frame = frame;
      pending = null;
      video = null;
      frame = null;
    } catch (error) {
      if (_active) _error = _momentError(error);
    } finally {
      final bytes = pending?.bytes;
      bytes?.fillRange(0, bytes.length, 0);
      video?.close();
      frame?.dispose();
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<bool> _confirmVideo(String warning) async {
    if (!_active) return false;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Отправить исходное видео?'),
        content: SingleChildScrollView(child: Text(warning)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отправить MP4'),
          ),
        ],
      ),
    );
    return yes == true && _active;
  }

  Future<void> _publish() async {
    if (_busy || _checking || !_active) return;
    final text = _text.text.trim();
    if (text.runes.length > 280 || text.contains('\u0000')) {
      setState(() => _error = 'Сократите подпись до 280 символов.');
      return;
    }
    if (_selection == null && _lease == null && (_story || text.isEmpty)) {
      setState(
        () => _error = _story
            ? 'Добавьте фото или видео.'
            : 'Напишите статус или добавьте фото.',
      );
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      if (widget.status case final status?) {
        await widget.repo.edit(status, text: text, audience: _audience);
      } else {
        await widget.repo.publish(
          kind: _kind,
          text: text,
          audience: _audience,
          hours: _hours,
          media: _selection?.bytes,
          mime: _selection?.mime,
          replacing: _story ? null : _previous,
          cancelled: () => !_active,
          confirmVideoMetadata: _confirmVideo,
        );
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } on MediaTransferCancelled {
      // Explicit cancellation of the per-file metadata warning keeps the draft.
    } catch (error) {
      if (_active) _error = _momentError(error);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _choice(
    String key,
    String title,
    bool selected,
    VoidCallback select, {
    bool radio = false,
  }) {
    final colors = GrchatColors.of(context);
    return Semantics(
      selected: selected,
      child: TextButton(
        key: ValueKey<String>('moments.$key'),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.standard,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          foregroundColor: selected ? colors.accent : colors.textSecondary,
          backgroundColor: selected ? colors.accentMuted : colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(GrchatRadius.control),
          ),
        ),
        onPressed: _busy ? null : select,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (radio) ...[
              Icon(
                selected ? Icons.radio_button_checked : Icons.radio_button_off,
                size: 18,
              ),
              const SizedBox(width: 8),
            ],
            Flexible(child: Text(title)),
          ],
        ),
      ),
    );
  }

  Widget _preview(GrchatColors c, VideoPlayerController? movie) {
    final hasVisual = _frame != null || movie != null;
    final condensed =
        MediaQuery.textScalerOf(context).scale(14) >= 20 ||
        MediaQuery.viewInsetsOf(context).bottom > 0;
    final icon = Icon(
      _story ? Icons.add_photo_alternate_outlined : Icons.photo_outlined,
      color: c.accent,
      size: condensed ? 24 : 32,
    );
    final videoAllowed = _story && Platform.isWindows;
    final style = TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      color: c.textSecondary,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: c.surface,
      ),
      child: Column(
        children: [
          if (hasVisual) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                height: 184,
                width: double.infinity,
                child: movie != null
                    ? _MomentVideoFrame(movie)
                    : _MomentImage(_frame!),
              ),
            ),
            if (!_editing)
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _pick,
                    child: const Text('Заменить'),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => setState(_clearMedia),
                    child: const Text('Убрать'),
                  ),
                ],
              ),
          ] else if (!_editing)
            InkWell(
              key: const ValueKey<String>('moments.media'),
              onTap: _busy ? null : _pick,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: condensed ? 8 : 20,
                ),
                constraints: BoxConstraints(minHeight: condensed ? 60 : 116),
                width: double.infinity,
                child: condensed
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          icon,
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              videoAllowed ? 'Фото или видео' : 'Добавить фото',
                              textAlign: TextAlign.center,
                              style: style,
                            ),
                          ),
                        ],
                      )
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          icon,
                          const SizedBox(height: 8),
                          Text(
                            videoAllowed
                                ? 'Добавить фото или видео'
                                : 'Добавить изображение',
                            textAlign: TextAlign.center,
                            style: style,
                          ),
                        ],
                      ),
              ),
            ),
          TextField(
            key: const ValueKey<String>('moments.text'),
            controller: _text,
            enabled: !_busy,
            minLines: 1,
            maxLines: 4,
            maxLength: 280,
            textAlign: TextAlign.center,
            decoration: InputDecoration(
              hintText: _story ? 'Подпись к истории' : 'Что у вас нового?',
              counterText: '',
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final current =
        ref.watch(sessionProvider) != null &&
        identical(ref.watch(socialMomentsRepositoryProvider), widget.repo);
    final video = _video;
    final playback = current && video != null
        ? ref.watch(mediaPlaybackProvider)
        : null;
    final controller =
        video != null &&
            video.valid &&
            playback?.id == video.id &&
            playback?.protectedSource == true
        ? playback?.videoController
        : null;
    final lost = !current || _stale;
    final videoGone = video != null && controller == null;
    final heading = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      color: c.textPrimary,
    );
    return PopScope(
      canPop: !_sending || lost,
      child: _MomentDialog(
        target: 'moments.editor',
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _story ? 'Моя история' : 'Мой статус',
                      style: TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  _MomentButton(
                    'close',
                    'Закрыть',
                    Icons.close_rounded,
                    _sending && !lost ? null : () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (lost)
                const Expanded(
                  child: Center(
                    child: Text('Запись недоступна. Закройте окно.'),
                  ),
                )
              else ...[
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!_editing) ...[
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final kind in MomentKind.values)
                                _choice(
                                  kind.name,
                                  kind == MomentKind.status
                                      ? 'Статус'
                                      : 'История',
                                  kind == _kind,
                                  () {
                                    if (_kind == kind) return;
                                    setState(() {
                                      _kind = kind;
                                      _audience = MomentAudience.self;
                                      if (!_story && _video != null) {
                                        _clearMedia();
                                      }
                                      _error = null;
                                    });
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (_picking || (_checking && _error == null))
                          const LinearProgressIndicator(),
                        _preview(c, controller),
                        if (videoGone)
                          const Text(
                            'Выберите видео ещё раз для предпросмотра.',
                          ),
                        if (!_editing && !_story && _previous != null)
                          const Text('Новый статус заменит предыдущий.'),
                        const SizedBox(height: 16),
                        Text('Видимость', key: _permissions, style: heading),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final audience in MomentAudience.values)
                              _choice(
                                audience.name,
                                audience == MomentAudience.self
                                    ? 'Только я'
                                    : 'Друзья',
                                _audience == audience,
                                () => setState(() => _audience = audience),
                                radio: true,
                              ),
                          ],
                        ),
                        if (_audience == MomentAudience.friends)
                          Text(
                            _editing
                                ? 'Друзья на момент публикации, которые остаются вашими друзьями.'
                                : 'Только текущие друзья, пока вы в друзьях.',
                            style: TextStyle(
                              color: c.textSecondary,
                              fontSize: 13,
                            ),
                          ),
                        const SizedBox(height: 12),
                        Text('Длительность', style: heading),
                        const SizedBox(height: 4),
                        if (widget.status case final status?)
                          Text('Без продления · ${_until(status)}')
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final h in momentHours)
                                _choice(
                                  'hours.$h',
                                  switch (h) {
                                    1 => '1 час',
                                    6 => '6 часов',
                                    12 => '12 часов',
                                    _ => '24 часа',
                                  },
                                  _hours == h,
                                  () => setState(() => _hours = h),
                                ),
                            ],
                          ),
                        const SizedBox(height: 10),
                        Text(
                          'Данные видны серверу. После окончания срока копии могут остаться у получателей и в резервных копиях.',
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 13,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_error case final message?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.danger),
                    ),
                  )
                else if (MediaQuery.sizeOf(context).width < 500 ||
                    MediaQuery.textScalerOf(context).scale(14) >= 20 ||
                    _selection != null)
                  TextButton.icon(
                    key: const ValueKey<String>('moments.summary'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.standard,
                      minimumSize: const Size(44, 44),
                    ),
                    onPressed: _busy
                        ? null
                        : () {
                            FocusScope.of(context).unfocus();
                            final target = _permissions.currentContext;
                            if (target != null) {
                              unawaited(Scrollable.ensureVisible(target));
                            }
                          },
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: Text(
                      '${_audience == MomentAudience.self ? 'Только я' : 'Друзья'} · ${_editing ? _until(widget.status!) : '$_hours ч'}',
                      style: const TextStyle(fontSize: 13),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (_checking && _error != null)
                  TextButton(
                    onPressed: () {
                      setState(() => _error = null);
                      unawaited(_prepare());
                    },
                    child: const Text('Повторить проверку'),
                  ),
                const SizedBox(height: 8),
                FilledButton(
                  key: const ValueKey<String>('moments.publish'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.standard,
                    minimumSize: const Size(44, 48),
                    backgroundColor: c.accent,
                    foregroundColor: c.onAccent,
                    disabledBackgroundColor: c.surfaceSelected,
                    disabledForegroundColor: c.textSecondary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(GrchatRadius.control),
                    ),
                  ),
                  onPressed: _checking || _busy || videoGone ? null : _publish,
                  child: Text(
                    _sending
                        ? 'Сохранение…'
                        : _editing
                        ? 'Сохранить'
                        : 'Опубликовать',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

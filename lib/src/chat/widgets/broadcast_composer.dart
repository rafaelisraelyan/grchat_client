import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../desktop/document_preview.dart';
import '../../media/media_playback.dart';
import '../../media/video_thumbnail.dart';
import '../../media/video_thumbnail_capture.dart';
import '../../transport/grchat_connection.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/atlas_motion.dart';
import '../../widgets/esc_pop.dart';
import '../../widgets/toast.dart';
import '../chat_repository.dart';
import '../file_api.dart';
import '../home_state.dart';
import '../models.dart';
import 'album_order.dart';
import 'media_composer.dart';
import 'media_composer_timeline.dart' show formatMediaTime;

class BroadcastComposer extends ConsumerStatefulWidget {
  const BroadcastComposer({
    super.key,
    required this.scope,
    this.readingArea,
    required this.accountId,
    required this.onPublish,
    this.onSchedule,
    this.onScheduleFiles,
    this.onQuietFiles,
    this.onQuietSchedule,
    this.onQueue,
  });

  final GlobalKey? readingArea;
  final ChannelScope scope;
  final String? accountId;
  final Future<void> Function(String text, ReviewedPublicationFile? attachment)
  onPublish;
  final Future<bool> Function(String)? onSchedule;
  final Future<bool> Function(String, ReviewedPublicationFile, bool)?
  onScheduleFiles;
  final Future<bool> Function(String)? onQuietSchedule;
  final Future<void> Function(String, ReviewedPublicationFile)? onQuietFiles;
  final VoidCallback? onQueue;

  @override
  ConsumerState<BroadcastComposer> createState() => _BroadcastComposerState();
}

enum _PublicationAction { preview, schedule, queue, silent, quietSchedule }

enum _DraftActivity {
  idle,
  choosingFile,
  preparingReview,
  reviewing,
  submitting,
}

typedef _DraftScope = ({String? account, String channelId});

class _PublicationFileChanged implements Exception {
  const _PublicationFileChanged();
}

/// Fingerprint of the chosen attachment. Only publication reads an upload
/// payload into memory. The staged thumbnail uses the native image pipeline.
class ReviewedPublicationFile {
  const ReviewedPublicationFile._(
    this._file,
    this._size,
    this._digest,
    this.previewImage,
    this.videoThumbnail, [
    this.others = const [],
    this.captionSide,
  ]);
  final List<ReviewedPublicationFile> others;
  final CaptionSide? captionSide;

  ReviewedPublicationFile withCaption(CaptionSide? side) =>
      ReviewedPublicationFile._(
        _file,
        _size,
        _digest,
        previewImage,
        videoThumbnail,
        others,
        side,
      );
  // Keep the side on the album, never nest a former cover's siblings.
  ReviewedPublicationFile _rebuild(List<ReviewedPublicationFile> files) {
    ReviewedPublicationFile copy(
      ReviewedPublicationFile f, [
      List<ReviewedPublicationFile> tail = const [],
      CaptionSide? side,
    ]) => ReviewedPublicationFile._(
      f._file,
      f._size,
      f._digest,
      f.previewImage,
      f.videoThumbnail,
      tail,
      side,
    );
    return copy(files.first, [
      for (final item in files.skip(1)) copy(item),
    ], captionSide);
  }

  AttachmentSource source(String mime) => (
    name: name,
    mime: mime,
    length: _size,
    digest: _digest,
    open: () => _file.readAsByteStream(),
  );

  static const _inlineImageLimit = 5 * 1024 * 1024;
  static const _pictureExtensions = {'png', 'jpg', 'jpeg', 'gif', 'webp'};
  final PlatformFile _file;
  final int _size;
  final Digest _digest;
  final Uint8List? previewImage;
  final Future<VideoNoteThumbnail?>? videoThumbnail;

  String get name => _file.name;
  String get extension => _file.extension?.toLowerCase() ?? '';
  String? get path => kIsWeb ? null : _file.path;
  bool get isImage => _pictureExtensions.contains(extension);
  int get size => _size;
  String get fingerprint => _digest.toString();

  static Future<ReviewedPublicationFile> _readPreview(PlatformFile file) async {
    final image =
        (kIsWeb || file.path == null) &&
            _pictureExtensions.contains(file.extension?.toLowerCase())
        ? BytesBuilder(copy: false)
        : null;
    var size = 0;
    final stream = file.readAsByteStream().map((chunk) {
      size += chunk.length;
      if (size <= _inlineImageLimit) {
        image?.add(chunk);
      } else {
        image?.clear();
      }
      return chunk;
    });
    final digest = await sha256.bind(stream).single;
    return ReviewedPublicationFile._(
      file,
      size,
      digest,
      image != null && image.isNotEmpty ? image.takeBytes() : null,
      !kIsWeb && file.extension?.toLowerCase() == 'mp4' && file.path != null
          ? extractVideoThumbnail(File(file.path!))
          : null,
    );
  }

  Future<Uint8List> readVerifiedBytes() async {
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in _file.readAsByteStream()) {
        if (bytes.length + chunk.length > _size) {
          throw const _PublicationFileChanged();
        }
        bytes.add(chunk);
      }
    } on Exception {
      throw const _PublicationFileChanged();
    }
    final verified = bytes.takeBytes();
    if (verified.length != _size || sha256.convert(verified) != _digest) {
      throw const _PublicationFileChanged();
    }
    return verified;
  }
}

final _publicationDraftProvider =
    Provider.family<_PublicationDraft, _DraftScope>((ref, scope) {
      ref.watch(sessionProvider.select((session) => session?.userId));
      final draft = _PublicationDraft(scope);
      ref.onDispose(draft.dispose);
      return draft;
    });

/// File selection is retained in memory in the active session. Text keeps the
/// existing per-account, per-channel local draft format.
class _PublicationDraft extends ChangeNotifier {
  _PublicationDraft(this.scope) {
    unawaited(_restore());
    text.addListener(_scheduleSave);
  }

  final _DraftScope scope;
  final text = TextEditingController();
  ReviewedPublicationFile? _attachment;
  _DraftActivity _activity = _DraftActivity.idle;
  Timer? _timer;
  bool _changed = false;
  bool _disposed = false;
  bool _needsFileSelection = false;
  String _lastText = '';
  String? _error;

  ReviewedPublicationFile? get attachment => _attachment;
  bool get busy => _activity != _DraftActivity.idle;
  bool get waiting =>
      _activity == _DraftActivity.preparingReview ||
      _activity == _DraftActivity.submitting;
  bool get hasContent => text.text.trim().isNotEmpty || _attachment != null;
  bool get canReview => hasContent && !_needsFileSelection;
  String? get error => _error;

  String? get _draftKey {
    final account = scope.account;
    if (account == null || account.isEmpty) return null;
    return 'broadcast.draft.v1.$account.${scope.channelId}';
  }

  Future<void> _restore() async {
    final key = _draftKey;
    if (key == null) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      if (_disposed || _changed) return;
      final stored = preferences.getString(key);
      if (stored != null && stored.isNotEmpty) {
        _lastText = stored;
        text.value = TextEditingValue(
          text: stored,
          selection: TextSelection.collapsed(offset: stored.length),
        );
      }
    } catch (_) {
      // The publisher stays available when local preferences cannot be read.
    }
  }

  void _scheduleSave() {
    if (_lastText == text.text) return;
    _lastText = text.text;
    _changed = true;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 350), _flush);
  }

  void _flush() {
    final key = _draftKey;
    if (key != null && _changed) unawaited(_save(key, text.text));
  }

  Future<void> _save(String key, String snapshot) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (snapshot.trim().isEmpty) {
        await preferences.remove(key);
      } else {
        await preferences.setString(key, snapshot);
      }
    } catch (_) {
      if (_lastText == snapshot && _error == null) {
        setError('Не удалось сохранить черновик на устройстве.');
      }
    }
  }

  void setError(String message) {
    if (_disposed) return;
    _error = message;
    notifyListeners();
  }

  void setAttachment(ReviewedPublicationFile? attachment) {
    if (_disposed ||
        (identical(_attachment, attachment) && !_needsFileSelection)) {
      return;
    }
    _attachment = attachment;
    _needsFileSelection = false;
    notifyListeners();
  }

  void requireFileSelection() {
    if (_disposed) return;
    _needsFileSelection = true;
    setError('Файл изменился после выбора. Выберите его заново.');
  }

  void setActivity(_DraftActivity activity) {
    if (_disposed || _activity == activity) return;
    _activity = activity;
    if (activity != _DraftActivity.idle) _error = null;
    notifyListeners();
  }

  void complete(String snapshot, ReviewedPublicationFile? attachment) {
    if (_disposed) return;
    if (text.text == snapshot) {
      text.clear();
      _timer?.cancel();
      _flush();
    }
    if (identical(_attachment, attachment)) setAttachment(null);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _flush();
    _disposed = true;
    text.dispose();
    super.dispose();
  }
}

class _BroadcastComposerState extends ConsumerState<BroadcastComposer> {
  final _inputFocus = FocusNode();

  @override
  void dispose() {
    _inputFocus.dispose();
    super.dispose();
  }

  Future<void> _chooseFile(_PublicationDraft draft) async {
    if (draft.busy) return;
    draft.setActivity(_DraftActivity.choosingFile);
    try {
      final multi =
          ref
              .read(messageFeaturesProvider)
              .value
              ?.contains('multi_attachment_v') ==
          true;
      final files = multi
          ? await FilePicker.pickFiles(dialogTitle: 'Вложения к публикации')
          : [?await FilePicker.pickFile(dialogTitle: 'Вложение к публикации')];
      if (files.length > 5) {
        draft.setError('Выберите не более пяти файлов.');
        return;
      }
      if (files.isNotEmpty && mounted) {
        draft.setActivity(_DraftActivity.preparingReview);
        final a = await ReviewedPublicationFile._readPreview(files.first);
        final rest = <ReviewedPublicationFile>[];
        for (final file in files.skip(1)) {
          rest.add(await ReviewedPublicationFile._readPreview(file));
        }
        if (mounted) {
          draft.setAttachment(
            ReviewedPublicationFile._(
              a._file,
              a._size,
              a._digest,
              a.previewImage,
              a.videoThumbnail,
              rest,
            ),
          );
        }
      }
    } catch (_) {
      draft.setError('Не удалось открыть или прочитать выбранный файл.');
    } finally {
      draft.setActivity(_DraftActivity.idle);
    }
  }

  Future<void> _review(_PublicationDraft draft) async {
    if (draft.busy || !draft.canReview) return;
    final snapshot = draft.text.text;
    final attachment = draft.attachment;
    final destination = widget.scope.title;
    final above =
        attachment?.captionSide == CaptionSide.above ||
        (attachment?.captionSide == null &&
            attachment?.isImage == true &&
            attachment!.others.isEmpty);
    draft.setActivity(_DraftActivity.reviewing);
    try {
      await showEscDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Предпросмотр публикации'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Канал: $destination'),
                  if (above && snapshot.trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    SelectableText(snapshot.trim()),
                  ],
                  if (attachment != null) ...[
                    const SizedBox(height: 12),
                    for (final item in [attachment, ...attachment.others])
                      _AttachmentPreview(file: item),
                  ],
                  if (!above && snapshot.trim().isNotEmpty) ...[
                    const SizedBox(height: 12),
                    SelectableText(snapshot.trim()),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Вернуться к черновику'),
            ),
          ],
        ),
      );
    } finally {
      draft.setActivity(_DraftActivity.idle);
    }
  }

  Future<void> _publish(_PublicationDraft draft, {bool silent = false}) async {
    if (draft.busy || !draft.canReview) return;
    final snapshot = draft.text.text;
    final attachment = draft.attachment;
    final publish = widget.onPublish;
    draft.setActivity(_DraftActivity.submitting);
    try {
      if (silent) {
        if (ref.read(sessionProvider)?.userId != widget.accountId ||
            ref.read(homeStateProvider).scope?.key != widget.scope.key ||
            ref
                    .read(messageFeaturesProvider)
                    .value
                    ?.contains('post_silent_v') !=
                true) {
          throw StateError('unavailable');
        }
        if (attachment != null) {
          await widget.onQuietFiles!(snapshot.trim(), attachment);
        } else {
          await ref
              .read(chatRepositoryProvider)
              .sendSilentPost(widget.scope.channel.id, snapshot.trim());
        }
      } else {
        await publish(snapshot.trim(), attachment);
      }
      draft.complete(snapshot, attachment);
    } on _PublicationFileChanged {
      draft.requireFileSelection();
    } catch (error) {
      if (error is TimeoutException || error is NotConnectedException) {
        draft.setError(
          'Подтверждение не получено. Проверьте ленту перед повтором.',
        );
      } else {
        draft.setError(
          attachment == null
              ? 'Не удалось отправить публикацию. Черновик сохранён.'
              : friendlyUploadError(error),
        );
      }
    } finally {
      draft.setActivity(_DraftActivity.idle);
    }
  }

  Future<void> _schedule(
    _PublicationDraft draft,
    Future<bool> Function(String) schedule,
  ) async {
    final snapshot = draft.text.text;
    final file = draft.attachment;
    if (draft.busy ||
        !draft.hasContent ||
        file != null && widget.onScheduleFiles == null) {
      return;
    }
    draft.setActivity(_DraftActivity.submitting);
    try {
      final accepted = file == null
          ? await schedule(snapshot.trim())
          : await widget.onScheduleFiles!(
              snapshot.trim(),
              file,
              schedule == widget.onQuietSchedule,
            );
      if (accepted) draft.complete(snapshot, file);
    } catch (_) {
      draft.setError('Не удалось запланировать публикацию.');
    } finally {
      draft.setActivity(_DraftActivity.idle);
    }
  }

  @override
  Widget build(BuildContext context) {
    final features = ref.watch(messageFeaturesProvider).value;
    final canPosition =
        features?.contains('caption_side_v') == true &&
        features?.contains('multi_attachment_v') == true;
    final draft = ref.watch(
      _publicationDraftProvider((
        account: widget.accountId,
        channelId: widget.scope.channel.id,
      )),
    );
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
        child: UnifiedMediaComposer(
          readingArea: widget.readingArea,
          scope: widget.scope,
          canRecord: !draft.busy,
          textBuilder: (context, recordActions) =>
              _textComposer(context, draft, recordActions, canPosition),
        ),
      ),
    );
  }

  Widget _textComposer(
    BuildContext context,
    _PublicationDraft draft,
    Widget? recordActions,
    bool canPosition,
  ) {
    final colors = GrchatColors.of(context);
    final input = TextField(
      controller: draft.text,
      focusNode: _inputFocus,
      readOnly: draft.busy,
      minLines: 1,
      maxLines: 5,
      maxLength: 2000,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      decoration: const InputDecoration(
        hintText: 'Новая публикация…',
        counterText: '',
        filled: false,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        border: InputBorder.none,
        contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      ),
    );
    final attach = IconButton(
      tooltip: draft.attachment == null ? 'Прикрепить' : 'Заменить вложение',
      onPressed: draft.busy ? null : () => _chooseFile(draft),
      icon: const Icon(Icons.attach_file, size: 20),
    ).labelOnly;
    final actions = ValueListenableBuilder<TextEditingValue>(
      valueListenable: draft.text,
      builder: (context, _, _) {
        final canSubmit = !draft.busy && draft.canReview;
        final schedule = widget.onSchedule;
        final queue = widget.onQueue;
        return LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(610);
            final showMenu = draft.hasContent || queue != null;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                attach,
                Expanded(child: input),
                ?recordActions,
                if (draft.hasContent || showMenu)
                  Material(
                    color: draft.hasContent
                        ? Theme.of(context).colorScheme.primary
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(13),
                    clipBehavior: Clip.antiAlias,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (draft.hasContent)
                          if (compact)
                            IconButton(
                              onPressed: canSubmit
                                  ? () => _publish(draft)
                                  : null,
                              tooltip: 'Опубликовать',
                              color: Theme.of(context).colorScheme.onPrimary,
                              icon: const Icon(Icons.send_rounded, size: 19),
                            ).labelOnly
                          else
                            TextButton(
                              onPressed: canSubmit
                                  ? () => _publish(draft)
                                  : null,
                              style: TextButton.styleFrom(
                                foregroundColor: Theme.of(context)
                                    .colorScheme
                                    .onPrimary,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                              ),
                              child: const Text('Опубликовать'),
                            ),
                        if (draft.hasContent && showMenu)
                          SizedBox(
                            width: 1,
                            height: 23,
                            child: ColoredBox(color: colors.borderSubtle),
                          ),
                        if (showMenu)
                          PopupMenuButton<_PublicationAction>(
                            popUpAnimationStyle: AtlasMotion.menu(context),
                            enabled: !draft.busy,
                            tooltip: 'Действия публикации',
                            icon: Icon(
                              Icons.expand_more,
                              color: draft.hasContent
                                  ? Theme.of(context).colorScheme.onPrimary
                                  : null,
                            ),
                            onSelected: (action) {
                              switch (action) {
                                case _PublicationAction.silent:
                                  _publish(draft, silent: true);
                                case _PublicationAction.preview:
                                  _review(draft);
                                case _PublicationAction.schedule:
                                  if (schedule != null) {
                                    _schedule(draft, schedule);
                                  }
                                case _PublicationAction.quietSchedule:
                                  _schedule(draft, widget.onQuietSchedule!);
                                case _PublicationAction.queue:
                                  queue?.call();
                              }
                            },
                            itemBuilder: (_) => [
                              if (draft.hasContent)
                                PopupMenuItem(
                                  value: _PublicationAction.preview,
                                  enabled: canSubmit,
                                  child: const Text('Предпросмотр'),
                                ),
                              if (draft.hasContent &&
                                  (draft.attachment == null ||
                                      widget.onQuietFiles != null &&
                                          ref
                                                  .read(messageFeaturesProvider)
                                                  .value
                                                  ?.contains(
                                                    'post_silent_files_v',
                                                  ) ==
                                              true) &&
                                  ref
                                          .read(messageFeaturesProvider)
                                          .value
                                          ?.contains('post_silent_v') ==
                                      true)
                                PopupMenuItem(
                                  value: _PublicationAction.silent,
                                  enabled: canSubmit,
                                  child: const Text(
                                    'Опубликовать без уведомления',
                                  ),
                                ),
                              if (widget.onQuietSchedule != null &&
                                  draft.hasContent &&
                                  (draft.attachment == null ||
                                      widget.onScheduleFiles != null) &&
                                  ref
                                          .read(messageFeaturesProvider)
                                          .value
                                          ?.contains('schedule_silent_v') ==
                                      true)
                                PopupMenuItem(
                                  value: _PublicationAction.quietSchedule,
                                  enabled: canSubmit,
                                  child: const Text(
                                    'Запланировать без уведомления',
                                  ),
                                ),
                              if (schedule != null && draft.hasContent)
                                PopupMenuItem(
                                  value: _PublicationAction.schedule,
                                  enabled:
                                      canSubmit &&
                                      (draft.attachment == null ||
                                          widget.onScheduleFiles != null),
                                  child: const Text('Запланировать публикацию'),
                                ),
                              if (queue != null)
                                const PopupMenuItem(
                                  value: _PublicationAction.queue,
                                  child: Text('Очередь публикаций'),
                                ),
                            ],
                          ).labelOnly,
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
    return Focus(
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.enter &&
            _inputFocus.hasFocus &&
            !HardwareKeyboard.instance.isShiftPressed &&
            HardwareKeyboard.instance.isControlPressed) {
          unawaited(_publish(draft));
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: ListenableBuilder(
        listenable: _inputFocus,
        builder: (context, child) => GrchatSurface(
          depth: GrchatDepth.composer,
          color: colors.surfaceElevated,
          outline: _inputFocus.hasFocus ? colors.accent : null,
          child: child!,
        ),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (draft.waiting) const LinearProgressIndicator(),
              if (draft.error case final message?)
                Semantics(
                  liveRegion: true,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        message,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                ),
              if (draft.attachment case final attachment?)
                LayoutBuilder(
                  builder: (context, bounds) {
                    final preview = AtlasEnter(
                      ms: 180,
                      alpha: 0,
                      offset: const Offset(0, 4),
                      child: _AttachmentPreview(
                        file: attachment,
                        compact: true,
                      ),
                    );
                    final controls = <Widget>[
                      if (canPosition)
                        PopupMenuButton<String>(
                          popUpAnimationStyle: AtlasMotion.menu(context),
                          tooltip: 'Расположение подписи',
                          enabled: !draft.busy,
                          initialValue: attachment.captionSide?.name ?? 'auto',
                          icon: AtlasEnter(
                            trigger: attachment.captionSide,
                            ms: 160,
                            scale: .75,
                            alpha: .2,
                            child: Icon(switch (attachment.captionSide) {
                              CaptionSide.above => Icons.vertical_align_top,
                              CaptionSide.below => Icons.vertical_align_bottom,
                              null => Icons.format_align_left,
                            }, size: 20),
                          ),
                          onSelected: (choice) {
                            if (identical(draft.attachment, attachment) &&
                                !draft.busy) {
                              draft.setAttachment(
                                attachment.withCaption(
                                  CaptionSide.parse(choice),
                                ),
                              );
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'auto',
                              child: Text('Автоматически'),
                            ),
                            PopupMenuItem(
                              value: 'above',
                              child: Text('Подпись сверху'),
                            ),
                            PopupMenuItem(
                              value: 'below',
                              child: Text('Подпись снизу'),
                            ),
                          ],
                        ),
                      if (attachment.others.isNotEmpty)
                        IconButton(
                          tooltip: 'Порядок вложений',
                          icon: const Icon(Icons.reorder_rounded),
                          onPressed: draft.busy
                              ? null
                              : () async {
                                  final files = [
                                    attachment,
                                    ...attachment.others,
                                  ];
                                  final account = widget.accountId;
                                  final channel = widget.scope.key;
                                  final order = await showAlbumOrder(context, [
                                    for (final file in files)
                                      (name: file.name, path: file.path),
                                  ], confirm: 'Готово');
                                  if (!mounted ||
                                      order == null ||
                                      draft.busy ||
                                      account != widget.accountId ||
                                      channel != widget.scope.key ||
                                      !identical(
                                        draft.attachment,
                                        attachment,
                                      )) {
                                    return;
                                  }
                                  draft.setAttachment(
                                    attachment._rebuild([
                                      for (final index in order) files[index],
                                    ]),
                                  );
                                },
                        ),
                      if (attachment.others.isNotEmpty)
                        PopupMenuButton<ReviewedPublicationFile>(
                          popUpAnimationStyle: AtlasMotion.menu(context),
                          tooltip: 'Убрать отдельное вложение',
                          enabled: !draft.busy,
                          onSelected: (remove) {
                            if (!identical(draft.attachment, attachment) ||
                                draft.busy) {
                              return;
                            }
                            final list = [attachment, ...attachment.others]
                              ..remove(remove);
                            draft.setAttachment(attachment._rebuild(list));
                          },
                          itemBuilder: (_) => [
                            for (final item in [
                              attachment,
                              ...attachment.others,
                            ])
                              PopupMenuItem(
                                value: item,
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.remove_circle_outline,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text('+${attachment.others.length} ▾'),
                          ),
                        ),
                      IconButton(
                        tooltip: 'Удалить вложение',
                        onPressed: draft.busy
                            ? null
                            : () => draft.setAttachment(null),
                        icon: const Icon(Icons.close, size: 18),
                      ).labelOnly,
                    ];
                    if (bounds.maxWidth < 390 ||
                        MediaQuery.textScalerOf(context).scale(14) > 22) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          preview,
                          Wrap(
                            alignment: WrapAlignment.end,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: controls,
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        const SizedBox(width: 8),
                        Expanded(child: preview),
                        ...controls,
                      ],
                    );
                  },
                ),
              actions,
            ],
          ),
        ),
      ),
    );
  }
}

class _AttachmentPreview extends StatelessWidget {
  const _AttachmentPreview({required this.file, this.compact = false});

  final ReviewedPublicationFile file;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final image = file.previewImage;
    final path = file.path;
    final size = compact ? 44.0 : 184.0;
    final fallback = Icon(
      file.isImage
          ? Icons.image_not_supported_outlined
          : Icons.insert_drive_file_outlined,
      color: GrchatColors.of(context).textSecondary,
    );
    final thumb = file.videoThumbnail != null
        ? FutureBuilder(
            future: file.videoThumbnail,
            builder: (_, snapshot) {
              final thumbnail = snapshot.data;
              return thumbnail == null
                  ? fallback
                  : Image.memory(thumbnail.jpeg, fit: BoxFit.cover);
            },
          )
        : image != null
        ? Image.memory(
            image,
            cacheWidth: compact ? 105 : 440,
            height: size,
            fit: compact ? BoxFit.cover : BoxFit.contain,
            semanticLabel: file.name,
            errorBuilder: (_, _, _) => fallback,
          )
        : file.isImage && path != null
        ? Image.file(
            File(path),
            key: ObjectKey(file),
            cacheWidth: compact ? 105 : 440,
            height: size,
            fit: compact ? BoxFit.cover : BoxFit.contain,
            semanticLabel: file.name,
            errorBuilder: (_, _, _) => fallback,
          )
        : fallback;
    final extension = file.extension.isEmpty
        ? 'Файл'
        : file.extension.toUpperCase();
    final length = file.size < 1024
        ? '${file.size} Б'
        : file.size < 1024 * 1024
        ? '${(file.size / 1024).toStringAsFixed(1)} КБ'
        : '${(file.size / (1024 * 1024)).toStringAsFixed(1)} МБ';
    final name = Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis);
    final details = Text(
      '$extension · $length',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelSmall,
    );
    final canPlay =
        path != null && const {'mp4', 'm4a'}.contains(file.extension);
    final action = canPlay
        ? IconButton(
            tooltip: file.extension == 'mp4'
                ? 'Посмотреть вложение'
                : 'Прослушать вложение',
            icon: const Icon(Icons.play_circle_outline),
            onPressed: () => showEscDialog<void>(
              context: context,
              builder: (_) => _LocalAttachmentPlayback(file: file),
            ),
          ).labelOnly
        : canOpenDocumentPreview(path, file.extension)
        ? IconButton(
            tooltip: 'Открыть документ',
            icon: const Icon(Icons.open_in_new),
            onPressed: () async {
              if (!await openDocumentPreview(path!, file.extension) &&
                  context.mounted) {
                Toast.error(context, 'Не удалось открыть документ.');
              }
            },
          ).labelOnly
        : null;
    if (!compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [thumb, const SizedBox(height: 5), name, details, ?action],
      );
    }
    return Row(
      children: [
        SizedBox.square(
          dimension: size,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: thumb,
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [name, details],
          ),
        ),
        ?action,
      ],
    );
  }
}

class _LocalAttachmentPlayback extends ConsumerStatefulWidget {
  const _LocalAttachmentPlayback({required this.file});
  final ReviewedPublicationFile file;

  @override
  ConsumerState<_LocalAttachmentPlayback> createState() =>
      _LocalAttachmentPlaybackState();
}

class _LocalAttachmentPlaybackState
    extends ConsumerState<_LocalAttachmentPlayback> {
  late final _id = 'publication-preview:${identityHashCode(this)}';
  late final _playback = ref.read(mediaPlaybackProvider.notifier);

  @override
  void dispose() {
    final playback = _playback;
    scheduleMicrotask(() => unawaited(playback.stopMessage(_id)));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(
      mediaPlaybackProvider.select((state) => state.id == _id ? state : null),
    );
    final controller = state?.videoController;
    final video = widget.file.extension == 'mp4';
    final playing = state?.phase == MediaPlaybackPhase.playing;
    return AlertDialog(
      title: Text(widget.file.name),
      content: SizedBox(
        width: 420,
        child: controller != null && controller.value.isInitialized
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AspectRatio(
                    aspectRatio: controller.value.aspectRatio,
                    child: VideoPlayer(controller),
                  ),
                  Text(formatMediaTime(controller.value.duration)),
                ],
              )
            : state?.phase == MediaPlaybackPhase.loading
            ? const LinearProgressIndicator()
            : state?.phase == MediaPlaybackPhase.failed
            ? const Text('Не удалось воспроизвести выбранный файл.')
            : null,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
        FilledButton.icon(
          onPressed: state?.phase == MediaPlaybackPhase.loading
              ? null
              : () => _playback.playPreview(
                  id: _id,
                  path: widget.file.path!,
                  durationMs: 0,
                  kind: video ? MediaMessageKind.video : MediaMessageKind.voice,
                ),
          icon: Icon(playing ? Icons.pause : Icons.play_arrow),
          label: Text(playing ? 'Пауза' : 'Воспроизвести'),
        ),
      ],
    );
  }
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../app/file_activity.dart';
import '../app/theme.dart';
import '../auth/auth_repository.dart';
import '../chat/file_api.dart';
import '../chat/models.dart';
import '../chat/widgets/attachment_save.dart'
    show attachmentBasename, pickAttachmentDirectory;
import '../chat/widgets/media_viewer.dart';
import '../widgets/attachment_index_views.dart' show formatAttachmentSize;
import '../widgets/toast.dart';
import 'secure_dm.dart';
import 'secure_media.dart';
import 'secure_voice.dart';

class SecureMediaButton extends StatefulWidget {
  const SecureMediaButton({
    super.key,
    required this.dm,
    required this.busy,
    required this.run,
  });
  final SecureDm dm;
  final bool busy;
  final Future<void> Function(Future<void> Function() operation) run;

  @override
  State<SecureMediaButton> createState() => _SecureMediaButtonState();
}

class _SecureMediaButtonState extends State<SecureMediaButton> {
  bool _choosing = false;
  MediaTransferCancellation? _cancel;

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _pick({bool voice = false, bool resume = false}) async {
    if (_choosing || widget.busy) return;
    final dm = widget.dm;
    final group = dm.groupId;
    final sender = dm.deviceId;
    if (group == null || sender == null || !dm.supportsMedia) return;
    bool current() =>
        mounted &&
        identical(widget.dm, dm) &&
        dm.supportsMedia &&
        dm.groupId == group &&
        dm.deviceId == sender;
    setState(() => _choosing = true);
    Uint8List? recording;
    try {
      final files = <SecureUpload>[];
      var expected = 1;
      if (resume) {
        if (!dm.hasStagedUpload || !dm.supportsStaging) return;
        expected = 0;
      } else if (voice) {
        recording = await showDialog<Uint8List>(
          context: context,
          barrierDismissible: false,
          builder: (_) => SecureVoiceDialog(current: current),
        );
        if (recording == null || !current()) return;
        files.add(SecureUpload.memory(recording, 'Голосовое сообщение.wav'));
      } else {
        final picked = await FilePicker.pickFiles(
          dialogTitle: 'Защищённые вложения',
        );
        if (!mounted || picked.isEmpty || !current()) return;
        expected = picked.length;
        if (expected <= secureAlbumLimit) {
          for (final entry in picked) {
            final path = entry.path;
            if (path == null) break;
            final file = File(path);
            files.add(SecureUpload(file, entry.name, await file.length()));
          }
        }
      }
      if (!mounted || !current()) return;
      if (expected != files.length ||
          files.any((f) => f.size < 1 || f.size > secureFileLimit) ||
          secureAlbumParts(files.map((item) => item.size)) > 4096) {
        Toast.show(
          context,
          'До 5 файлов, каждый до 31 МиБ. На альбом доступно 127 МиБ.',
        );
        return;
      }
      final cancellation = AlbumCancellation();
      _cancel = cancellation;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => _Review(
          files: files,
          dm: dm,
          cancellation: cancellation,
          publish: (caption, progress) async {
            if (!mounted || !current()) throw const MediaTransferCancelled();
            var sent = false;
            Object? failure;
            await widget.run(() async {
              try {
                if (dm.supportsStaging || dm.hasStagedUpload) {
                  await dm.sendAlbum(
                    files: dm.hasStagedUpload ? null : files,
                    caption: caption,
                    cancel: cancellation,
                    progress: progress,
                    onQueued: () => sent = true,
                  );
                  sent = true;
                  return;
                }
                await SecureMediaTransfer(
                  request: dm.mediaRequest,
                  group: group,
                  sender: sender,
                  cancel: cancellation,
                  isCurrent: current,
                  progress: progress,
                ).upload(files, (record, queued) async {
                  if (!mounted || !current()) {
                    throw const MediaTransferCancelled();
                  }
                  await dm.send(
                    caption.isNotEmpty ? caption : 'Вложения · ${files.length}',
                    media: record,
                    onQueued: () {
                      queued();
                      sent = true;
                    },
                  );
                  sent = true;
                });
              } catch (error) {
                failure = error;
              }
            });
            if (!sent) throw failure ?? StateError('Busy');
          },
        ),
      );
    } catch (_) {
      if (mounted) Toast.show(context, 'Не удалось выбрать вложения.');
    } finally {
      recording?.fillRange(0, recording.length, 0);
      _cancel?.cancel();
      _cancel = null;
      if (mounted) setState(() => _choosing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dm = widget.dm;
    if (dm.hasStagedUpload && !dm.pending) {
      return PopupMenuButton<bool>(
        tooltip: 'Незавершённая передача вложений',
        icon: const Icon(Icons.cloud_upload_outlined),
        enabled: !_choosing && !widget.busy,
        onSelected: (resume) async {
          if (resume) {
            await _pick(resume: true);
          } else {
            final discard = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('Отменить передачу?'),
                content: const Text(
                  'Зашифрованная копия для повтора будет удалена.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Оставить'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Удалить'),
                  ),
                ],
              ),
            );
            if (discard == true && mounted && identical(widget.dm, dm)) {
              await widget.run(dm.discardUpload);
            }
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: true,
            enabled: dm.supportsStaging,
            child: const Text('Продолжить передачу'),
          ),
          const PopupMenuItem(value: false, child: Text('Отменить передачу')),
        ],
      );
    }
    return PopupMenuButton<bool>(
      tooltip: 'Прикрепить зашифрованные файлы',
      icon: const Icon(Icons.attach_file_rounded),
      enabled: !_choosing && !widget.busy && widget.dm.supportsMedia,
      onSelected: (voice) => _pick(voice: voice),
      itemBuilder: (_) => [
        const PopupMenuItem(value: false, child: Text('Выбрать файлы')),
        if (Platform.isWindows)
          const PopupMenuItem(
            value: true,
            child: Text('Записать голосовое сообщение'),
          ),
      ],
    );
  }
}

class _Review extends StatefulWidget {
  const _Review({
    required this.files,
    required this.dm,
    required this.cancellation,
    required this.publish,
  });
  final List<SecureUpload> files;
  final SecureDm dm;
  final AlbumCancellation cancellation;
  final Future<void> Function(String caption, SecureProgress progress) publish;
  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  double? _progress;
  String? _error;
  late final _caption = TextEditingController(text: widget.dm.stagedCaption);
  @override
  void dispose() {
    _caption.dispose();
    widget.cancellation.cancel();
    super.dispose();
  }

  Future<void> _send() async {
    if (_progress != null) return;
    if (utf8.encode(_caption.text).length > 4096) {
      setState(() => _error = 'Сократите подпись.');
      return;
    }
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      await widget.publish(_caption.text.trim(), (value) {
        if (mounted && (_progress! + .02 < value || value == 1)) {
          setState(() => _progress = value);
        }
      });
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      if (widget.cancellation.isCancelled || error is MediaTransferCancelled) {
        Navigator.pop(context);
        return;
      }
      setState(() {
        _progress = null;
        _error = error is GrchatException && error.code == 'QUOTA_EXCEEDED'
            ? 'Квота вложений исчерпана.'
            : 'Отправка не завершена. Проверьте соединение и повторите.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _progress != null;
    final saved = widget.dm.hasStagedUpload;
    final c = GrchatColors.of(context);
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        backgroundColor: c.surface,
        title: const Text('Защищённые вложения'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (saved)
                  for (final file in widget.dm.stagedFiles)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${file.kind.label} · ${formatAttachmentSize(file.size)}',
                      ),
                    ),
                if (!saved)
                  for (final (index, file) in widget.files.indexed)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          file.kind.label,
                          formatAttachmentSize(file.size),
                        ].join(' · '),
                      ),
                      trailing:
                          file.kind == SecureMediaKind.video ||
                              file.kind == SecureMediaKind.circle
                          ? IconButton(
                              tooltip: file.kind == SecureMediaKind.circle
                                  ? 'Отправить как видео'
                                  : 'Отправить как видеокружок',
                              icon: Icon(
                                file.kind == SecureMediaKind.circle
                                    ? Icons.radio_button_checked
                                    : Icons.circle_outlined,
                              ),
                              onPressed: busy
                                  ? null
                                  : () => setState(
                                      () => widget.files[index] = file.asCircle(
                                        file.kind != SecureMediaKind.circle,
                                      ),
                                    ),
                            )
                          : null,
                    ),
                TextField(
                  controller: _caption,
                  enabled: !busy && !saved,
                  maxLength: 512,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(
                    hintText: 'Подпись к вложениям',
                  ),
                ),
                if (busy)
                  LinearProgressIndicator(
                    value: _progress,
                    semanticsLabel: 'Передача зашифрованных блоков',
                  ),
                if (_error case final error?)
                  Semantics(liveRegion: true, child: Text(error)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _progress == 1
                ? null
                : () {
                    if (busy) {
                      widget.cancellation.discard();
                    } else {
                      Navigator.pop(context);
                    }
                  },
            child: Text(saved && !busy ? 'Позже' : 'Отмена'),
          ),
          FilledButton(
            onPressed: busy ? null : _send,
            child: Text(saved ? 'Продолжить' : 'Отправить'),
          ),
        ],
      ),
    );
  }
}

/// Called only after explicit confirmation and a destination choice.
Future<void> exportSecureCopy(
  Directory folder,
  String filename,
  Uint8List bytes,
  bool Function() current,
) => windowFiles.privateTransfer(() async {
  if (!current()) throw const MediaTransferCancelled();
  final target = File(
    folder.path + Platform.pathSeparator + attachmentBasename(filename),
  );
  await target.create(exclusive: true);
  var complete = false;
  try {
    if (!current()) throw const MediaTransferCancelled();
    await target.writeAsBytes(bytes, flush: true);
    if (!current()) throw const MediaTransferCancelled();
    complete = true;
  } finally {
    if (!complete) {
      try {
        await target.delete();
      } on PathNotFoundException {
        // Already removed.
      }
    }
  }
});

class SecureMediaGallery extends StatefulWidget {
  const SecureMediaGallery({
    super.key,
    required this.dm,
    required this.message,
  });
  final SecureDm? dm;
  final SecureText message;
  @override
  State<SecureMediaGallery> createState() => _SecureMediaGalleryState();
}

class _SecureMediaGalleryState extends State<SecureMediaGallery> {
  MediaTransferCancellation? _cancel;
  String? _active;
  double _progress = 0;

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(SecureMediaGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id ||
        oldWidget.dm != widget.dm ||
        widget.dm?.supportsMedia != true ||
        widget.message.deleted) {
      _cancel?.cancel();
    }
  }

  Future<void> _open(SecureAttachment item, {bool save = false}) async {
    final dm = widget.dm;
    final group = dm?.groupId;
    final sender = widget.message.senderDeviceId;
    if (dm == null || group == null || sender == null || _active != null) {
      return;
    }
    final cancellation = _cancel = MediaTransferCancellation();
    bool current() =>
        mounted &&
        !cancellation.isCancelled &&
        dm.supportsMedia &&
        dm.groupId == group &&
        (sender == dm.deviceId || sender == dm.peerDevice);
    setState(() {
      _active = item.id;
      _progress = 0;
    });
    Uint8List? bytes;
    Directory? folder;
    try {
      if (save || item.kind == SecureMediaKind.document) {
        final approved = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Сохранить открытый файл?'),
            content: const Text(
              'Вне GRChat файл не зашифрован. Выберите локальную папку без облачной синхронизации и резервного копирования.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Сохранить копию'),
              ),
            ],
          ),
        );
        if (approved != true || !current()) return;
        folder = await pickAttachmentDirectory(
          'Сохранить незашифрованную копию',
        );
        if (folder == null || !current()) return;
      }
      bytes = await SecureMediaTransfer(
        request: dm.mediaRequest,
        group: group,
        sender: sender,
        isCurrent: current,
        cancel: cancellation,
        progress: (value) {
          if (current() && (value > _progress + .02 || value == 1)) {
            setState(() => _progress = value);
          }
        },
      ).download(item);
      if (!mounted || !current()) return;
      if (folder != null) {
        await exportSecureCopy(folder, item.name, bytes, current);
        if (mounted && current()) {
          Toast.show(context, 'Копия сохранена без шифрования.');
        }
      } else {
        final attachment = Attachment(
          fileId: item.id,
          filename: item.name,
          sizeBytes: item.size,
          mime: switch (item.kind) {
            SecureMediaKind.image => 'image/*',
            SecureMediaKind.voice => 'audio/*',
            _ => 'video/mp4',
          },
        );
        await showPrivateMediaViewer(
          context,
          attachment,
          bytes,
          dmId: dm.dmId,
          current: current,
          renew: () async {
            if (!current()) throw const MediaTransferCancelled();
            final response = await dm.mediaRequest('secure_blob_get', {
              'blob_id': item.id,
              'sender_device_id': sender,
              'part': 0,
            });
            if (!current() || response['type'] != 'secure_blob_get') {
              throw const MediaTransferCancelled();
            }
          },
          circle: item.kind == SecureMediaKind.circle,
        );
      }
    } on MediaTransferCancelled {
      return;
    } on PathExistsException {
      if (mounted) {
        Toast.show(context, 'Файл уже существует. Выберите другую папку.');
      }
    } on FileSystemException {
      if (mounted) {
        Toast.show(
          context,
          'Не удалось сохранить копию. Проверьте доступ и место на диске.',
        );
      }
    } catch (_) {
      if (mounted) {
        Toast.show(context, 'Не удалось проверить и открыть вложение.');
      }
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
      if (mounted) setState(() => _active = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<SecureAttachment> items;
    try {
      items = SecureAttachment.parse(widget.message.media!);
    } catch (_) {
      return const Text('Неизвестный формат вложения');
    }
    final available =
        widget.dm?.supportsMedia == true &&
        widget.message.senderDeviceId != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final item in items)
          Material(
            type: MaterialType.transparency,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(switch (item.kind) {
                SecureMediaKind.image => Icons.image_outlined,
                SecureMediaKind.circle => Icons.radio_button_checked,
                SecureMediaKind.video => Icons.play_circle_outline,
                SecureMediaKind.voice => Icons.graphic_eq_rounded,
                SecureMediaKind.document => Icons.description_outlined,
              }),
              title: Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: _active == item.id
                  ? LinearProgressIndicator(
                      value: _progress,
                      semanticsLabel: 'Проверка вложения',
                    )
                  : Text(
                      available
                          ? [
                              item.kind.label,
                              formatAttachmentSize(item.size),
                            ].join(' · ')
                          : 'Файл недоступен в архиве',
                    ),
              enabled: available && (_active == null || _active == item.id),
              onTap: _active == null ? () => _open(item) : null,
              trailing: _active == item.id
                  ? IconButton(
                      tooltip: 'Отменить загрузку',
                      icon: const Icon(Icons.close),
                      onPressed: () => _cancel?.cancel(),
                    )
                  : available && item.kind != SecureMediaKind.document
                  ? IconButton(
                      tooltip: 'Сохранить незашифрованную копию',
                      icon: const Icon(Icons.download_outlined),
                      onPressed: _active == null
                          ? () => _open(item, save: true)
                          : null,
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/file_activity.dart';
import '../../app/providers.dart';
import '../../media/media_edit_file.dart';
import '../../widgets/action_hints.dart';
import '../../widgets/toast.dart';
import '../file_api.dart';
import '../home_state.dart';
import '../models.dart';

/// Both export paths need a local directory for exclusive file creation.
Future<Directory?> pickAttachmentDirectory(String title) async {
  if (Platform.isAndroid) {
    // A SAF content URI cannot be opened by dart:io. Keep the existing
    // path-based Android export until there is a SAF writer.
    // ignore: deprecated_member_use
    final path = await FilePicker.getDirectoryPath(dialogTitle: title);
    return path == null ? null : Directory(path);
  }
  final uri = await FilePicker.pickDirectory(dialogTitle: title);
  return uri == null ? null : Directory.fromUri(uri);
}

String attachmentBasename(String value) {
  final leaf = value.split(RegExp(r'[\\/]')).last;
  var name = leaf
      .replaceAll(RegExp(r'[\x00-\x1f:*?"<>|\u202a-\u202e\u2066-\u2069]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) return 'attachment';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9]) *(?:\.|$)',
    caseSensitive: false,
  ).hasMatch(name)) {
    name = '_$name';
  }
  return name;
}

/// A verified private download is copied in bounded blocks to a newly reserved
/// destination. Existing paths are never truncated, even on a duplicate click.
Future<File> saveNewAttachment(
  Directory directory,
  Attachment attachment,
  File source,
  MediaTransferCancellation cancellation, {
  void Function(double)? onProgress,
}) async {
  void check() {
    if (cancellation.isCancelled) throw const MediaTransferCancelled();
  }

  check();
  if (attachment.sizeBytes < 1 ||
      await source.length() != attachment.sizeBytes) {
    throw const FileSystemException('Incomplete temporary download');
  }
  final name = attachmentBasename(attachment.filename);
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  for (var attempt = 0; attempt < 100; attempt++) {
    check();
    final leaf = attempt == 0 ? name : '$stem ($attempt)$extension';
    final target = File(directory.path + Platform.pathSeparator + leaf);
    try {
      await target.create(exclusive: true);
    } on PathExistsException {
      continue;
    }
    var done = false;
    try {
      final output = await target.open(mode: FileMode.writeOnlyAppend);
      var written = 0;
      try {
        await for (final bytes in source.openRead()) {
          check();
          written += bytes.length;
          if (written > attachment.sizeBytes) {
            throw const FileSystemException('File changed');
          }
          await output.writeFrom(bytes);
          onProgress?.call(written / attachment.sizeBytes);
        }
        await output.flush();
      } finally {
        await output.close();
      }
      check();
      if (written != attachment.sizeBytes) {
        throw const FileSystemException('File changed');
      }
      done = true;
      return target;
    } finally {
      if (!done) {
        try {
          await target.delete();
        } on PathNotFoundException {
          // Already removed by the user.
        }
      }
    }
  }
  throw const FileSystemException('Too many files with the same name');
}

class SaveAttachmentButton extends ConsumerStatefulWidget {
  const SaveAttachmentButton({
    super.key,
    required this.attachment,
    this.source,
    this.gallery = false,
  });
  final Attachment attachment;
  final File? source;
  final bool gallery;

  @override
  ConsumerState<SaveAttachmentButton> createState() =>
      _SaveAttachmentButtonState();
}

class _SaveAttachmentButtonState extends ConsumerState<SaveAttachmentButton>
    with AutomaticKeepAliveClientMixin {
  MediaTransferCancellation? _transfer;
  double? _progress;
  bool _failed = false;
  @override
  bool get wantKeepAlive => _transfer != null;

  @override
  void dispose() {
    _transfer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(SaveAttachmentButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.fileId != widget.attachment.fileId ||
        oldWidget.source?.path != widget.source?.path) {
      _transfer?.cancel();
      _transfer = null;
      _failed = false;
      updateKeepAlive();
    }
  }

  // The download can be absent (gallery), or already complete by the time
  // we copy to the user's file. Hold the restart guard until flush, close
  // and removal of the temporary source. Do not double count downloads.
  Future<void> _save() => windowFiles.privateTransfer(_copy);

  Future<void> _copy() async {
    if (_transfer != null) return;
    final attachment = widget.attachment;
    final session = ref.read(sessionProvider);
    final connection = ref.read(connectionProvider);
    final generation = connection.socketGeneration;
    final transfer = _transfer = MediaTransferCancellation();
    final original = widget.source;
    bool current() =>
        mounted &&
        !transfer.isCancelled &&
        ref.read(sessionProvider) == session &&
        generation == connection.socketGeneration &&
        _transfer == transfer;
    setState(() {
      _progress = null;
      _failed = false;
    });
    updateKeepAlive();
    void report(double value) {
      if (!current()) {
        transfer.cancel();
        return;
      }
      if (_progress == null || value - _progress! >= .02 || value == 1) {
        setState(() => _progress = value);
      }
    }

    Directory? temporary;
    try {
      final folder = await pickAttachmentDirectory(
        'Выберите папку для сохранения',
      );
      if (folder == null || !current()) return;
      File source;
      if (original != null) {
        source = original;
      } else {
        temporary = await createMediaTemporaryDirectory();
        if (!current()) return;
        source = File.fromUri(temporary.uri.resolve('download.part'));
        await ref
            .read(fileApiProvider)
            .downloadTo(
              attachment,
              source,
              transfer,
              onProgress: (v) => report(v * .9),
            );
      }
      if (!current()) return;
      final saved = await saveNewAttachment(
        folder,
        attachment,
        source,
        transfer,
        onProgress: (v) => report(original == null ? .9 + v * .1 : v),
      );
      if (mounted && current()) {
        Toast.success(context, 'Сохранено · ${saved.uri.pathSegments.last}');
      }
    } on MediaTransferCancelled {
      // Deliberate cancellation also runs private-file cleanup.
    } catch (_) {
      if (mounted && current()) {
        setState(() => _failed = true);
        Toast.error(context, 'Файл не сохранён. Повторите загрузку.');
      }
    } finally {
      await removeMediaTemporaryDirectory(temporary);
      if (mounted && _transfer == transfer) {
        setState(() => _transfer = null);
        updateKeepAlive();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    ref.listen(sessionProvider, (_, _) => _transfer?.cancel());
    ref.listen(
      homeStateProvider.select((s) => s.scope?.key),
      (_, _) => _transfer?.cancel(),
    );
    final transfer = _transfer;
    final color = widget.gallery ? Colors.white : null;
    return IconButton(
      key: ValueKey('save.${widget.attachment.fileId}'),
      tooltip: transfer == null
          ? (_failed ? 'Повторить сохранение' : 'Сохранить файл')
          : 'Отменить загрузку',
      color: color,
      style: IconButton.styleFrom(
        minimumSize: Size.square(widget.gallery ? 42 : 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.all(6),
      ),
      onPressed: transfer != null
          ? transfer.cancel
          : widget.gallery && widget.source == null
          ? null
          : _save,
      icon: transfer == null
          ? Icon(
              _failed ? Icons.refresh_rounded : Icons.download_rounded,
              size: 22,
            )
          : Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    value: _progress,
                    color: color,
                    semanticsLabel: 'Загрузка файла',
                  ),
                ),
                const Icon(Icons.close_rounded, size: 16),
              ],
            ),
    ).labelOnly;
  }
}

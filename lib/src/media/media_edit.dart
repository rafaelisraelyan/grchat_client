import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../call/call_diagnostics.dart';
import '../chat/models.dart';
import 'media_capture.dart';
import 'media_edit_file.dart';
import 'media_edit_native.dart';
import 'video_thumbnail.dart';
import 'video_thumbnail_capture.dart';

class MediaEditRange {
  const MediaEditRange({required this.start, required this.end});

  const MediaEditRange.full(this.end) : start = Duration.zero;

  static const minimumDuration = Duration(milliseconds: 250);

  final Duration start;
  final Duration end;

  Duration get duration => end - start;

  bool isFull(Duration sourceDuration) =>
      start == Duration.zero && end == sourceDuration;

  bool isValidFor(Duration sourceDuration) =>
      start >= Duration.zero &&
      end <= sourceDuration &&
      duration > Duration.zero &&
      (isFull(sourceDuration) || duration >= minimumDuration);

  @override
  bool operator ==(Object other) =>
      other is MediaEditRange && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);
}

class MediaEditThumbnail {
  const MediaEditThumbnail({required this.position, required this.image});

  final Duration position;
  final VideoNoteThumbnail image;
}

class MediaEditExport {
  MediaEditExport({
    required this.file,
    required this.metadata,
    this._onDispose,
  });

  final File file;
  final MediaMessageMetadata metadata;
  final Future<void> Function()? _onDispose;
  Future<void>? _disposed;

  /// Call after upload (and before markSent) or when discarding the editor.
  Future<void> dispose() => _disposed ??= Future.sync(() => _onDispose?.call());
}

class MediaEditException implements Exception {
  const MediaEditException(this.message);

  final String message;

  @override
  String toString() => message;
}

final mediaEditorProvider = Provider<MediaEditor>((_) => const MediaEditor());

class MediaEditor {
  const MediaEditor();

  bool supports(MediaCaptureKind kind) => Platform.isWindows;

  Future<List<MediaEditThumbnail>> thumbnails(
    MediaCaptureDraft draft, {
    int count = 6,
  }) async {
    if (draft.kind != MediaCaptureKind.video || !supports(draft.kind)) {
      return const [];
    }
    final samples = count.clamp(2, 12);
    final length = draft.duration.inMilliseconds;
    final offsets = [
      for (var index = 0; index < samples; index++)
        Duration(milliseconds: (2 * index + 1) * length ~/ (2 * samples)),
    ];
    final lease = draft.retainFile();
    try {
      final source = await NativeMediaFile.open(
        lease.file,
        video: true,
        maxBytes: MediaMessageKind.video.maxBytes,
      );
      try {
        final frames = await extractVideoThumbnailTimeline(
          source.file,
          offsets,
        );
        return List.unmodifiable(
          frames.map(
            (frame) => MediaEditThumbnail(
              position: frame.position,
              image: frame.image,
            ),
          ),
        );
      } finally {
        await source.release();
      }
    } finally {
      lease.release();
    }
  }

  Future<MediaEditExport> prepare(
    MediaCaptureDraft draft,
    MediaEditRange range,
  ) async {
    if (!range.isValidFor(draft.duration)) {
      throw const MediaEditException('Выберите фрагмент не короче 0,25 с');
    }
    final lease = draft.retainFile();
    final video = draft.kind == MediaCaptureKind.video;
    if (range.isFull(draft.duration)) {
      try {
        return MediaEditExport(
          file: lease.file,
          metadata: video
              ? MediaMessageMetadata.video(
                  durationMs: draft.duration.inMilliseconds,
                  width: draft.width!,
                  height: draft.height!,
                  thumbnail: await draft.thumbnail,
                )
              : MediaMessageMetadata.voice(
                  durationMs: draft.duration.inMilliseconds,
                  waveform: draft.waveform,
                ),
          onDispose: () async => lease.release(),
        );
      } catch (_) {
        lease.release();
        rethrow;
      }
    }
    Directory? directory;
    try {
      if (!supports(draft.kind)) {
        throw const MediaEditException('Обрезка записи доступна на Windows');
      }
      final kind = video ? MediaMessageKind.video : MediaMessageKind.voice;
      final destination = directory = await createMediaTemporaryDirectory();
      final file = File.fromUri(
        destination.uri.resolve('clip.${kind.extension}'),
      );
      await file.create();
      final source = await NativeMediaFile.open(
        lease.file,
        video: video,
        maxBytes: kind.maxBytes,
      );
      final NativeMediaEdit result;
      try {
        result = await trimNativeMedia(
          source: source.file.path,
          destination: file.path,
          video: video,
          startMs: range.start.inMilliseconds,
          endMs: range.end.inMilliseconds,
          width: draft.width ?? 0,
          height: draft.height ?? 0,
          maxDurationMs: kind.maxDurationMs,
        );
      } finally {
        await source.release();
      }
      final size = await file.length();
      if (size <= 0 || size > kind.maxBytes) {
        throw const MediaEditException(
          'Размер обрезанной записи превышает допустимый',
        );
      }
      // Re-encoding can add up to a frame plus a short AAC encoder delay.
      if ((result.durationMs - range.duration.inMilliseconds).abs() > 150) {
        throw const MediaEditException(
          'Не удалось сохранить выбранную длительность',
        );
      }
      final metadata = video
          ? MediaMessageMetadata.video(
              durationMs: result.durationMs,
              width: result.width,
              height: result.height,
              thumbnail: await extractVideoThumbnail(file),
            )
          : MediaMessageMetadata.voice(
              durationMs: result.durationMs,
              waveform: result.waveform,
            );
      if (!metadata.valid) {
        throw const MediaEditException(
          'Не удалось проверить обрезанную запись',
        );
      }
      return MediaEditExport(
        file: file,
        metadata: metadata,
        onDispose: () => removeMediaTemporaryDirectory(destination),
      );
    } catch (error) {
      await removeMediaTemporaryDirectory(directory);
      if (error is MediaEditException) rethrow;
      dlog('media trim failed (${error.runtimeType})');
      throw const MediaEditException('Не удалось обрезать запись');
    } finally {
      lease.release();
    }
  }
}

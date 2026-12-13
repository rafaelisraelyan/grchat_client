import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../chat/models.dart';
import 'media_cache_provider.dart';
import 'media_disk_cache.dart';
import 'media_edit_file.dart';
import 'video_thumbnail_capture.dart';

typedef _LoadFrames = Future<List<Uint8List>> Function(
  bool Function() cancelled,
);
typedef VideoNotePreviewLoader = Future<List<Uint8List>> Function(
  Message,
  bool Function() cancelled,
);

const videoNoteFrameInterval = Duration(milliseconds: 100);

final videoNotePreviewLoaderProvider = Provider<VideoNotePreviewLoader>((ref) {
  return (message, cancelled) async {
    if (!Platform.isWindows || cancelled()) return const [];
    final session = ref.read(sessionProvider);
    final media = message.media;
    final attachment = message.mediaAttachment;
    final digest = media?.sha256;
    if (session == null ||
        media == null ||
        digest == null ||
        attachment == null) {
      return const [];
    }
    final account = mediaCacheAccount(
      session.userId,
      ref.read(connectionProvider),
    );
    final lease = await ref
        .read(mediaDiskCacheProvider)
        .acquireCached(
          accountId: account,
          attachmentId: attachment.fileId,
          sha256: digest,
          sizeBytes: attachment.sizeBytes,
          format: MediaCacheFormat.videoMp4,
        );
    if (lease == null) return const [];
    NativeMediaFile? source;
    try {
      if (cancelled()) return const [];
      source = await NativeMediaFile.open(
        lease.file,
        video: true,
        maxBytes: MediaMessageKind.video.maxBytes,
        cancelled: cancelled,
      );
      if (cancelled()) return const [];
      final positions = [
        for (var index = 0; index < 10; index++)
          if ((videoNoteFrameInterval * index).inMilliseconds <
              media.durationMs)
            videoNoteFrameInterval * index,
      ];
      final frames = await extractVideoThumbnailTimeline(
        source.file,
        positions,
      );
      if (cancelled() ||
          !ref.mounted ||
          account !=
              mediaCacheAccount(
                ref.read(sessionProvider)?.userId ?? '',
                ref.read(connectionProvider),
              )) {
        return const [];
      }
      return [for (final frame in frames) frame.image.jpeg];
    } finally {
      try {
        await source?.release();
      } finally {
        await lease.release();
      }
    }
  };
});

final videoNotePreviewPoolProvider = Provider<VideoNotePreviewPool>((ref) {
  final pool = VideoNotePreviewPool();
  ref.onDispose(pool.dispose);
  return pool;
});

typedef _PreviewRequest = ({
  _LoadFrames load,
  void Function(List<Uint8List>) display,
});

/// Each window can animate two visible notes with one transient frame reader.
/// A preview lease never opens a playback slot or initiates a media download.
class VideoNotePreviewPool {
  final _pending = <Object, _PreviewRequest>{};
  final _active = <Object>{};
  Object? _loading;
  bool _working = false;
  bool _disposed = false;

  void show(
    Object owner, {
    required Future<List<Uint8List>> Function(bool Function() cancelled) load,
    required void Function(List<Uint8List>) display,
  }) {
    if (_disposed) return;
    _pending[owner] = (load: load, display: display);
    unawaited(_drain());
  }

  void hide(Object owner) {
    _pending.remove(owner);
    _active.remove(owner);
    if (_loading == owner) _loading = null;
    unawaited(_drain());
  }

  void dispose() {
    _disposed = true;
    _loading = null;
    _active.clear();
    _pending.clear();
  }

  Future<void> _drain() async {
    if (_working || _disposed) return;
    _working = true;
    try {
      while (_active.length < 2 && _pending.isNotEmpty) {
        final next = _pending.entries.first;
        _pending.remove(next.key);
        _loading = next.key;
        List<Uint8List> frames;
        try {
          frames = await next.value.load(() => _loading != next.key);
        } catch (_) {
          // A deleted cache entry or unsupported source can still play on demand.
          frames = const [];
        }
        if (_loading != next.key || frames.length < 2) continue;
        _active.add(next.key);
        next.value.display(frames);
      }
    } finally {
      _loading = null;
      _working = false;
    }
  }
}

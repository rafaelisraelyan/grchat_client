import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../app/file_activity.dart';
import '../app/providers.dart';
import '../chat/file_api.dart';
import '../chat/home_state.dart';
import '../chat/models.dart';
import '../secure/secure_media_source.dart';
import 'media_cache_provider.dart';
import 'media_capture.dart';
import 'media_disk_cache.dart';
import 'media_edit_file.dart';

enum MediaPlaybackPhase { idle, loading, playing, paused, complete, failed }

class MediaPlaybackState {
  const MediaPlaybackState({
    this.id,
    this.channelId,
    this.kind,
    this.phase = MediaPlaybackPhase.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.rate = 1,
    this.videoController,
    this.muted = false,
    this.protectedSource = false,
  });

  final String? id;
  final String? channelId;
  final MediaMessageKind? kind;
  final MediaPlaybackPhase phase;
  final Duration position;
  final Duration duration;
  final double rate;
  final VideoPlayerController? videoController;
  final bool muted;
  final bool protectedSource;

  MediaPlaybackState withChanges({
    MediaPlaybackPhase? phase,
    Duration? position,
    double? rate,
    VideoPlayerController? videoController,
    bool? muted,
    Duration? actualDuration,
    bool clearVideo = false,
  }) => MediaPlaybackState(
    id: id,
    channelId: channelId,
    kind: kind,
    phase: phase ?? this.phase,
    position: position ?? this.position,
    duration: actualDuration ?? duration,
    rate: rate ?? this.rate,
    videoController: clearVideo
        ? null
        : videoController ?? this.videoController,
    muted: muted ?? this.muted,
    protectedSource: protectedSource,
  );
}

typedef PlaybackSource = ({String path, Future<void> Function()? release});
typedef _PreviewRange = ({Duration start, Duration end});

/// One media player for the window. Opening another item releases the
/// preceding decoder and releases its cached file lease.
class MediaPlayback extends Notifier<MediaPlaybackState> {
  static const rates = [0.75, 1.0, 1.25, 1.5, 2.0];

  var _generation = 0;
  var _disposed = false;
  var _rate = 1.0;
  var _queue = Future<void>.value();
  MediaTransferCancellation? _cancellation;
  _PlaybackDevice? _player;
  Future<void> Function()? _releaseSource;
  _PreviewRange? _previewRange;
  Timer? _previewTimer;
  int _previewSchedule = 0;

  @override
  MediaPlaybackState build() {
    ref.listen(sessionProvider.select((session) => session?.userId), (_, _) {
      _rate = 1;
      unawaited(stop());
    });
    ref.onDispose(() {
      _disposed = true;
      _generation++;
      _cancellation?.cancel();
      unawaited(_serialize(_release));
    });
    return const MediaPlaybackState();
  }

  Future<void> toggle(Message message) async {
    final metadata = message.media;
    final attachment = message.mediaAttachment;
    if (metadata == null || attachment == null) return;
    if (await _toggleCurrent(message.id)) return;
    if (_disposed) return;
    final session = ref.read(sessionProvider);
    final digest = metadata.sha256;
    if (session == null || digest == null) return;
    final account = mediaCacheAccount(
      session.userId,
      ref.read(connectionProvider),
    );
    final api = ref.read(fileApiProvider);
    final cache = ref.read(mediaDiskCacheProvider);
    await _start(
      id: message.id,
      channelId: message.channelId,
      kind: metadata.kind,
      durationMs: metadata.durationMs,
      load: (cancellation) async {
        final lease = await cache.acquire(
          accountId: account,
          attachmentId: attachment.fileId,
          sha256: digest,
          sizeBytes: attachment.sizeBytes,
          format: metadata.kind == MediaMessageKind.voice
              ? MediaCacheFormat.voiceM4a
              : MediaCacheFormat.videoMp4,
          download: (target) => api.downloadMedia(
            attachment,
            metadata,
            target,
            cancellation: cancellation,
          ),
        );
        if (cancellation.isCancelled ||
            !ref.mounted ||
            account !=
                mediaCacheAccount(
                  ref.read(sessionProvider)?.userId ?? '',
                  ref.read(connectionProvider),
                )) {
          await lease.release();
          throw const MediaTransferCancelled();
        }
        return (path: lease.file.path, release: lease.release);
      },
    );
  }

  Future<void> playPreview({
    required String id,
    required String path,
    required int durationMs,
    MediaMessageKind kind = MediaMessageKind.voice,
    MediaCaptureDraft? draft,
    Duration? startAt,
    Duration? endAt,
    Duration? position,
    bool autoPlay = true,
  }) async {
    final explicit =
        startAt != null || endAt != null || position != null || !autoPlay;
    if (!explicit && await _toggleCurrent(id)) return;
    final duration = Duration(milliseconds: durationMs);
    final range = explicit
        ? (start: startAt ?? Duration.zero, end: endAt ?? duration)
        : null;
    if (range != null &&
        (range.start < Duration.zero ||
            range.end > duration ||
            range.end <= range.start)) {
      throw ArgumentError('Invalid playback preview range');
    }
    var cursor = range == null
        ? Duration.zero
        : _bounded(position ?? range.start, range);
    if (autoPlay && range != null && cursor == range.end) cursor = range.start;

    if (range != null &&
        state.id == id &&
        _player != null &&
        state.phase != MediaPlaybackPhase.loading &&
        state.phase != MediaPlaybackPhase.failed) {
      await _command((player, before) async {
        _previewRange = range;
        if (before.phase == MediaPlaybackPhase.playing) await player.pause();
        await player.seek(cursor);
        if (autoPlay) await player.play();
        return (MediaPlaybackState current) => current.withChanges(
          phase: autoPlay
              ? MediaPlaybackPhase.playing
              : MediaPlaybackPhase.paused,
          position: cursor,
        );
      });
      return;
    }
    await _start(
      id: id,
      kind: kind,
      durationMs: durationMs,
      previewRange: range,
      position: cursor,
      autoPlay: autoPlay,
      load: (_) async {
        final lease = draft?.retainFile();
        return (
          path: lease?.file.path ?? path,
          release: lease == null ? null : () async => lease.release(),
        );
      },
    );
  }

  Future<bool> _toggleCurrent(String id) async {
    if (_disposed) return true;
    if (state.id != id) return false;
    switch (state.phase) {
      case MediaPlaybackPhase.loading:
        return true;
      case MediaPlaybackPhase.playing:
        await pause();
        return true;
      case MediaPlaybackPhase.paused:
      case MediaPlaybackPhase.complete:
        await _command((player, before) async {
          final restart = before.phase == MediaPlaybackPhase.complete;
          final initial = _previewRange?.start ?? Duration.zero;
          if (restart) {
            await player.seek(initial);
          }
          await player.play();
          return (MediaPlaybackState current) => current.withChanges(
            phase: MediaPlaybackPhase.playing,
            position: restart ? initial : null,
          );
        });
        return true;
      case MediaPlaybackPhase.idle:
      case MediaPlaybackPhase.failed:
        return false;
    }
  }

  Future<void> openAttachment(
    String id,
    String path,
    Future<void> Function() release,
  ) => _start(
    id: id,
    kind: MediaMessageKind.video,
    durationMs: 0,
    load: (_) async => (path: path, release: release),
    autoPlay: false,
    attachment: true,
  );
  Future<void> toggleAttachment(String id) async {
    await _toggleCurrent(id);
  }

  /// Resume only the source whose permission was just checked. A call or
  /// logout can arrive even while the decoder is rewinding a completed item.
  Future<void> resumeQueueAudio(String id, bool Function() permitted) =>
      _command((player, before) async {
        if (before.id != id || !permitted()) return null;
        final restart = before.phase == MediaPlaybackPhase.complete;
        if (!restart && before.phase != MediaPlaybackPhase.paused) return null;
        if (restart) await player.seek(Duration.zero);
        if (!permitted()) return null;
        await player.play();
        return (MediaPlaybackState current) => current.withChanges(
          phase: MediaPlaybackPhase.playing,
          position: restart ? Duration.zero : null,
        );
      });

  /// Queue audio uses the very same serialized decoder, cancellation
  /// and source lease as a note, a draft preview or the private viewer.
  Future<void> openQueueAudio({
    required String id,
    required String? channelId,
    required String mime,
    required String extension,
    required int Function() sizeBytes,
    required int durationMs,
    required Duration cursor,
    required double Function() volume,
    required double Function() rate,
    required Future<PlaybackSource> Function(MediaTransferCancellation) load,
  }) => _start(
    id: id,
    channelId: channelId,
    kind: MediaMessageKind.voice,
    durationMs: durationMs,
    load: load,
    position: cursor,
    audio: (
      mime: mime,
      extension: extension,
      sizeBytes: sizeBytes,
      volume: volume,
      rate: rate,
    ),
  );

  /// Owns the authenticated buffer until the decoder is released. Never pass
  /// private bytes to NativeMediaFile, a preview, or the ordinary disk cache.
  Future<void> openSecureAttachment(
    String id,
    Uint8List data, {
    required bool voice,
    bool Function()? permitted,
    Future<void>? revoked,
  }) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('Private playback unavailable');
    }
    final before = _generation;
    if (permitted?.call() == false) {
      data.fillRange(0, data.length, 0);
      throw const MediaTransferCancelled();
    }
    final stream = voice ? null : await SecureVideoSource.open(data);
    if (permitted != null &&
        (_disposed || before != _generation || !permitted())) {
      await stream?.close();
      data.fillRange(0, data.length, 0);
      throw const MediaTransferCancelled();
    }
    if (revoked != null && stream != null) {
      // Stop serving ranges immediately even if decoder disposal is queued.
      unawaited(revoked.then((_) => stream.close()));
    }
    await _start(
      id: id,
      kind: voice ? MediaMessageKind.voice : MediaMessageKind.video,
      durationMs: 0,
      attachment: true,
      autoPlay: false,
      privateAudio: voice ? data : null,
      privateVideo: stream?.uri,
      load: (_) async => (
        path: '',
        release: () async {
          if (stream != null) await stream.close();
          data.fillRange(0, data.length, 0);
        },
      ),
    );
  }

  Future<void> setAttachmentVolume(String id, double volume) =>
      _command((player, before) async {
        if (before.id != id) return null;
        if (player is _VideoPlayback) {
          await player.controller.setVolume(volume.clamp(0, 1));
        } else if (player is _VoicePlayback) {
          await player.audio.setVolume(volume.clamp(0, 1));
        }
        return (MediaPlaybackState now) => now.withChanges(muted: volume == 0);
      });
  Future<void> _start({
    bool attachment = false,
    Uint8List? privateAudio,
    Uri? privateVideo,
    required String id,
    String? channelId,
    required MediaMessageKind kind,
    required int durationMs,
    required Future<PlaybackSource> Function(MediaTransferCancellation) load,
    ({
      String mime,
      String extension,
      int Function() sizeBytes,
      double Function() volume,
      double Function() rate,
    })?
    audio,
    _PreviewRange? previewRange,
    Duration position = Duration.zero,
    bool autoPlay = true,
  }) => windowFiles.privateTransfer(() async {
    // Includes preparation of local short-path copies, even with no download.
    if (_disposed) {
      if (attachment) {
        await (await load(MediaTransferCancellation())).release?.call();
      }
      return;
    }
    final generation = ++_generation;
    _cancellation?.cancel();
    final cancellation = _cancellation = MediaTransferCancellation();
    state = MediaPlaybackState(
      id: id,
      channelId: channelId,
      kind: kind,
      phase: MediaPlaybackPhase.loading,
      duration: Duration(milliseconds: durationMs),
      position: position,
      rate: audio?.rate() ?? (kind == MediaMessageKind.voice ? _rate : 1),
      muted: audio?.volume() == 0,
      protectedSource: privateAudio != null || privateVideo != null,
    );
    try {
      await _serialize(_release);
      if (!_isCurrent(generation) && !attachment) return;
      final source = await load(cancellation);
      NativeMediaFile? native;
      try {
        if (!_isCurrent(generation)) throw const MediaTransferCancelled();
        if (privateAudio == null && privateVideo == null) {
          native = await NativeMediaFile.open(
            File(source.path),
            video: kind == MediaMessageKind.video,
            maxBytes: audio?.sizeBytes() ?? kind.maxBytes,
            audioExtension: audio?.extension,
            cancelled: () => cancellation.isCancelled,
          );
        }
      } catch (_) {
        await source.release?.call();
        rethrow;
      }
      Future<void> releaseSource() async {
        try {
          await native?.release();
        } finally {
          await source.release?.call();
        }
      }

      await _serialize(() async {
        if (!_isCurrent(generation)) {
          await releaseSource();
          return;
        }
        _releaseSource = releaseSource;
        _previewRange = previewRange;
        final player = _player = switch (kind) {
          MediaMessageKind.voice => _VoicePlayback(
            ref.read(mediaAudioPlayerFactoryProvider)(),
            privateAudio == null
                ? DeviceFileSource(
                    native!.file.path,
                    mimeType: audio?.mime ?? 'audio/mp4',
                  )
                : BytesSource(privateAudio),
          ),
          MediaMessageKind.video => _VideoPlayback(
            privateVideo == null
                ? ref.read(mediaVideoPlayerFactoryProvider)(native!.file)
                : VideoPlayerController.networkUrl(privateVideo),
          ),
        };
        await player.initialize();
        if (!_isCurrent(generation)) return;
        if (previewRange != null) await player.seek(position);
        player.observe(
          position: (position) {
            if (_isCurrent(generation) &&
                state.phase == MediaPlaybackPhase.playing) {
              final clamped = _clampPosition(position);
              if (clamped != state.position) {
                state = state.withChanges(position: clamped);
                _schedulePreviewEnd(generation);
              }
            }
          },
          complete: () {
            if (_isCurrent(generation) &&
                state.phase != MediaPlaybackPhase.complete) {
              _previewTimer?.cancel();
              state = state.withChanges(
                phase: MediaPlaybackPhase.complete,
                position: _previewRange?.end ?? state.duration,
              );
            }
          },
          error: () => unawaited(_fail(generation)),
        );
        if (player is _VideoPlayback) {
          state = state.withChanges(
            videoController: player.controller,
            actualDuration: attachment
                ? player.controller.value.duration
                : null,
          );
        } else if (player is _VoicePlayback) {
          if (privateAudio != null || (audio != null && durationMs == 0)) {
            final duration = await player.audio.getDuration();
            if (!_isCurrent(generation)) return;
            state = state.withChanges(actualDuration: duration);
          }
          if (audio != null) {
            if (position > Duration.zero && position < state.duration) {
              await player.seek(position);
              if (!_isCurrent(generation)) return;
            }
            // A transfer can span a mute/volume change. Apply the latest
            // setting before resume, even if a platform command was pending.
            while (_isCurrent(generation)) {
              final volume = audio.volume();
              await player.audio.setVolume(volume.clamp(0, 1));
              if (!_isCurrent(generation)) return;
              if (volume != audio.volume()) continue;
              final rate = audio.rate();
              state = state.withChanges(
                rate: rates.contains(rate) ? rate : 1,
                muted: volume == 0,
              );
              break;
            }
          }
        }
        if (!_isCurrent(generation)) return;
        if (autoPlay) await player.play();
        if (!_isCurrent(generation)) return;
        if (player is _VoicePlayback && state.rate != 1) {
          await player.audio.setPlaybackRate(state.rate);
        }
        if (_isCurrent(generation) &&
            state.phase == MediaPlaybackPhase.loading) {
          state = state.withChanges(
            phase: autoPlay
                ? MediaPlaybackPhase.playing
                : MediaPlaybackPhase.paused,
          );
          _schedulePreviewEnd(generation);
        }
      });
    } catch (_) {
      await _fail(generation);
    }
  });

  Future<void> pause() async {
    if (_disposed) return;
    if (state.phase == MediaPlaybackPhase.loading) {
      await stop();
      return;
    }
    if (state.phase != MediaPlaybackPhase.playing) return;
    await _command((player, _) async {
      await player.pause();
      return (MediaPlaybackState current) =>
          current.withChanges(phase: MediaPlaybackPhase.paused);
    });
  }

  Future<void> seek(String id, Duration position) async {
    if (_disposed || state.id != id) return;
    await _command((player, before) async {
      if (before.id != id) return null;
      final target = _clampPosition(position);
      await player.seek(target);
      return (MediaPlaybackState current) => current.withChanges(
        position: target,
        phase: current.phase == MediaPlaybackPhase.complete
            ? MediaPlaybackPhase.paused
            : null,
      );
    });
  }

  Duration _clampPosition(Duration position) => _bounded(
    position,
    _previewRange ?? (start: Duration.zero, end: state.duration),
  );

  static Duration _bounded(Duration position, _PreviewRange range) => Duration(
    microseconds: position.inMicroseconds.clamp(
      range.start.inMicroseconds,
      range.end.inMicroseconds,
    ),
  );

  void _schedulePreviewEnd(int generation) {
    _previewTimer?.cancel();
    final schedule = ++_previewSchedule;
    final range = _previewRange;
    if (range == null || state.phase != MediaPlaybackPhase.playing) return;
    final remaining = (range.end - state.position).inMicroseconds / state.rate;
    _previewTimer = Timer(Duration(microseconds: remaining.ceil()), () {
      if (!_isCurrent(generation) || schedule != _previewSchedule) return;
      unawaited(
        _command((player, before) async {
          if (schedule != _previewSchedule ||
              before.phase != MediaPlaybackPhase.playing) {
            return null;
          }
          await player.pause();
          return (MediaPlaybackState current) => current.withChanges(
            phase: MediaPlaybackPhase.complete,
            position: range.end,
          );
        }),
      );
    });
  }

  Future<void> speed(String id, double rate) async {
    if (_disposed || state.id != id || !rates.contains(rate)) return;
    await _command((player, before) async {
      if (before.id != id || player is! _VoicePlayback) return null;
      await player.audio.setPlaybackRate(rate);
      return (MediaPlaybackState current) {
        _rate = rate;
        return current.withChanges(rate: rate);
      };
    });
  }

  Future<void> toggleMute(String id) async {
    if (_disposed || state.id != id) return;
    await _command((player, before) async {
      if (before.id != id || player is! _VideoPlayback) return null;
      final mute = !before.muted;
      await player.controller.setVolume(mute ? 0 : 1);
      return (MediaPlaybackState current) => current.withChanges(muted: mute);
    });
  }

  Future<void> pauseMessage(String id) async {
    if (!_disposed && state.id == id) await pause();
  }

  Future<void> stopMessage(String id) async {
    if (!_disposed && state.id == id) await stop();
  }

  Future<void> stop() async {
    if (_disposed) return;
    _generation++;
    _cancellation?.cancel();
    _cancellation = null;
    _previewTimer?.cancel();
    state = const MediaPlaybackState();
    await _serialize(_release);
  }

  Future<void> _command(
    Future<MediaPlaybackState Function(MediaPlaybackState)?> Function(
      _PlaybackDevice,
      MediaPlaybackState,
    )
    action,
  ) async {
    final generation = _generation;
    try {
      await _serialize(() async {
        final player = _player;
        if (_isCurrent(generation) &&
            player != null &&
            state.phase != MediaPlaybackPhase.loading) {
          final update = await action(player, state);
          if (update != null && _isCurrent(generation)) {
            state = update(state);
            _schedulePreviewEnd(generation);
          }
        }
      });
    } catch (_) {
      await _fail(generation);
    }
  }

  bool _isCurrent(int generation) => !_disposed && _generation == generation;

  Future<void> _fail(int generation) => _serialize(() async {
    if (!_isCurrent(generation)) return;
    state = state.withChanges(
      phase: MediaPlaybackPhase.failed,
      clearVideo: true,
    );
    await _release();
  });

  Future<void> _serialize(Future<void> Function() action) {
    final next = _queue.then((_) => action());
    _queue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _release() async {
    final player = _player;
    final releaseSource = _releaseSource;
    _player = null;
    _releaseSource = null;
    _previewRange = null;
    _previewTimer?.cancel();
    try {
      await player?.dispose();
    } catch (_) {
      // An unavailable platform player can fail before allocating a decoder.
    } finally {
      await releaseSource?.call();
    }
  }
}

abstract interface class _PlaybackDevice {
  Future<void> initialize();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> dispose();

  void observe({
    required void Function(Duration) position,
    required void Function() complete,
    required void Function() error,
  });
}

class _VoicePlayback implements _PlaybackDevice {
  _VoicePlayback(this.audio, this.source);

  final AudioPlayer audio;
  final Source source;
  StreamSubscription<Duration>? _position;
  StreamSubscription<void>? _completed;

  @override
  Future<void> initialize() async {
    await audio.setReleaseMode(ReleaseMode.stop);
    await audio.setSource(source);
  }

  @override
  Future<void> play() => audio.resume();

  @override
  Future<void> pause() => audio.pause();

  @override
  Future<void> seek(Duration position) => audio.seek(position);

  @override
  void observe({
    required void Function(Duration) position,
    required void Function() complete,
    required void Function() error,
  }) {
    _position = audio.onPositionChanged.listen(
      position,
      onError: (Object _) => error(),
    );
    _completed = audio.onPlayerComplete.listen(
      (_) => complete(),
      onError: (Object _) => error(),
    );
  }

  @override
  Future<void> dispose() async {
    await _position?.cancel();
    await _completed?.cancel();
    await audio.dispose();
  }
}

class _VideoPlayback implements _PlaybackDevice {
  _VideoPlayback(this.controller);

  final VideoPlayerController controller;
  void Function()? _listener;
  bool _ready = false;

  @override
  Future<void> initialize() async {
    await controller.initialize().timeout(const Duration(seconds: 15));
    if (!controller.value.isInitialized || controller.value.size.isEmpty) {
      throw StateError('Video note could not be opened');
    }
    _ready = true;
  }

  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> seek(Duration position) => controller.seekTo(position);

  @override
  void observe({
    required void Function(Duration) position,
    required void Function() complete,
    required void Function() error,
  }) {
    void listener() {
      final value = controller.value;
      if (value.hasError) {
        error();
      } else if (value.isCompleted) {
        complete();
      } else {
        position(value.position);
      }
    }

    _listener = listener;
    controller.addListener(listener);
  }

  @override
  Future<void> dispose() async {
    if (_listener case final listener?) controller.removeListener(listener);
    if (!_ready) {
      // Some platforms fail before video_player completes creation. Such a
      // controller never started playing and must not keep the slot blocked.
      await controller.dispose().timeout(const Duration(seconds: 2));
      return;
    }
    try {
      await controller.pause();
    } finally {
      await controller.dispose();
    }
  }
}

final mediaAudioPlayerFactoryProvider = Provider<AudioPlayer Function()>((_) {
  return () {
    final player = AudioPlayer();
    player.positionUpdater = TimerPositionUpdater(
      getPosition: player.getCurrentPosition,
      interval: const Duration(milliseconds: 200),
    );
    return player;
  };
});

final mediaVideoPlayerFactoryProvider =
    Provider<VideoPlayerController Function(File)>(
      (_) => VideoPlayerController.file,
    );

final mediaPlaybackProvider =
    NotifierProvider<MediaPlayback, MediaPlaybackState>(MediaPlayback.new);

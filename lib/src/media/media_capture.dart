import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../call/call_diagnostics.dart';
import '../call/media_session.dart';
import 'media_capture_backend.dart';
import 'media_capture_video.dart';
import 'media_capture_waveform.dart';
import 'media_edit_file.dart';
import 'video_thumbnail.dart';
import 'video_thumbnail_capture.dart';

export 'media_capture_video.dart'
    show MediaCaptureCamera, MediaCaptureVideoPreview;

enum MediaCaptureKind { voice, video }

enum MediaCapturePhase {
  idle,
  preparing,
  recording,
  paused,
  finishing,
  preview,
  failed,
}

class MediaCaptureDraft {
  MediaCaptureDraft._({
    required this.kind,
    required this.file,
    required this.duration,
    required this.waveform,
    required this.byteLength,
    this.width,
    this.height,
    this.thumbnail,
  });

  final MediaCaptureKind kind;
  final File file;
  final Duration duration;
  final List<int> waveform;
  final int byteLength;
  final int? width;
  final int? height;
  final Future<VideoNoteThumbnail?>? thumbnail;
  final _readers = <Completer<void>>{};
  var _closing = false;
  Future<void> Function()? _onClosing;

  /// Registers cancellation and cleanup for an operation owned by this draft.
  void onClosing(Future<void> Function() cleanup) {
    if (_closing || _onClosing != null) {
      throw StateError('The recording is already being closed or sent');
    }
    _onClosing = cleanup;
  }

  MediaCaptureFileLease retainFile() {
    if (_closing) throw StateError('The recording has been closed');
    final reader = Completer<void>();
    _readers.add(reader);
    return MediaCaptureFileLease._(file, () {
      if (_readers.remove(reader)) reader.complete();
    });
  }

  Future<void> _closeReaders() async {
    _closing = true;
    try {
      await _onClosing?.call();
    } finally {
      await Future.wait(_readers.map((reader) => reader.future));
    }
  }
}

class MediaCaptureFileLease {
  MediaCaptureFileLease._(this.file, this.release);

  final File file;
  final void Function() release;
}

class MediaCaptureState {
  const MediaCaptureState._(
    this.phase, {
    this.kind,
    this.scopeKey,
    this.elapsed = Duration.zero,
    this.sampleClock,
    this.waveform = const [],
    this.liveWaveform = const [],
    this.draft,
    this.videoPreview,
    this.error,
    this.canRestorePrevious = false,
  });

  final MediaCapturePhase phase;
  final MediaCaptureKind? kind;
  final String? scopeKey;
  final Duration elapsed;

  /// Reads the active take's monotonic clock without publishing new state.
  final Duration Function()? sampleClock;
  final List<int> waveform;
  final List<({Duration at, int peak})> liveWaveform;
  final MediaCaptureDraft? draft;
  final MediaCaptureVideoPreview? videoPreview;
  final String? error;
  final bool canRestorePrevious;
}

final mediaCaptureBackendFactoryProvider =
    Provider<MediaCaptureBackend Function()>((_) => VoiceCaptureBackend.new);

final mediaVideoCaptureBackendFactoryProvider =
    Provider<MediaVideoCaptureBackend Function(String?)>(
      (_) =>
          (cameraId) => WindowsVideoCaptureBackend(cameraId: cameraId),
    );

final mediaVideoCaptureDurationLimitProvider = Provider<Duration>(
  (_) => MediaCaptureController.videoMaxDuration,
);

final mediaCaptureTempDirectoryProvider =
    Provider<Future<Directory> Function()>((_) => getTemporaryDirectory);

final mediaVideoThumbnailExtractorProvider = Provider<VideoThumbnailExtractor>(
  (_) => extractVideoThumbnail,
);

final mediaCaptureProvider =
    NotifierProvider<MediaCaptureController, MediaCaptureState>(
      MediaCaptureController.new,
    );

class MediaCaptureController extends Notifier<MediaCaptureState> {
  static const voiceMaxDuration = Duration(minutes: 5);
  static const voiceMaxBytes = 12 * 1024 * 1024;
  static const videoMaxDuration = Duration(seconds: 60);
  static const videoMaxBytes = 24 * 1024 * 1024;
  static const _amplitudeInterval = Duration(milliseconds: 100);
  static const _videoStatusInterval = Duration(milliseconds: 250);
  static const _videoStopLead = Duration(milliseconds: 250);
  Future<void> _operations = Future.value();
  _CaptureTake? _take;
  MediaCaptureDraft? _draft;
  MediaCaptureDraft? _previousDraft;
  bool _disposed = false;

  @override
  MediaCaptureState build() {
    ref.onDispose(() {
      _disposed = true;
      unawaited(cancel());
    });
    return const MediaCaptureState._(MediaCapturePhase.idle);
  }

  Future<void> startVoice(String scopeKey, {bool retake = false}) => _start(
    scopeKey,
    MediaCaptureKind.voice,
    ref.read(mediaCaptureBackendFactoryProvider),
    retake: retake,
  );

  Future<List<MediaCaptureCamera>> videoCameras() =>
      ref.read(mediaVideoCaptureBackendFactoryProvider)(null).cameras();

  Future<void> startVideo(
    String scopeKey, {
    String? cameraId,
    bool retake = false,
  }) => _start(
    scopeKey,
    MediaCaptureKind.video,
    () => ref.read(mediaVideoCaptureBackendFactoryProvider)(cameraId),
    retake: retake,
  );

  Future<void> _start(
    String scopeKey,
    MediaCaptureKind kind,
    MediaCaptureBackend Function() createBackend, {
    required bool retake,
  }) {
    if (_disposed || _take != null) return Future.value();
    if (_draft != null &&
        (!retake || state.scopeKey != scopeKey || _draft!.kind != kind)) {
      return Future.value();
    }
    final MediaCaptureBackend backend;
    try {
      backend = createBackend();
    } catch (error) {
      _showFailure(scopeKey, kind, _captureError(kind, error));
      return Future.value();
    }
    if (!backend.supported) {
      _showFailure(
        scopeKey,
        kind,
        kind == MediaCaptureKind.video
            ? 'Запись видеосообщений доступна на Windows'
            : 'Запись голоса доступна на Windows и macOS',
      );
      return Future.value();
    }
    final lease = ref
        .read(mediaCoordinatorProvider.notifier)
        .reserveRecording(finish: _finishForCall);
    if (lease == null) {
      _showFailure(
        scopeKey,
        kind,
        'Завершите звонок, чтобы записать сообщение',
      );
      return Future.value();
    }
    final tempDirectory = ref.read(mediaCaptureTempDirectoryProvider);
    final maximumDuration = kind == MediaCaptureKind.video
        ? ref.read(mediaVideoCaptureDurationLimitProvider)
        : voiceMaxDuration;
    final take = _CaptureTake(scopeKey, backend, lease, kind, maximumDuration);
    _take = take;
    _showTake(take, MediaCapturePhase.preparing);
    return _enqueue(() async {
      try {
        // Keep only the selected preview and the new take.
        final previous = _previousDraft;
        if (previous != null) {
          _previousDraft = null;
          await _removeDraft(previous);
        }
        if (!_current(take)) return;
        final folder = await createMediaTemporaryDirectory(
          preferredRoot: await tempDirectory(),
        );
        final target = File.fromUri(
          folder.uri.resolve(
            kind == MediaCaptureKind.video ? 'v.mp4' : 'a.m4a',
          ),
        );
        take.target = target;
        if (take.cancelled) return;
        take.interruptions = backend.interruptions.listen(
          (path) => unawaited(_enqueue(() => _interrupted(take, path))),
          onError: (Object _) => unawaited(
            _enqueue(
              () => _fail(
                take,
                const MediaCaptureException(
                  'Потерян доступ к устройству записи',
                ),
              ),
            ),
          ),
        );
        take.pauses = backend.paused.listen(
          (_) => unawaited(
            _enqueue(() async {
              // User pauses publish their state before this runs. A delayed
              // notification can arrive after resume, so check the backend, too.
              if (!_current(take) ||
                  state.phase != MediaCapturePhase.recording) {
                return;
              }
              try {
                if (await backend.isPaused()) {
                  await _stopTake(take, interrupted: true);
                }
              } catch (error) {
                await _fail(take, error);
              }
            }),
          ),
          onError: (Object error) =>
              unawaited(_enqueue(() => _fail(take, error))),
        );
        await backend.start(target);
        if (take.cancelled) return;
        take.clock.start();
        _showTake(take, MediaCapturePhase.recording);
        _scheduleLimit(take);
        if (kind == MediaCaptureKind.video) {
          take.statusTimer = Timer.periodic(_videoStatusInterval, (_) {
            if (!_current(take) || !take.clock.isRunning) return;
            _showTake(take, MediaCapturePhase.recording);
          });
          dlog('video capture started: microphone=platform-first');
        } else {
          _observeWaveform(take);
          dlog('voice capture started: microphone=system-default');
        }
      } catch (error) {
        await _fail(take, error);
      }
    });
  }

  void _observeWaveform(_CaptureTake take) {
    take.levels = take.backend.amplitude(_amplitudeInterval).listen(
      (dbfs) {
        if (!_current(take) || state.phase != MediaCapturePhase.recording) {
          return;
        }
        take.peaks.addDbfs(dbfs);
        final live = take.livePeaks;
        if (live.length == CaptureWaveform.maxPeaks) live.removeAt(0);
        live.add((
          at: take.clock.elapsed,
          peak: CaptureWaveform.peakFromDbfs(dbfs),
        ));
        _showTake(take, MediaCapturePhase.recording);
      },
      onError: (Object _) => unawaited(
        _enqueue(
          () => _fail(
            take,
            const MediaCaptureException('Потерян доступ к сигналу микрофона'),
          ),
        ),
      ),
    );
  }

  Future<void> pause() {
    final take = _take;
    if (take == null ||
        (take.kind == MediaCaptureKind.video &&
            take.videoBackend?.preview?.canPause != true)) {
      return Future.value();
    }
    return _enqueue(() async {
      if (!_current(take) || state.phase != MediaCapturePhase.recording) return;
      try {
        await take.backend.pause();
        take.clock.stop();
        take.limit?.cancel();
        _showTake(take, MediaCapturePhase.paused);
      } catch (error) {
        await _fail(take, error);
      }
    });
  }

  Future<void> resume() {
    final take = _take;
    if (take == null ||
        (take.kind == MediaCaptureKind.video &&
            take.videoBackend?.preview?.canPause != true)) {
      return Future.value();
    }
    return _enqueue(() async {
      if (!_current(take) || state.phase != MediaCapturePhase.paused) return;
      try {
        await take.backend.resume();
        if (!_current(take)) return;
        take.clock.start();
        _showTake(take, MediaCapturePhase.recording);
        _scheduleLimit(take);
      } catch (error) {
        await _fail(take, error);
      }
    });
  }

  Future<void> stop() {
    final take = _take;
    if (take == null) return Future.value();
    return _enqueue(() => _stopTake(take));
  }

  /// Releases the recorder while keeping a usable preview for this chat.
  Future<void> finishWhenLeaving() {
    if (_disposed || _take == null) return Future.value();
    return switch (state.phase) {
      MediaCapturePhase.preparing ||
      MediaCapturePhase.failed => cancelRecording(),
      MediaCapturePhase.recording ||
      MediaCapturePhase.paused => _draft == null ? stop() : cancelRecording(),
      _ => Future.value(),
    };
  }

  Future<void> _stopTake(_CaptureTake take, {bool interrupted = false}) async {
    if (!_current(take) ||
        (state.phase != MediaCapturePhase.recording &&
            state.phase != MediaCapturePhase.paused)) {
      return;
    }
    take.clock.stop();
    take.limit?.cancel();
    take.statusTimer?.cancel();
    _showTake(take, MediaCapturePhase.finishing);
    try {
      final path = await take.backend.stop();
      await _finish(take, path, interrupted: interrupted);
    } catch (error) {
      await _fail(take, error);
    }
  }

  /// Stops the new take and returns to a retained preview, if any.
  Future<void> cancelRecording() => _cancel(preserveDraft: true);

  /// Discards the entire recording session, including retained previews.
  Future<void> cancel() => _cancel(preserveDraft: false);

  Future<void> _cancel({required bool preserveDraft}) {
    final take = _take;
    if (take?.kind == MediaCaptureKind.video) {
      _showTake(take!, MediaCapturePhase.finishing);
      take.videoBackend?.requestCancellation();
    }
    take?.cancelled = true;
    return _enqueue(() async {
      if (take != null && identical(_take, take)) {
        if (!await _release(take)) {
          if (_disposed) await _discardPreviews();
          return;
        }
        await _remove(take.target);
        _take = null;
      }
      if (_take != null) return;
      if (!preserveDraft) await _discardPreviews();
      if (_disposed) return;
      final draft = _draft;
      if (draft != null) {
        _showPreview(take?.scopeKey ?? state.scopeKey!, draft);
      } else {
        state = const MediaCaptureState._(MediaCapturePhase.idle);
      }
    });
  }

  Future<void> restorePrevious(MediaCaptureDraft draft) => _enqueue(() async {
    if (_disposed || _take != null || !identical(_draft, draft)) return;
    final previous = _previousDraft;
    if (previous == null) return;
    final scopeKey = state.scopeKey!;
    await _removeDraft(draft);
    _draft = previous;
    _previousDraft = null;
    if (!_disposed) _showPreview(scopeKey, previous);
  });

  Future<void> markSent(MediaCaptureDraft draft) => _enqueue(() async {
    if (_take != null || !identical(_draft, draft)) return;
    await _discardPreviews();
    if (!_disposed) state = const MediaCaptureState._(MediaCapturePhase.idle);
  });

  Future<void> _discardPreviews() async {
    final draft = _draft;
    final previous = _previousDraft;
    if (draft != null) await _removeDraft(draft);
    if (previous != null) await _removeDraft(previous);
    _draft = null;
    _previousDraft = null;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final result = _operations.then((_) => action());
    _operations = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  bool _current(_CaptureTake take) =>
      !_disposed && !take.cancelled && identical(_take, take);

  void _scheduleLimit(_CaptureTake take) {
    var window = take.maximumDuration - take.clock.elapsed;
    if (take.kind == MediaCaptureKind.video && window > _videoStopLead) {
      // Finalizing a native capture takes time. Verify the actual file limit
      // after stop, rather than reporting the UI timer as its duration.
      window -= _videoStopLead;
    }
    take.limit = Timer(window, () {
      if (_current(take)) unawaited(stop());
    });
  }

  Future<bool> _finishForCall() async {
    if (_take == null) return true;
    await stop();
    return !_disposed && _take == null && _draft != null;
  }

  Future<void> _interrupted(_CaptureTake take, String? path) async {
    if (!_current(take)) return;
    take.clock.stop();
    take.limit?.cancel();
    _showTake(take, MediaCapturePhase.finishing);
    await _finish(take, path, interrupted: true);
  }

  Future<void> _finish(
    _CaptureTake take,
    String? path, {
    bool interrupted = false,
  }) async {
    final target = take.target;
    try {
      if (!await _release(take, stopped: true)) return;
      if (!_current(take)) return;
      if (path == null ||
          target == null ||
          File(path).absolute.path != target.absolute.path) {
        throw MediaCaptureException(
          interrupted
              ? 'Запись прервалась и не сохранилась'
              : 'Не удалось сохранить запись',
        );
      }
      final length = await target.length();
      final videoBackend = take.videoBackend;
      final maximumBytes = videoBackend == null ? voiceMaxBytes : videoMaxBytes;
      if (length == 0) {
        throw const MediaCaptureException('Запись слишком короткая');
      }
      if (length > maximumBytes) {
        throw MediaCaptureException(
          'Размер записи превышает ${maximumBytes ~/ (1024 * 1024)} МиБ',
        );
      }
      final video = await videoBackend?.inspect(target);
      final milliseconds = take.clock.elapsedMilliseconds.clamp(
        0,
        take.maximumDuration.inMilliseconds,
      );
      final duration = video?.duration ?? Duration(milliseconds: milliseconds);
      if (duration.inMilliseconds <= 0) {
        throw const MediaCaptureException('Запись слишком короткая');
      }
      if (duration > take.maximumDuration) {
        throw MediaCaptureException(
          'Длительность записи превышает ${take.maximumDuration.inSeconds} с',
        );
      }
      if (!_current(take)) return;
      final peaks = video == null ? take.peaks.snapshot() : const <int>[];
      final draft = MediaCaptureDraft._(
        kind: take.kind,
        file: target,
        duration: duration,
        waveform: video == null && peaks.isEmpty ? const [0] : peaks,
        byteLength: length,
        width: video?.width,
        height: video?.height,
        thumbnail: video == null ? null : _thumbnail(target),
      );
      _take = null;
      _previousDraft = _draft;
      _draft = draft;
      if (video != null) {
        dlog(
          'video capture finalized: ${video.width}x${video.height}, '
          'duration=${duration.inMilliseconds} ms, bytes=$length',
        );
      }
      _showPreview(
        take.scopeKey,
        draft,
        error: interrupted ? 'Запись прервалась. Часть записи сохранена' : null,
      );
    } catch (error) {
      await _fail(take, error);
    }
  }

  Future<void> _fail(_CaptureTake take, Object error) async {
    if (!identical(_take, take) || !await _release(take)) return;
    await _remove(take.target);
    _take = null;
    if (!_disposed && !take.cancelled) {
      dlog('${take.kind.name} capture failed: ${error.runtimeType}');
      _showFailure(take.scopeKey, take.kind, _captureError(take.kind, error));
    }
  }

  String _captureError(MediaCaptureKind kind, Object error) {
    if (error is MediaCaptureException) return error.message;
    return kind == MediaCaptureKind.video
        ? 'Не удалось записать видео. Проверьте камеру и микрофон'
        : 'Не удалось записать сообщение. Проверьте микрофон';
  }

  Future<bool> _release(_CaptureTake take, {bool stopped = false}) async {
    if (take.released) return true;
    take.clock.stop();
    take.limit?.cancel();
    take.statusTimer?.cancel();
    try {
      await Future.wait([
        if (take.levels != null) take.levels!.cancel(),
        if (take.pauses != null) take.pauses!.cancel(),
        if (take.interruptions != null) take.interruptions!.cancel(),
      ]);
    } catch (_) {
      dlog('${take.kind.name} capture subscriptions cleanup failed');
    }
    // Unlike the audio backend, a stopped video still owns its camera
    // preview until native dispose succeeds.
    var released = stopped && take.kind == MediaCaptureKind.voice;
    if (!stopped) {
      try {
        await take.backend.cancel();
        released = true;
      } catch (_) {
        dlog('${take.kind.name} capture cancel failed');
      }
    }
    try {
      await take.backend.dispose();
      released = true;
    } catch (_) {
      dlog('${take.kind.name} capture dispose failed');
    }
    if (released) {
      take.released = true;
      take.lease.release();
      dlog('${take.kind.name} capture released');
    } else if (!_disposed) {
      _showFailure(
        take.scopeKey,
        take.kind,
        'Не удалось освободить устройство. Повторите отмену записи',
      );
    }
    return released;
  }

  Future<VideoNoteThumbnail?> _thumbnail(File file) async {
    try {
      return await ref.read(mediaVideoThumbnailExtractorProvider)(file);
    } catch (error) {
      dlog('video thumbnail unavailable (${error.runtimeType})');
      return null;
    }
  }

  Future<void> _removeDraft(MediaCaptureDraft draft) async {
    try {
      await draft._closeReaders();
    } catch (_) {
      dlog('capture draft reader cleanup failed');
    }
    // The Windows reader can still have the MP4 open when a draft is closed.
    await draft.thumbnail;
    await _remove(draft.file);
  }

  Future<void> _remove(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      dlog('capture temporary file cleanup failed');
    }
  }

  void _showTake(_CaptureTake take, MediaCapturePhase phase) {
    if (!_current(take)) return;
    state = MediaCaptureState._(
      phase,
      kind: take.kind,
      scopeKey: take.scopeKey,
      elapsed: take.clock.elapsed,
      sampleClock: () => take.clock.elapsed,
      waveform: take.peaks.snapshot(),
      liveWaveform: List.unmodifiable(take.livePeaks),
      canRestorePrevious: _draft != null,
      videoPreview:
          phase == MediaCapturePhase.recording ||
              phase == MediaCapturePhase.paused
          ? take.videoBackend?.preview
          : null,
    );
  }

  void _showPreview(String scopeKey, MediaCaptureDraft draft, {String? error}) {
    state = MediaCaptureState._(
      MediaCapturePhase.preview,
      kind: draft.kind,
      scopeKey: scopeKey,
      elapsed: draft.duration,
      waveform: draft.waveform,
      draft: draft,
      error: error,
      canRestorePrevious: _previousDraft != null,
    );
  }

  void _showFailure(String scopeKey, MediaCaptureKind kind, String message) {
    final draft = _draft;
    if (_take == null && draft != null) {
      _showPreview(
        scopeKey,
        draft,
        error: '$message. Предыдущая запись сохранена',
      );
      return;
    }
    state = MediaCaptureState._(
      MediaCapturePhase.failed,
      kind: kind,
      scopeKey: scopeKey,
      error: message,
      canRestorePrevious: draft != null,
    );
  }
}

class _CaptureTake {
  _CaptureTake(
    this.scopeKey,
    this.backend,
    this.lease,
    this.kind,
    this.maximumDuration,
  );

  final String scopeKey;
  final MediaCaptureBackend backend;
  final MediaRecordingLease lease;
  final MediaCaptureKind kind;
  final Duration maximumDuration;
  final Stopwatch clock = Stopwatch();
  final CaptureWaveform peaks = CaptureWaveform();
  final livePeaks = <({Duration at, int peak})>[];
  File? target;
  StreamSubscription<double>? levels;
  StreamSubscription<void>? pauses;
  StreamSubscription<String?>? interruptions;
  Timer? limit;
  Timer? statusTimer;
  bool cancelled = false;
  bool released = false;

  MediaVideoCaptureBackend? get videoBackend {
    final adapter = backend;
    return adapter is MediaVideoCaptureBackend ? adapter : null;
  }
}

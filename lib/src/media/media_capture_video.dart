import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:camera_windows/camera_windows.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

import '../call/call_diagnostics.dart';
import '../call/camera_lock.dart';
import 'media_capture_backend.dart';
import 'media_capture_mp4.dart';
import 'media_edit_native.dart';
import 'media_prefs.dart';

class MediaCaptureCamera {
  const MediaCaptureCamera({required this.id, required this.label});

  final String id;
  final String label;
}

class MediaCaptureVideoPreview {
  const MediaCaptureVideoPreview({
    required this.size,
    required this.cameraLabel,
    this.canPause = false,
    required this.build,
  });

  final Size size;
  final String cameraLabel;
  final bool canPause;
  final Widget Function() build;
}

class MediaVideoMetadata {
  const MediaVideoMetadata({
    required this.width,
    required this.height,
    required this.duration,
  });

  final int width;
  final int height;
  final Duration duration;
}

abstract interface class MediaVideoCaptureBackend
    implements MediaCaptureBackend {
  Future<List<MediaCaptureCamera>> cameras();
  MediaCaptureVideoPreview? get preview;
  void requestCancellation();

  /// Opens a decoder only after the hardware capture has been released.
  Future<MediaVideoMetadata> inspect(File file);
}

class WindowsVideoCaptureBackend implements MediaVideoCaptureBackend {
  WindowsVideoCaptureBackend({String? cameraId})
    : _requestedCamera = cameraId,
      _camera = CameraWindows(),
      _reservation = CameraLock.shared;

  @visibleForTesting
  WindowsVideoCaptureBackend.testing(this._camera, this._reservation)
    : _requestedCamera = null;

  static const _openTimeout = Duration(seconds: 10);
  static const _finishTimeout = Duration(seconds: 5);
  final String? _requestedCamera;
  final CameraWindows _camera;
  final CameraReservation _reservation;
  final _interrupted = StreamController<String?>.broadcast();
  StreamSubscription<CameraErrorEvent>? _errorSubscription;
  StreamSubscription<CameraClosingEvent>? _closingSubscription;
  int? _cameraHandle;
  Completer<void>? _startup;
  bool _retired = false;
  Future<int>? _opening;
  Future<void>? _closing;
  final _cameraOwner = Object();
  bool _locked = false;
  bool _recording = false;
  late final File _target;
  final _segments = <File>[];
  bool _cancelRequested = false;
  bool _cameraFailed = false;

  @override
  bool get supported => Platform.isWindows;

  @override
  MediaCaptureVideoPreview? preview;

  @override
  Future<List<MediaCaptureCamera>> cameras() async {
    if (!supported) return const [];
    final descriptions = await _camera.availableCameras().timeout(_openTimeout);
    return [
      for (final camera in descriptions)
        MediaCaptureCamera(id: camera.name, label: _label(camera)),
    ];
  }

  @override
  Future<void> start(File target) async {
    if (_retired || _startup != null) {
      throw StateError('A recording backend owns a single take');
    }
    final startup = _startup = Completer<void>();
    try {
      await _startCapture(target);
    } on CameraException catch (error) {
      dlog('video capture camera error: ${error.code} ${error.description}');
      if (error.code == 'CameraAccessDenied') {
        throw const MediaCaptureException(
          'Разрешите GRChat доступ к камере и микрофону',
        );
      }
      rethrow;
    } finally {
      startup.complete();
    }
  }

  bool get _stopStarting => _retired || _cancelRequested;

  Future<void> _startCapture(File target) async {
    if (!await _reservation.acquireForNote(_cameraOwner, () => _stopStarting)) {
      if (_stopStarting) return;
      throw const MediaCaptureException('Камера занята в GRChat');
    }
    _locked = true;
    if (_stopStarting) return;
    final descriptions = await _camera.availableCameras().timeout(_openTimeout);
    if (_stopStarting) return;
    final chosenId =
        _requestedCamera ??
        MediaPrefs.defaultDeviceIdFrom([
          for (final camera in descriptions)
            (id: camera.name, label: _label(camera)),
        ]);
    final chosen = descriptions
        .where((camera) => camera.name == chosenId)
        .firstOrNull;
    if (chosen == null) {
      throw MediaCaptureException(
        _requestedCamera == null
            ? 'Нет доступной камеры'
            : 'Выбранная камера недоступна',
      );
    }

    final opening = _camera.createCameraWithSettings(
      chosen,
      const MediaSettings(
        resolutionPreset: ResolutionPreset.medium,
        enableAudio: true,
        fps: 30,
        videoBitrate: 1600000,
      ),
    );
    _opening = opening;
    final handle = await opening.timeout(_openTimeout);
    _cameraHandle = handle;
    if (_stopStarting) return;
    _errorSubscription = _camera.onCameraError(handle).listen((event) {
      dlog('video capture camera error: ${event.description}');
      _signalError();
    });
    _closingSubscription = _camera
        .onCameraClosing(handle)
        .listen((_) => _signalError());

    final initialized = Completer<CameraInitializedEvent>();
    final initialization = _camera.onCameraInitialized(handle).listen((event) {
      if (!initialized.isCompleted) initialized.complete(event);
    });
    final CameraInitializedEvent event;
    try {
      await _camera.initializeCamera(handle).timeout(_openTimeout);
      event = await initialized.future.timeout(_openTimeout);
    } finally {
      await initialization.cancel();
    }
    if (_stopStarting) return;
    if (_cameraFailed) {
      throw const MediaCaptureException(
        'Камера отключилась во время подготовки',
      );
    }
    if (event.previewWidth <= 0 || event.previewHeight <= 0) {
      throw const MediaCaptureException(
        'Камера не передала кадры для предпросмотра',
      );
    }
    final label = _label(chosen);
    preview = MediaCaptureVideoPreview(
      size: Size(event.previewWidth, event.previewHeight),
      cameraLabel: label,
      canPause: true,
      build: () => _camera.buildPreview(handle),
    );
    dlog(
      'camera opened: label=$label, requested=medium@30, '
      'source=${_requestedCamera == null ? 'auto' : 'explicit'}, '
      'device=${chosen.name}, real=preview ${event.previewWidth}x${event.previewHeight}',
    );
    _target = target;
    await _camera
        .startVideoRecording(handle, videoOutputPath: target.path)
        .timeout(_openTimeout);
    _recording = true;
  }

  Future<void> _endSegment() async {
    final handle = _cameraHandle;
    if (!_recording || handle == null || _cameraFailed) {
      throw const MediaCaptureException('Камера недоступна');
    }
    _recording = false;
    cameraPhaseProbe?.call("stop.begin");
    final file = await _camera
        .stopVideoRecording(handle)
        .timeout(_finishTimeout);
    cameraPhaseProbe?.call("stop.end");
    if (File(file.path).absolute.path != _target.absolute.path) {
      throw const MediaCaptureException('Не удалось сохранить фрагмент');
    }
  }

  Future<void> _retainSegment() async {
    await _endSegment();
    final segment = await _target.rename(
      '${_target.path}.${_segments.length}.mp4',
    );
    _segments.add(segment);
  }

  @override
  Future<String?> stop() async {
    if (_cameraFailed) return null;
    if (_segments.isEmpty) {
      await _endSegment();
      return _target.path;
    }
    if (_recording) await _retainSegment();
    final count = _segments.length;
    await dispose();
    if (count != _segments.length && !_cancelRequested) {
      throw const MediaCaptureException('Фрагменты видеозаписи недоступны');
    }
    if (_cancelRequested) return null;
    if (_segments.length == 1) {
      await _segments.single.rename(_target.path);
    } else {
      await _target.create(exclusive: true);
      try {
        await joinVideoSegments(_target.path, _segments.length);
      } on StateError catch (error) {
        dlog('video composition: ${error.message}, fragments=$count');
        rethrow;
      }
    }
    await _clearSegments();
    return _target.path;
  }

  Future<void> _clearSegments() async {
    for (final file in _segments) {
      if (await file.exists()) await file.delete();
    }
    _segments.clear();
  }

  @override
  Future<void> cancel() async {
    try {
      if (_recording && !_cameraFailed) await _endSegment();
    } finally {
      await dispose();
      await _clearSegments();
    }
  }

  @override
  Future<void> dispose() {
    final closing = _closing;
    if (closing != null) return closing.timeout(_finishTimeout);
    _retired = true;
    final operation = _disposeNative();
    _closing = operation;
    // Keep ownership during a slow open. A late creation result still owns
    // a camera and is disposed before the cross-process lock is released.
    unawaited(
      operation.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {
          _closing = null;
        },
      ),
    );
    return operation.timeout(_finishTimeout);
  }

  Future<void> _disposeNative() async {
    // The lock may have been granted before its await resumed. Never
    // release it while enumeration or startup could still create a handle.
    await _startup?.future;
    var handle = _cameraHandle;
    if (handle == null) {
      try {
        handle = await _opening;
      } catch (_) {
        // Creation failed before returning a camera handle.
      }
    }
    if (handle != null) {
      // An intentional close must not be interpreted as device loss while
      // the completed segments are waiting for muxing.
      await _closingSubscription?.cancel();
      await _errorSubscription?.cancel();
      cameraPhaseProbe?.call("dispose.begin");
      await _camera.dispose(handle);
      cameraPhaseProbe?.call("dispose.end");
      _cameraHandle = null;
      dlog(
        'camera released: label=${preview?.cameraLabel ?? 'unknown'} (video note)',
      );
    }
    _opening = null;
    _recording = false;
    preview = null;
    if (_locked) {
      _locked = false;
      _reservation.release(owner: _cameraOwner);
    }
    await _errorSubscription?.cancel();
    await _closingSubscription?.cancel();
    await _interrupted.close();
    if (_cameraFailed || _cancelRequested) await _clearSegments();
  }

  @override
  Future<MediaVideoMetadata> inspect(File file) async {
    await requireVideoNoteTracks(file);
    final player = VideoPlayerController.file(file);
    try {
      await player.initialize().timeout(_openTimeout);
      final value = player.value;
      if (value.hasError ||
          value.size.isEmpty ||
          value.duration <= Duration.zero) {
        throw const MediaCaptureException('Записанное видео не открывается');
      }
      return MediaVideoMetadata(
        width: value.size.width.round(),
        height: value.size.height.round(),
        duration: value.duration,
      );
    } finally {
      await player.dispose().timeout(_finishTimeout);
    }
  }

  void _signalError() {
    _cameraFailed = true;
    if (!_interrupted.isClosed) _interrupted.add(null);
  }

  @override
  void requestCancellation() {
    _cancelRequested = true;
  }

  static String _label(CameraDescription camera) {
    final separator = camera.name.lastIndexOf(' <');
    return separator > 0 ? camera.name.substring(0, separator) : camera.name;
  }

  @override
  Stream<String?> get interruptions => _interrupted.stream;

  @override
  Stream<double> amplitude(Duration interval) => const Stream.empty();

  @override
  Stream<void> get paused => const Stream.empty();

  @override
  Future<bool> isPaused() async => !_recording && _segments.isNotEmpty;

  @override
  Future<void> pause() => _retainSegment();

  @override
  Future<void> resume() async {
    if (_cancelRequested ||
        _cameraFailed ||
        _cameraHandle == null ||
        _recording) {
      return;
    }
    await _camera
        .startVideoRecording(_cameraHandle!, videoOutputPath: _target.path)
        .timeout(_openTimeout);
    _recording = true;
  }
}

void Function(String)? cameraPhaseProbe;

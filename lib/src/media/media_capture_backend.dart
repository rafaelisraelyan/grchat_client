import 'dart:io';

import 'package:record/record.dart';

/// One backend instance per take. The capture controller owns its lifetime.
abstract interface class MediaCaptureBackend {
  bool get supported;
  Future<void> start(File target);
  Future<void> pause();
  Future<void> resume();
  Future<bool> isPaused();
  Future<String?> stop();
  Future<void> cancel();
  Future<void> dispose();
  Stream<double> amplitude(Duration interval);
  Stream<void> get paused;
  Stream<String?> get interruptions;
}

class MediaCaptureException implements Exception {
  const MediaCaptureException(this.message);

  final String message;
}

class VoiceCaptureBackend implements MediaCaptureBackend {
  AudioRecorder? _instance;
  AudioRecorder get _recorder => _instance ??= AudioRecorder();

  @override
  bool get supported => Platform.isWindows || Platform.isMacOS;

  @override
  Future<void> start(File target) async {
    if (!await _recorder.hasPermission()) {
      throw const MediaCaptureException('Разрешите GRChat доступ к микрофону');
    }
    if (!await _recorder.isEncoderSupported(AudioEncoder.aacLc)) {
      throw const MediaCaptureException(
        'На этом устройстве недоступна запись AAC',
      );
    }
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 96000,
        sampleRate: 44100,
        numChannels: 1,
        audioInterruption: AudioInterruptionMode.pause,
        audioRouteChange: AudioRouteChangeMode.stop,
      ),
      path: target.path,
    );
  }

  @override
  Future<void> pause() => _recorder.pause();

  @override
  Future<void> resume() => _recorder.resume();

  @override
  Future<bool> isPaused() => _recorder.isPaused();

  @override
  Future<String?> stop() => _recorder.stop();

  @override
  Future<void> cancel() async {
    await _instance?.cancel();
  }

  @override
  Future<void> dispose() async {
    await _instance?.dispose();
    _instance = null;
  }

  @override
  Stream<double> amplitude(Duration interval) =>
      _recorder.onAmplitudeChanged(interval).map((level) => level.current);

  @override
  Stream<void> get paused => _recorder
      .onStateChanged()
      .where((state) => state == RecordState.pause)
      .map((_) {});

  @override
  Stream<String?> get interruptions => _recorder
      .onStopped()
      .where((event) => event.reason != RecordStopReason.stop)
      .map(
        (event) => event.reason == RecordStopReason.error ? null : event.path,
      );
}

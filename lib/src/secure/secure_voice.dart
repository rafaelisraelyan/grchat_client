import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:record/record.dart';

import '../call/media_session.dart';
import '../media/media_playback.dart';

/// Bounded, mono, signed PCM16. Ownership of the returned view passes to the
/// sender, who must clear it on every exit path including cancelled review.
class PrivateVoiceBuffer {
  static const sampleRate = 48000;
  static const seconds = 60;
  static const _header = 44;
  final _bytes = Uint8List(_header + sampleRate * seconds * 2);
  int _end = _header;
  bool _closed = false;
  int get durationMs => (_end - _header) * 1000 ~/ (sampleRate * 2);

  bool append(Uint8List chunk) {
    if (_closed) throw StateError('Closed');
    final count = chunk.length.clamp(0, _bytes.length - _end);
    _bytes.setRange(_end, _end + count, chunk);
    _end += count;
    return _end == _bytes.length;
  }

  Uint8List finish() {
    if (_closed || durationMs < 250 || _end.isOdd) {
      throw const FormatException('Incomplete PCM');
    }
    _closed = true;
    final header = ByteData.sublistView(_bytes, 0, _header);
    _bytes.setAll(0, 'RIFF'.codeUnits);
    _bytes.setAll(8, 'WAVEfmt '.codeUnits);
    _bytes.setAll(36, 'data'.codeUnits);
    header
      ..setUint32(4, _end - 8, Endian.little)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, sampleRate, Endian.little)
      ..setUint32(28, sampleRate * 2, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(40, _end - _header, Endian.little);
    return Uint8List.sublistView(_bytes, 0, _end);
  }

  void clear() {
    _closed = true;
    _bytes.fillRange(0, _end, 0);
  }
}

/// Reserve the existing media slot before asking the OS for access. Neither
/// the normal recorder nor its file-based draft path participates.
class SecureVoiceDialog extends ConsumerStatefulWidget {
  const SecureVoiceDialog({
    super.key,
    required this.current,
    this.createRecorder = AudioRecorder.new,
  });

  final bool Function() current;
  final AudioRecorder Function() createRecorder;

  @override
  ConsumerState<SecureVoiceDialog> createState() => _SecureVoiceDialogState();
}

class _SecureVoiceDialogState extends ConsumerState<SecureVoiceDialog> {
  MediaRecordingLease? _lease;
  AudioRecorder? _recorder;
  PrivateVoiceBuffer? _buffer;
  StreamSubscription<Uint8List>? _audio;
  StreamSubscription<RecordStop>? _interruptions;
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;
  late final Future<void> _opening;
  Future<bool>? _closing;
  String? _error;
  bool _discard = false;
  bool _delivered = false;
  bool get _valid => mounted && !_discard && widget.current();

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: () => _finish(false));
    _opening = Future.microtask(_open);
  }

  Future<void> _open() async {
    if (!_valid) return;
    try {
      _lease = ref
          .read(mediaCoordinatorProvider.notifier)
          .reserveRecording(finish: () => _finish(true));
      if (_lease == null) {
        _error = 'Завершите звонок или другую запись.';
        return;
      }
      await ref.read(mediaPlaybackProvider.notifier).pause();
      if (!_valid) return;
      final recorder = _recorder = widget.createRecorder();
      if (!await recorder.hasPermission()) {
        _error = 'Разрешите GRChat доступ к микрофону.';
        return;
      }
      if (!_valid) return;
      _buffer = PrivateVoiceBuffer();
      _interruptions = recorder.onStopped().listen((event) {
        if (event.reason != RecordStopReason.stop) _finish(false);
      }, onError: (Object _) => _finish(false));
      final stream = await recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: PrivateVoiceBuffer.sampleRate,
          numChannels: 1,
          audioRouteChange: AudioRouteChangeMode.stop,
        ),
      );
      if (!_valid) return;
      _audio = stream.listen(
        (chunk) {
          try {
            if (!_valid) {
              _finish(false);
            } else if (_buffer!.append(chunk)) {
              _finish(true);
            }
          } finally {
            chunk.fillRange(0, chunk.length, 0);
          }
        },
        onError: (Object _) => _finish(false),
        onDone: () {
          if (_closing == null) _finish(false);
        },
      );
      _timer = Timer.periodic(const Duration(milliseconds: 200), (timer) {
        if (!_valid || timer.tick >= 300) {
          _finish(_valid);
        } else {
          setState(() {});
        }
      });
      setState(() {});
    } catch (_) {
      _error = 'Не удалось начать запись в памяти. Проверьте микрофон.';
    } finally {
      if (_error != null || !_valid) unawaited(_finish(false));
    }
  }

  Future<bool> _finish(bool keep) {
    if (!keep) _discard = true;
    return _closing ??= _release();
  }

  Future<bool> _release() async {
    await _opening;
    _timer?.cancel();
    var released = true;
    try {
      await _interruptions?.cancel();
      if (_audio != null && _valid) {
        await _recorder?.stop();
      } else {
        await _recorder?.cancel();
      }
    } catch (_) {
      _error = 'Запись прервана.';
    } finally {
      try {
        await _audio?.cancel();
      } catch (_) {
        _error = 'Не удалось закрыть запись.';
      } finally {
        try {
          await _recorder?.dispose();
        } catch (_) {
          released = false;
          _error = 'Не удалось освободить микрофон.';
        } finally {
          _lease?.release();
        }
      }
    }
    Uint8List? bytes;
    if (_valid && _error == null) {
      try {
        bytes = _buffer!.finish();
      } catch (_) {
        _error = 'Запись слишком короткая или прервана.';
      }
    }
    if (bytes == null) _buffer?.clear();
    if (mounted) {
      final route = ModalRoute.of(context);
      if (route?.isCurrent == true && _error != null && widget.current()) {
        setState(() {});
      } else if (route?.isCurrent == true) {
        _delivered = bytes != null;
        Navigator.of(context).pop(bytes);
      } else {
        _buffer?.clear();
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      }
    }
    return released && _error == null;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    if (!_delivered) unawaited(_finish(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = _buffer?.durationMs ?? 0;
    return AlertDialog(
      title: const Text('Голосовое сообщение'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_error != null)
              Semantics(liveRegion: true, child: Text(_error!))
            else if (_audio == null)
              const Text('Открываем микрофон…')
            else ...[
              Text('Идёт запись · ${elapsed ~/ 1000} из 60 с'),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: elapsed / 60000),
              const SizedBox(height: 12),
              const Text(
                'Перед отправкой вы сможете добавить подпись или отменить запись.',
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _error != null && _closing != null
              ? Navigator.of(context).pop()
              : _finish(false),
          child: Text(_error != null ? 'Закрыть' : 'Отмена'),
        ),
        if (_error == null)
          FilledButton(
            onPressed: elapsed >= 250 && _closing == null
                ? () => _finish(true)
                : null,
            child: const Text('Готово'),
          ),
      ],
    );
  }
}

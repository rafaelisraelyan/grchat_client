import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/media_session.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_capture_backend.dart';
import 'package:grchat_client/src/media/media_capture_waveform.dart';

class _FakeCapture implements MediaCaptureBackend {
  final levels = StreamController<double>.broadcast(sync: true);
  final ended = StreamController<String?>.broadcast(sync: true);
  final pauses = StreamController<void>.broadcast(sync: true);
  final enteredStart = Completer<void>();
  Completer<void>? startGate;
  final operations = <String>[];
  late File target;
  bool nativePaused = false;

  @override
  bool supported = true;

  @override
  Future<void> start(File target) async {
    operations.add('start');
    this.target = target;
    await target.writeAsBytes([1, 2, 3]);
    enteredStart.complete();
    await startGate?.future;
  }

  @override
  Future<void> pause() async {
    operations.add('pause');
    nativePaused = true;
    pauses.add(null);
  }

  @override
  Future<void> resume() async {
    operations.add('resume');
    nativePaused = false;
  }

  @override
  Future<bool> isPaused() async => nativePaused;

  @override
  Future<String?> stop() async {
    operations.add('stop');
    return target.path;
  }

  @override
  Future<void> cancel() async => operations.add('cancel');

  @override
  Future<void> dispose() async => operations.add('dispose');

  @override
  Stream<double> amplitude(Duration interval) => levels.stream;

  @override
  Stream<void> get paused => pauses.stream;

  @override
  Stream<String?> get interruptions => ended.stream;
}

void main() {
  late _FakeCapture backend;
  late ProviderContainer container;
  late MediaCaptureController controller;
  late MediaCoordinator coordinator;

  setUp(() async {
    backend = _FakeCapture();
    final temporary = await Directory.systemTemp.createTemp(
      'grchat-capture-test-',
    );
    container = ProviderContainer(
      overrides: [
        mediaCaptureBackendFactoryProvider.overrideWithValue(() => backend),
        mediaCaptureTempDirectoryProvider.overrideWithValue(
          () async => temporary,
        ),
      ],
    );
    controller = container.read(mediaCaptureProvider.notifier);
    coordinator = container.read(mediaCoordinatorProvider.notifier);
    addTearDown(() async {
      await controller.cancel();
      container.dispose();
      await backend.levels.close();
      await backend.ended.close();
      await backend.pauses.close();
      await temporary.delete();
    });
  });

  test('pause discards level samples and stop owns one preview', () async {
    await controller.startVoice('dm:1');
    expect(coordinator.hasRecording, isTrue);
    backend.levels.add(-6);
    await controller.pause();
    backend.levels.add(0);
    await controller.resume();
    backend.levels.add(double.negativeInfinity);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await Future.wait([controller.stop(), controller.stop()]);

    final state = container.read(mediaCaptureProvider);
    final draft = state.draft!;
    expect(state.phase, MediaCapturePhase.preview);
    expect(state.scopeKey, 'dm:1');
    expect(draft.waveform, [128, 0]);
    expect(draft.byteLength, 3);
    expect(coordinator.hasRecording, isFalse);
    expect(backend.operations, ['start', 'pause', 'resume', 'stop', 'dispose']);
    await controller.startVoice('dm:2');
    expect(container.read(mediaCaptureProvider).draft, same(draft));

    await controller.markSent(draft);
    expect(await draft.file.exists(), isFalse);
    expect(container.read(mediaCaptureProvider).phase, MediaCapturePhase.idle);
  });

  test(
    'cancellation during native startup holds the lease through release',
    () async {
      backend.startGate = Completer<void>();
      final start = controller.startVoice('dm:1');
      await backend.enteredStart.future;
      final cancel = controller.cancel();
      expect(coordinator.hasRecording, isTrue);
      expect(
        container.read(mediaCaptureProvider).phase,
        MediaCapturePhase.preparing,
      );
      backend.startGate!.complete();
      await Future.wait([start, cancel]);

      expect(backend.operations, ['start', 'cancel', 'dispose']);
      expect(coordinator.hasRecording, isFalse);
      expect(await backend.target.exists(), isFalse);
      expect(
        container.read(mediaCaptureProvider).phase,
        MediaCapturePhase.idle,
      );
    },
  );

  test(
    'device interruption keeps a finalized clip and yields the slot',
    () async {
      await controller.startVoice('dm:1');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final preview = Completer<MediaCaptureState>();
      final sub = container.listen(mediaCaptureProvider, (_, state) {
        if (state.phase == MediaCapturePhase.preview) preview.complete(state);
      });
      addTearDown(sub.close);
      backend.ended.add(backend.target.path);
      final state = await preview.future;
      expect(state.draft, isNotNull);
      expect(state.error, contains('Часть записи сохранена'));
      expect(coordinator.hasRecording, isFalse);
      expect(backend.operations, ['start', 'dispose']);
    },
  );

  test('unsupported adapter never opens a device reservation', () async {
    backend.supported = false;
    await controller.startVoice('dm:1');
    expect(
      container.read(mediaCaptureProvider).phase,
      MediaCapturePhase.failed,
    );
    expect(backend.operations, isEmpty);
    expect(coordinator.hasRecording, isFalse);
  });

  test(
    'an operating system pause finalizes the clip and releases its lease',
    () async {
      await controller.startVoice('dm:1');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final preview = Completer<MediaCaptureState>();
      final sub = container.listen(mediaCaptureProvider, (_, state) {
        if (state.phase == MediaCapturePhase.preview) preview.complete(state);
      });
      addTearDown(sub.close);

      backend.nativePaused = true;
      backend.pauses.add(null);
      expect((await preview.future).draft, isNotNull);
      expect(coordinator.hasRecording, isFalse);
      expect(backend.operations, ['start', 'stop', 'dispose']);
    },
  );

  test('peak bins preserve silence, full scale and the payload bound', () {
    final waveform = CaptureWaveform();
    waveform.addDbfs(double.negativeInfinity);
    waveform.addDbfs(0);
    expect(waveform.snapshot(), [0, 255]);
    for (var index = 0; index < 3000; index++) {
      waveform.addDbfs(-20);
    }
    expect(waveform.snapshot().first, 255);
    expect(waveform.snapshot().last, 26);
    expect(waveform.snapshot(), hasLength(lessThanOrEqualTo(96)));
  });
}

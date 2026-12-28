import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/media_session.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_capture_backend.dart';
import 'package:grchat_client/src/media/media_capture_mp4.dart';
import 'package:grchat_client/src/media/media_capture_video.dart';
import 'package:grchat_client/src/media/media_edit.dart';
import 'package:grchat_client/src/media/video_thumbnail_capture.dart';

List<int> _box(String type, List<int> contents) => [
  ...((ByteData(4)..setUint32(0, contents.length + 8)).buffer.asUint8List()),
  ...type.codeUnits,
  ...contents,
];

List<int> _track(String handler) => _box(
  'trak',
  _box('mdia', _box('hdlr', [...List.filled(8, 0), ...handler.codeUnits])),
);

class _FakeVideo implements MediaVideoCaptureBackend {
  final setupEntered = Completer<void>();
  Completer<void>? setup;
  final cameraError = StreamController<String?>.broadcast(sync: true);
  final operations = <String>[];
  late File output;
  bool supportsPause = false;
  bool cancelRequested = false;
  bool failOpening = false;
  bool failDisposal = false;
  bool released = false;
  Duration encodedDuration = const Duration(milliseconds: 25);

  @override
  bool get supported => true;

  @override
  MediaCaptureVideoPreview? preview;

  @override
  Future<List<MediaCaptureCamera>> cameras() async => const [
    MediaCaptureCamera(id: 'native-camera', label: 'HD Webcam'),
  ];

  @override
  Future<void> start(File target) async {
    output = target;
    operations.add('open');
    setupEntered.complete();
    await setup?.future;
    if (cancelRequested) return;
    if (failOpening) {
      await output.writeAsBytes([1, 2, 3]);
      throw const MediaCaptureException('Тестовый отказ камеры');
    }
    preview = MediaCaptureVideoPreview(
      size: const Size(640, 480),
      cameraLabel: 'HD Webcam',
      canPause: supportsPause,
      build: () => const SizedBox.shrink(),
    );
    operations.add('preview');
    await output.writeAsBytes([1, 2, 3]);
    operations.add('record');
  }

  @override
  void requestCancellation() {
    cancelRequested = true;
  }

  @override
  Future<String?> stop() async {
    operations.add('stop');
    return output.path;
  }

  @override
  Future<void> cancel() async {
    operations.add('cancel');
  }

  @override
  Future<void> dispose() async {
    if (failDisposal) throw StateError('camera still open');
    released = true;
    operations.add('release');
    preview = null;
  }

  @override
  Future<MediaVideoMetadata> inspect(File file) async {
    expect(released, isTrue, reason: 'decoder opens after hardware release');
    expect(file.path, output.path);
    operations.add('inspect');
    return MediaVideoMetadata(
      width: 1280,
      height: 720,
      duration: encodedDuration,
    );
  }

  @override
  Stream<String?> get interruptions => cameraError.stream;

  @override
  Stream<double> amplitude(Duration interval) => throw StateError('voice-only');

  @override
  Stream<void> get paused => const Stream.empty();

  @override
  Future<bool> isPaused() async => false;

  @override
  Future<void> pause() async => operations.add('pause');

  @override
  Future<void> resume() async => operations.add('resume');
}

void main() {
  late _FakeVideo backend;
  late ProviderContainer container;
  late MediaCaptureController controller;
  late MediaCoordinator coordinator;
  late List<String?> selections;
  late Duration durationLimit;
  late VideoThumbnailExtractor extractThumbnail;

  setUp(() async {
    backend = _FakeVideo();
    selections = [];
    durationLimit = MediaCaptureController.videoMaxDuration;
    extractThumbnail = (_) async => null;
    final temporary = await Directory.systemTemp.createTemp(
      'grchat-video-test-',
    );
    container = ProviderContainer(
      overrides: [
        mediaVideoCaptureBackendFactoryProvider.overrideWithValue((cameraId) {
          selections.add(cameraId);
          return backend;
        }),
        mediaCaptureTempDirectoryProvider.overrideWithValue(
          () async => temporary,
        ),
        mediaVideoCaptureDurationLimitProvider.overrideWith(
          (_) => durationLimit,
        ),
        mediaVideoThumbnailExtractorProvider.overrideWithValue(
          (file) => extractThumbnail(file),
        ),
      ],
    );
    controller = container.read(mediaCaptureProvider.notifier);
    coordinator = container.read(mediaCoordinatorProvider.notifier);
    addTearDown(() async {
      backend.failDisposal = false;
      await controller.cancel();
      container.dispose();
      await backend.cameraError.close();
      await temporary.delete();
    });
  });

  Future<MediaCaptureDraft> recordVideo({bool retake = false}) async {
    await controller.startVideo('dm:1', retake: retake);
    await controller.stop();
    return container.read(mediaCaptureProvider).draft!;
  }

  test(
    'video timer cannot resume paused capture or remove its preview',
    () async {
      backend.supportsPause = true;
      await controller.startVideo('dm:1');
      await controller.pause();
      await Future<void>.delayed(const Duration(milliseconds: 540));
      final paused = container.read(mediaCaptureProvider);
      expect(paused.phase, MediaCapturePhase.paused);
      expect(paused.videoPreview, isNotNull);
      await controller.resume();
      expect(
        container.read(mediaCaptureProvider).phase,
        MediaCapturePhase.recording,
      );
      await controller.cancel();
      expect(
        backend.operations,
        containsAllInOrder(['pause', 'resume', 'cancel', 'release']),
      );
    },
  );

  void nextBackend() {
    final oldBackend = backend;
    addTearDown(oldBackend.cameraError.close);
    backend = _FakeVideo();
  }

  test(
    'failed retake restores the draft and removes the failed output',
    () async {
      final original = await recordVideo();
      nextBackend();
      backend.failOpening = true;

      await controller.startVideo('dm:1', retake: true);

      final result = container.read(mediaCaptureProvider);
      expect(result.phase, MediaCapturePhase.preview);
      expect(result.draft, same(original));
      expect(result.error, contains('Тестовый отказ камеры'));
      expect(await original.file.readAsBytes(), [1, 2, 3]);
      expect(await backend.output.exists(), isFalse);
      expect(coordinator.hasRecording, isFalse);
    },
  );

  test('leaving while a retake opens preserves the original', () async {
    final original = await recordVideo();
    nextBackend();
    backend.setup = Completer<void>();

    final start = controller.startVideo('dm:1', retake: true);
    await backend.setupEntered.future;
    final cancel = controller.finishWhenLeaving();
    expect(backend.cancelRequested, isTrue);
    backend.setup!.complete();
    await Future.wait([start, cancel]);

    expect(container.read(mediaCaptureProvider).draft, same(original));
    expect(await original.file.exists(), isTrue);
    expect(await backend.output.exists(), isFalse);
    expect(coordinator.hasRecording, isFalse);
  });

  test(
    'valid retakes retain only one previous draft and send clears both',
    () async {
      final first = await recordVideo();
      nextBackend();
      final second = await recordVideo(retake: true);
      expect(container.read(mediaCaptureProvider).canRestorePrevious, isTrue);
      expect(await first.file.exists(), isTrue);
      nextBackend();
      await controller.startVideo('dm:other', retake: true);
      expect(backend.operations, isEmpty);
      expect(container.read(mediaCaptureProvider).draft, same(second));

      final third = await recordVideo(retake: true);
      expect(await first.file.exists(), isFalse);
      expect(await second.file.exists(), isTrue);
      await controller.restorePrevious(third);
      expect(container.read(mediaCaptureProvider).draft, same(second));
      expect(container.read(mediaCaptureProvider).canRestorePrevious, isFalse);
      expect(await third.file.exists(), isFalse);

      nextBackend();
      final last = await recordVideo(retake: true);
      await controller.markSent(last);
      expect(await last.file.exists(), isFalse);
      expect(await second.file.exists(), isFalse);
      expect(
        container.read(mediaCaptureProvider).phase,
        MediaCapturePhase.idle,
      );
    },
  );

  test(
    'selected camera preview and recorded file dimensions are distinct',
    () async {
      final cameras = await controller.videoCameras();
      await controller.startVideo('dm:1', cameraId: cameras.single.id);
      final live = container.read(mediaCaptureProvider);
      expect(live.kind, MediaCaptureKind.video);
      expect(live.videoPreview?.size, const Size(640, 480));
      expect(live.videoPreview?.cameraLabel, 'HD Webcam');
      expect(selections, [null, 'native-camera']);
      expect(coordinator.hasRecording, isTrue);
      await controller.pause();
      expect(
        container.read(mediaCaptureProvider).phase,
        MediaCapturePhase.recording,
      );
      await Future.wait([controller.stop(), controller.stop()]);

      final state = container.read(mediaCaptureProvider);
      expect(state.videoPreview, isNull);
      final draft = state.draft!;
      expect(draft.kind, MediaCaptureKind.video);
      expect(draft.file.path, endsWith('.mp4'));
      expect(draft.duration, backend.encodedDuration);
      expect([draft.width, draft.height], [1280, 720]);
      expect(draft.waveform, isEmpty);
      expect(coordinator.hasRecording, isFalse);
      expect(backend.operations, [
        'open',
        'preview',
        'record',
        'stop',
        'release',
        'inspect',
      ]);
    },
  );

  test(
    'thumbnail work releases capture first and pins the draft on cancel',
    () async {
      final worker = Completer<Null>();
      final opened = <String>[];
      var cameraReleased = false;
      var retainedRecording = true;
      addTearDown(() {
        if (!worker.isCompleted) worker.complete();
      });
      extractThumbnail = (file) {
        opened.add(file.path);
        cameraReleased = backend.released;
        retainedRecording = coordinator.hasRecording;
        return worker.future;
      };

      await controller.startVideo('dm:1');
      await controller.stop();
      final draft = container.read(mediaCaptureProvider).draft!;
      expect(draft.thumbnail, isNotNull);
      expect(opened, [draft.file.path]);
      expect(cameraReleased, isTrue);
      expect(retainedRecording, isFalse);
      final cancel = controller.cancel();
      expect(await draft.file.exists(), isTrue);
      worker.complete();
      await cancel;
      expect(await draft.file.exists(), isFalse);
      expect(
        container.read(mediaCaptureProvider).phase,
        MediaCapturePhase.idle,
      );
    },
  );

  test('cancel during opening does not start recording', () async {
    backend.setup = Completer<void>();
    final start = controller.startVideo('dm:1');
    await backend.setupEntered.future;
    final cancel = controller.cancel();
    expect(coordinator.hasRecording, isTrue);
    backend.setup!.complete();
    await Future.wait([start, cancel]);

    expect(coordinator.hasRecording, isFalse);
    expect(backend.operations, ['open', 'cancel', 'release']);
    expect(container.read(mediaCaptureProvider).phase, MediaCapturePhase.idle);
    expect(await backend.output.exists(), isFalse);
  });

  test(
    'full editor range holds upload source and keeps original bytes',
    () async {
      await controller.startVideo('dm:1');
      await controller.stop();
      final draft = container.read(mediaCaptureProvider).draft!;
      final range = MediaEditRange.full(draft.duration);
      expect(range, MediaEditRange(start: Duration.zero, end: draft.duration));
      final source = await const MediaEditor().prepare(draft, range);
      addTearDown(source.dispose);
      expect(source.file, same(draft.file));
      expect(source.metadata.durationMs, draft.duration.inMilliseconds);
      expect(await source.file.readAsBytes(), [1, 2, 3]);

      final sent = controller.markSent(draft);
      expect(await draft.file.exists(), isTrue);
      await source.dispose();
      await source.dispose();
      await sent;
      expect(await draft.file.exists(), isFalse);
    },
  );

  test('camera error removes preview and releases before retry', () async {
    await controller.startVideo('dm:1');
    final failed = Completer<MediaCaptureState>();
    final sub = container.listen(mediaCaptureProvider, (_, state) {
      if (state.phase == MediaCapturePhase.failed && !failed.isCompleted) {
        failed.complete(state);
      }
    });
    addTearDown(sub.close);

    backend.cameraError.add(null);
    final state = await failed.future;
    expect(state.videoPreview, isNull);
    expect(state.draft, isNull);
    expect(coordinator.hasRecording, isFalse);
    expect(backend.operations, ['open', 'preview', 'record', 'release']);
  });

  test('dispose failure after stop retains camera ownership', () async {
    await controller.startVideo('dm:1');
    backend.failDisposal = true;
    await controller.stop();
    expect(coordinator.hasRecording, isTrue);
    expect(
      container.read(mediaCaptureProvider).phase,
      MediaCapturePhase.failed,
    );
    expect(backend.operations, ['open', 'preview', 'record', 'stop']);
    backend.failDisposal = false;
    await controller.cancel();
    expect(coordinator.hasRecording, isFalse);
    expect(await backend.output.exists(), isFalse);
  });

  test(
    'configured limit stops capture and rejects an overlong muxed file',
    () async {
      durationLimit = const Duration(milliseconds: 100);
      backend.encodedDuration = const Duration(milliseconds: 101);
      await controller.startVideo('dm:1');
      final failed = Completer<MediaCaptureState>();
      final sub = container.listen(mediaCaptureProvider, (_, state) {
        if (state.phase == MediaCapturePhase.failed && !failed.isCompleted) {
          failed.complete(state);
        }
      });
      addTearDown(sub.close);

      final state = await failed.future.timeout(const Duration(seconds: 2));
      expect(state.error, contains('Длительность записи превышает'));
      expect(coordinator.hasRecording, isFalse);
      expect(await backend.output.exists(), isFalse);
      expect(backend.operations, [
        'open',
        'preview',
        'record',
        'stop',
        'release',
        'inspect',
      ]);
    },
  );

  test('MP4 validation requires audio as well as a video track', () async {
    final directory = await Directory.systemTemp.createTemp('grchat-mp4-test-');
    final file = File.fromUri(directory.uri.resolve('clip.mp4'));
    addTearDown(() async {
      await file.delete();
      await directory.delete();
    });

    await file.writeAsBytes(
      _box('moov', [..._track('vide'), ..._track('soun')]),
    );
    await requireVideoNoteTracks(file);
    await file.writeAsBytes(_box('moov', _track('vide')));
    await expectLater(
      requireVideoNoteTracks(file),
      throwsA(
        isA<MediaCaptureException>().having(
          (error) => error.message,
          'message',
          contains('без звука'),
        ),
      ),
    );
  });
}

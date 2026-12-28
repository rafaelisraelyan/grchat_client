import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/media_composer.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_capture_backend.dart';
import 'package:grchat_client/src/media/media_capture_video.dart';

import 'redesign_walkthrough_test.dart' show AtlasEvidence;
import '../test/find_action_hint.dart';
import '../tool/redesign_demo_data.dart';

const _output = String.fromEnvironment('GRCHAT_ATLAS31_RECORDING_VISUAL');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows waveform and video overlay sequences', (tester) async {
    expect(_output, isNotEmpty);
    tester.view.physicalSize = const Size(1024, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final connection = DemoConnection();
    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('grchat-atlas31-visual-'),
    );
    final container = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        mediaComposerSupportedProvider.overrideWith((_) async => true),
        mediaCaptureBackendFactoryProvider.overrideWithValue(
          _VisualCapture.new,
        ),
        mediaVideoCaptureBackendFactoryProvider.overrideWithValue(
          (_) => _VisualCamera(),
        ),
        mediaCaptureTempDirectoryProvider.overrideWithValue(() async => temp!),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await connection.dispose();
      if (temp != null) await temp.delete();
    });
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: UncontrolledProviderScope(
          container: container,
          child: const GrchatApp(enableDesktopIntegrations: false),
        ),
      ),
    );
    container
        .read(sessionProvider.notifier)
        .set(
          Session(
            userId: DemoConnection.selfId,
            nick: DemoConnection.selfName,
            token: 'local-demo',
          ),
        );
    await _wait(tester, () => container.read(homeStateProvider).dms.isNotEmpty);
    await container
        .read(homeStateProvider.notifier)
        .selectDm(container.read(homeStateProvider).dms.first);
    final recordVoice = findActionHint('Записать голосовое сообщение');
    final cancel = findActionHint('Отменить запись');
    await _wait(tester, () => recordVoice.hitTestable().evaluate().isNotEmpty);
    expect(find.text('Личные'), findsWidgets);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('collection.title'))).data,
      'Личные',
    );
    final text = find.byType(TextField).last;
    await tester.enterText(text, 'Синтетический черновик Atlas');

    final recorder = _RunCapture(tester, boundary);
    await recorder.frames('waveform', 2);
    await tester.tap(recordVoice);
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase ==
          MediaCapturePhase.recording,
    );
    await recorder.frames('waveform', 22);
    await tester.tap(findActionHint('Поставить запись на паузу'));
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase ==
          MediaCapturePhase.paused,
    );
    await recorder.frames('waveform', 5);
    await tester.tap(findActionHint('Продолжить запись'));
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase ==
          MediaCapturePhase.recording,
    );
    await recorder.frames('waveform', 9);
    await tester.tap(cancel);
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase == MediaCapturePhase.idle,
    );
    await recorder.frames('waveform', 4);

    expect(findActionHint('Записать видеокружочек'), findsOneWidget);
    await tester.pumpAndSettle();
    final bounds = tester.getRect(text);
    await recorder.frames('video-overlay', 4);
    await tester.tap(findActionHint('Записать видеокружочек'));
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase ==
          MediaCapturePhase.recording,
    );
    expect(find.text('Тестовый кадр'), findsOneWidget);
    expect(tester.getRect(text), bounds);
    await recorder.frames('video-overlay', 17);
    final evidence = AtlasEvidence(
      tester,
      boundary,
      _output,
      const String.fromEnvironment('GRCHAT_REDESIGN_REVISION'),
    );
    await evidence.save('recording', 'dark');
    await evidence.tapAndSave('capture.pause', 'paused');
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase ==
          MediaCapturePhase.paused,
    );
    await recorder.frames('video-overlay', 5);
    await evidence.tapAndSave('capture.resume', 'resumed');
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase ==
          MediaCapturePhase.recording,
    );
    await recorder.frames('video-overlay', 5);
    await evidence.tapAndSave('capture.cancel', 'cancelled');
    await _wait(
      tester,
      () =>
          container.read(mediaCaptureProvider).phase == MediaCapturePhase.idle,
    );
    expect(tester.getRect(text), bounds);
    expect(
      tester.widget<TextField>(text).controller!.text,
      'Синтетический черновик Atlas',
    );
    await recorder.frames('video-overlay', 6);
    await recorder.finish();
  });
}

Future<void> _wait(WidgetTester tester, bool Function() satisfied) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (satisfied()) {
      await tester.pump();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail('Expected recording state did not become ready.');
}

class _RunCapture {
  _RunCapture(this.tester, this.boundary);
  final WidgetTester tester;
  final GlobalKey boundary;
  final clock = Stopwatch()..start();
  final evidence = <String, List<Map<String, Object>>>{};

  Future<void> frames(String scene, int count) async {
    final entries = evidence.putIfAbsent(scene, () => []);
    for (var index = 0; index < count; index++) {
      await tester.pump(const Duration(milliseconds: 33));
      final surface =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final filename = '${entries.length.toString().padLeft(3, '0')}.png';
      await tester.runAsync(() async {
        final image = await surface.toImage(pixelRatio: .8);
        final elapsed = clock.elapsedMilliseconds;
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final path = Directory(_output).absolute.uri.resolve('$scene/');
          final directory = Directory.fromUri(path)
            ..createSync(recursive: true);
          await File.fromUri(directory.uri.resolve(filename))
              .writeAsBytes(bytes!.buffer.asUint8List());
          entries.add({'path': filename, 'elapsed_ms': elapsed});
        } finally {
          image.dispose();
        }
      });
    }
  }

  Future<void> finish() async {
    await tester.runAsync(
      () =>
          File.fromUri(Directory(_output).absolute.uri.resolve('frames.json'))
              .writeAsString(jsonEncode(evidence)),
    );
  }
}

class _VisualCapture implements MediaCaptureBackend {
  File? _target;
  bool _paused = false;
  @override
  bool get supported => true;
  @override
  Future<void> start(File target) async {
    _target = target;
    target.writeAsBytesSync(const [1]);
  }

  @override
  Stream<double> amplitude(Duration interval) =>
      Stream.periodic(interval, (index) {
        const decibels = [-54.0, -18.0, -11.0, -27.0, -35.0, -14.0, -48.0];
        return _paused ? -60 : decibels[index % decibels.length];
      });

  @override
  Future<void> pause() async {
    _paused = true;
  }

  @override
  Future<void> resume() async {
    _paused = false;
  }

  @override
  Future<bool> isPaused() async => _paused;
  @override
  Future<String?> stop() async => _target?.path;
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
  @override
  Stream<void> get paused => const Stream.empty();
  @override
  Stream<String?> get interruptions => const Stream.empty();
}

class _VisualCamera extends _VisualCapture implements MediaVideoCaptureBackend {
  @override
  MediaCaptureVideoPreview? get preview => MediaCaptureVideoPreview(
    size: const Size(640, 480),
    cameraLabel: 'Синтетическая камера',
    canPause: true,
    build: () => const ColoredBox(
      color: Color(0xff174349),
      child: Center(child: Text('Тестовый кадр')),
    ),
  );
  @override
  Future<List<MediaCaptureCamera>> cameras() async => const [];
  @override
  void requestCancellation() {}
  @override
  Future<MediaVideoMetadata> inspect(File file) async =>
      const MediaVideoMetadata(
        width: 640,
        height: 480,
        duration: Duration(seconds: 4),
      );
}

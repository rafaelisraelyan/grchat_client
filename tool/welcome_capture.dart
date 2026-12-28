/// Local evidence runner for the production AuthScreen, using a Windows debug
/// runner. Frame timings are collected before the separate recording pass.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_screen.dart';
import 'package:grchat_client/src/auth/welcome_canvas.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final exercise = arguments.contains('--exercise');
  final highQuality = arguments.contains('--hq');
  if (!Platform.isWindows ||
      arguments.isEmpty ||
      arguments
          .skip(1)
          .any((argument) => argument != '--exercise' && argument != '--hq')) {
    throw ArgumentError(
      'Pass a local evidence directory to the Windows recorder.',
    );
  }
  final output = await Directory(arguments.first).create(recursive: true);
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  await windowManager.ensureInitialized();
  final boundary = GlobalKey();
  runApp(
    ProviderScope(
      child: RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          title: 'GRChat · Live Welcome Canvas',
          theme: grchatDark,
          debugShowCheckedModeBanner: false,
          home: const AuthScreen(),
        ),
      ),
    ),
  );

  try {
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(1280, 720),
        center: true,
        title: 'GRChat · Live Welcome Canvas',
      ),
    );
    await windowManager.show();
    await windowManager.focus();
    await Future<void>.delayed(const Duration(seconds: 2));
    final binding = WidgetsBinding.instance;
    await File.fromUri(output.uri.resolve('activation.json')).writeAsString(
      jsonEncode({
        'native_lifecycle': binding.lifecycleState?.name,
        'visible': await windowManager.isVisible(),
        'focused': await windowManager.isFocused(),
        'minimized': await windowManager.isMinimized(),
        'exercise': exercise,
      }),
    );
    void activateRecorder() {
      // Only the stimulus is synthesized for automation sessions. The
      // production clock and native scheduler still drive every frame.
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      _welcomeState(boundary)
        ..onWindowRestore()
        ..onWindowFocus();
    }

    Timer? activation;
    if (exercise) {
      activateRecorder();
      activation = Timer.periodic(
        const Duration(milliseconds: 200),
        (_) => activateRecorder(),
      );
    }
    try {
      await _collectTimings(output, boundary);
      await _recordFrames(output, boundary, highQuality: highQuality);
    } finally {
      activation?.cancel();
    }
  } catch (error, stack) {
    await File.fromUri(output.uri.resolve('error.txt'))
        .writeAsString('$error\n$stack');
    exit(1);
  }
  exit(0);
}

WindowListener _welcomeState(GlobalKey boundary) {
  WindowListener? listener;
  void visit(Element element) {
    if (element is StatefulElement && element.widget is WelcomeCanvas) {
      listener = element.state as WindowListener;
      return;
    }
    if (listener == null) element.visitChildren(visit);
  }

  visit(boundary.currentContext! as Element);
  return listener ?? (throw StateError('The welcome canvas is not visible'));
}

Future<void> _collectTimings(Directory output, GlobalKey boundary) async {
  final view = View.of(boundary.currentContext!);
  final timings = <ui.FrameTiming>[];
  final binding = SchedulerBinding.instance;
  void collect(List<ui.FrameTiming> frames) => timings.addAll(frames);
  final timer = Stopwatch()..start();
  binding.addTimingsCallback(collect);
  try {
    await Future<void>.delayed(
      WelcomeCanvas.cycleDuration + const Duration(seconds: 1),
    );
  } finally {
    binding.removeTimingsCallback(collect);
    timer.stop();
  }
  await File.fromUri(output.uri.resolve('frame-timings.json')).writeAsString(
    jsonEncode({
      'method':
          'SchedulerBinding.addTimingsCallback on standalone Windows runner',
      'duration_us': timer.elapsedMicroseconds,
      'physical_viewport': [view.physicalSize.width, view.physicalSize.height],
      'dpr': view.devicePixelRatio,
      'platform': Platform.operatingSystemVersion,
      'contains_image_captures': false,
      'frames': [
        for (final timing in timings)
          {
            'vsync_us': timing.timestampInMicroseconds(
              ui.FramePhase.vsyncStart,
            ),
            'build_us': timing.buildDuration.inMicroseconds,
            'raster_us': timing.rasterDuration.inMicroseconds,
            'total_us': timing.totalSpan.inMicroseconds,
          },
      ],
    }),
  );
}

Future<void> _recordFrames(
  Directory output,
  GlobalKey boundary, {
  required bool highQuality,
}) async {
  final frames = Directory.fromUri(output.uri.resolve('frames/'));
  await frames.create();
  final painter =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final timer = Stopwatch()..start();
  final manifest = <Map<String, Object>>[];
  final captureFor = WelcomeCanvas.cycleDuration;
  final interval = highQuality ? 30000 : 83333;

  while (timer.elapsed < captureFor) {
    await SchedulerBinding.instance.endOfFrame;
    final stamp = timer.elapsedMicroseconds;
    final image = await painter.toImage(pixelRatio: 1);
    try {
      final format = highQuality
          ? ui.ImageByteFormat.rawRgba
          : ui.ImageByteFormat.png;
      final data = (await image.toByteData(format: format))!;
      final extension = highQuality ? 'rgba' : 'png';
      final name =
          'frame-${manifest.length.toString().padLeft(4, '0')}.$extension';
      await File.fromUri(frames.uri.resolve(name)).writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      manifest.add({
        'file': name,
        'timestamp_us': stamp,
        'width': image.width,
        'height': image.height,
      });
    } finally {
      image.dispose();
    }
    final remaining = (stamp + interval) - timer.elapsedMicroseconds;
    if (remaining > 0) {
      await Future<void>.delayed(Duration(microseconds: remaining));
    }
  }
  await File.fromUri(output.uri.resolve('frames.json'))
      .writeAsString(jsonEncode(manifest));
}

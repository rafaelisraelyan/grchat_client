// Separate, non-shipping entrypoint. Uses the existing Atlas chat scene while
// a signed TLS client performs identical work in fresh Windows processes.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';

import '../../tool/redesign_demo.dart' show createDemoContainer;
import '../../tool/redesign_demo_data.dart';
import 'profile_transport.dart';
import 'windows_metrics.dart';

Future<T> _wait<T>(T? Function() find) async {
  for (var attempt = 0; attempt < 120; attempt++) {
    final value = find();
    if (value != null) return value;
    await Future<void>.delayed(const Duration(milliseconds: 35));
  }
  throw StateError('Scene missing');
}

class _Scene extends DemoConnection {
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type != 'history' || fields['channel_id'] != 'routes') {
      return super.request(type, reqId: reqId, fields: fields);
    }
    return {
      'messages': [
        if (fields['before_id'] == null)
          for (var i = 0; i < 50; i++)
            {
              'message_id': 'history-$i',
              'author_id': i.isEven ? 'lena' : DemoConnection.selfId,
              'author_nick': i.isEven ? 'Лена' : DemoConnection.selfName,
              'channel_id': 'routes',
              'kind': 'text',
              'text':
                  'Запись $i. Сверяем карту маршрута и место встречи перед выездом.',
              'created_at': DateTime.utc(2026, 12, 8, 9, i).toIso8601String(),
            },
      ],
    };
  }
}

ScrollPosition? _feed(GlobalKey key) {
  ScrollPosition? feed;
  void visit(Element element) {
    if (element case StatefulElement(state: final MessageListState state)) {
      final controller = state.widget.controller;
      if (controller != null && controller.hasClients) {
        final position = controller.position;
        if (position.hasContentDimensions &&
            position.maxScrollExtent > position.minScrollExtent) {
          feed = position;
        }
      }
      return;
    }
    element.visitChildElements(visit);
  }

  key.currentContext?.visitChildElements(visit);
  return feed;
}

Future<void> _scroll(ScrollPosition position, int legs) async {
  // An anchor correction can cancel animateTo early. Step through the same
  // distances on 45 distinct frames per leg in both implementations.
  final low = position.minScrollExtent;
  final high = position.maxScrollExtent;
  if (high <= low) throw StateError('Empty scroll range');
  for (var leg = 0; leg < legs; leg++) {
    for (var step = 1; step <= 45; step++) {
      final ratio = (leg.isEven ? step : 45 - step) / 45;
      position.jumpTo(
        (low + (high - low) * ratio).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await SchedulerBinding.instance.endOfFrame;
    }
  }
}

Future<Map<String, Object>> _measure(
  TransportProfile profile,
  ScrollPosition feed,
) async {
  final scheduler = SchedulerBinding.instance;
  final frames = <FrameTiming>[];
  void collect(List<FrameTiming> samples) => frames.addAll(samples);
  await _scroll(feed, 2);
  await Future<void>.delayed(const Duration(milliseconds: 1100));
  scheduler.addTimingsCallback(collect);
  final rss = [ProcessInfo.currentRss];
  final memory = Timer.periodic(const Duration(milliseconds: 20), (_) {
    rss.add(ProcessInfo.currentRss);
  });
  final start = processCpuUs();
  final firstFrame = Timeline.now;
  int? lastFrame;
  final timer = Stopwatch()..start();
  final traffic = <String, Object>{};
  try {
    await Future.wait([
      _scroll(feed, 4),
      profile.traffic().then((result) {
        traffic.addAll(result);
        traffic['network_us'] = timer.elapsedMicroseconds;
      }),
    ]);
    timer.stop();
    lastFrame = Timeline.now;
    traffic['duration_us'] = timer.elapsedMicroseconds;
    traffic['process_cpu_us'] = processCpuUs() - start;
    memory.cancel();
    rss.add(ProcessInfo.currentRss);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
  } finally {
    scheduler.removeTimingsCallback(collect);
    memory.cancel();
  }
  frames.removeWhere((f) {
    final at = f.timestampInMicroseconds(FramePhase.buildStart);
    return at < firstFrame || at > lastFrame!;
  });
  if (frames.length < 175) throw StateError('Insufficient FrameTiming samples');
  final ui = frames.map((f) => f.buildDuration.inMicroseconds).toList();
  final raster = frames.map((f) => f.rasterDuration.inMicroseconds).toList();
  final span = frames.map((f) => f.totalSpan.inMicroseconds).toList();
  return {
    ...traffic,
    ...await profile.validateAndMeasureCalls(),
    'scroll_extent': feed.maxScrollExtent - feed.minScrollExtent,
    'rss_samples_bytes': rss,
    'ui_us': ui,
    'raster_us': raster,
    'span_us': span,
    'ui_summary_us': distribution(ui),
    'raster_summary_us': distribution(raster),
    'span_summary_us': distribution(span),
  };
}

Future<void> main(List<String> args) async {
  if (!kProfileMode || !Platform.isWindows || args.length != 3) exit(64);
  final mode = args[0];
  final fixture = Directory(args[1]);
  final output = File(args[2]);
  if (!output.isAbsolute || !fixture.isAbsolute || await output.exists()) {
    exit(65);
  }
  await output.create(exclusive: true);
  final temporary = await Directory.systemTemp.createTemp('grchat-transport-');
  var phase = 'window';
  var uiErrors = 0;
  FlutterError.onError = (_) => uiErrors++;
  var result = 1;
  try {
    WidgetsFlutterBinding.ensureInitialized();
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    await windowManager.ensureInitialized();
    await windowManager.setTitle('GRChat · Native Core Profile');
    await windowManager.setSize(const Size(1280, 800));
    await windowManager.show(inactive: true);
    phase = 'scene';
    final demo = _Scene();
    final container = await createDemoContainer(
      demo,
      preferences: await loadAppearancePreferences(),
    );
    final root = GlobalKey();
    runApp(
      KeyedSubtree(
        key: root,
        child: UncontrolledProviderScope(
          container: container,
          child: const GrchatApp(enableDesktopIntegrations: false),
        ),
      ),
    );
    await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
    final workspace = container.read(homeStateProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 800));
    await workspace.openByKey('c:routes');
    await Future<void>.delayed(const Duration(milliseconds: 550));
    phase = 'feed';
    final position = await _wait(() => _feed(root));
    if (container.read(homeStateProvider).messages.length != 50) {
      throw StateError('Unexpected fixture history');
    }
    final view = View.of(root.currentContext!);
    phase = 'connect';
    final profile = await TransportProfile.open(mode, fixture, temporary);
    try {
      phase = 'measure';
      final records = await _measure(profile, position);
      if (uiErrors != 0) throw StateError('UI error');
      await output.writeAsString(
        jsonEncode({
          'mode': mode,
          'flutter': 'windows-profile',
          'dpr': view.devicePixelRatio,
          'width': view.physicalSize.width,
          'height': view.physicalSize.height,
          'ui_errors': uiErrors,
          ...records,
        }),
        flush: true,
      );
      result = 0;
    } finally {
      await profile.close();
      await demo.dispose();
    }
  } catch (error, stack) {
    // Emit only the class and a fixture-local line number. No user values,
    // paths, server payloads, tokens, mail codes or exception messages.
    await output.writeAsString(
      jsonEncode({
        'phase': phase,
        'failure': error.runtimeType.toString(),
        'ui_errors': uiErrors,
        'site': RegExp(r'(?:profile_transport|windows_profile)\.dart:\d+')
            .firstMatch(stack.toString())
            ?.group(0),
      }),
      flush: true,
    );
  } finally {
    await temporary.delete(recursive: true);
  }
  exit(result);
}

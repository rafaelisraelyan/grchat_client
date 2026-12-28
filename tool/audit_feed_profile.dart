import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/main.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/voice/voice_state.dart';

import 'redesign_demo.dart' show DemoCalls, DemoVoice;
import 'redesign_demo_data.dart';

/// Real native window, with no widget-test binding or image readback.
Future<void> main() async {
  const output = String.fromEnvironment('GRCHAT_ATLAS_FRAME_EVIDENCE');
  if (!kProfileMode || !Platform.isWindows || output.isEmpty) {
    throw UnsupportedError(
      'Atlas frame evidence requires a Windows Profile output path',
    );
  }
  WidgetsFlutterBinding.ensureInitialized();
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  await windowManager.ensureInitialized();
  await windowManager.setTitle('GRChat · Замер плавности');
  await windowManager.setSize(const Size(1280, 480));
  await windowManager.center();
  await windowManager.show();
  final data = DemoConnection();
  await data.seedMedia();
  final cache = await Directory.systemTemp.createTemp('grchat-atlas-frame-');
  final provider = ProviderContainer(
    overrides: [
      connectionProvider.overrideWithValue(data),
      callStateProvider.overrideWith(DemoCalls.new),
      voiceSessionProvider.overrideWith(DemoVoice.new),
      mediaDiskCacheProvider.overrideWithValue(
        MediaDiskCache(root: () async => cache),
      ),
    ],
  );
  provider
      .read(sessionProvider.notifier)
      .set(
        Session(
          userId: DemoConnection.selfId,
          nick: DemoConnection.selfName,
          token: 'local-demo',
        ),
      );
  final key = GlobalKey();
  runApp(
    RepaintBoundary(
      key: key,
      child: UncontrolledProviderScope(
        container: provider,
        child: const GrchatApp(enableDesktopIntegrations: false),
      ),
    ),
  );
  try {
    final home = await _waitFor(
      () => provider.read(homeStateProvider).myChannels.firstOrNull,
    );
    await provider
        .read(homeStateProvider.notifier)
        .selectStandaloneChannel(home);
    final position = await _waitFor(() => _feedPosition(key.currentContext));
    final layer = key.currentContext!.findRenderObject()!;
    final rows = <Map<String, Object>>[];
    final scheduler = SchedulerBinding.instance;

    for (var index = 0; index < 3; index++) {
      _invalidatePhysicalLayers(layer);
      await position.animateTo(
        position.maxScrollExtent,
        duration: const Duration(milliseconds: 450),
        curve: Curves.linear,
      );
      await position.animateTo(
        0,
        duration: const Duration(milliseconds: 450),
        curve: Curves.linear,
      );
      // Timings are batched by the engine; let the warmup batch drain first.
      await Future<void>.delayed(const Duration(milliseconds: 1250));
      final timings = <FrameTiming>[];
      void collect(List<FrameTiming> batch) => timings.addAll(batch);
      scheduler.addTimingsCallback(collect);
      try {
        for (var leg = 0; leg < 4; leg++) {
          await position.animateTo(
            leg.isEven ? position.maxScrollExtent : 0,
            duration: const Duration(milliseconds: 700),
            curve: Curves.linear,
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 1250));
      } finally {
        scheduler.removeTimingsCallback(collect);
      }
      if (timings.length < 45 ||
          timings.every((t) => t.rasterDuration.inMicroseconds <= 1)) {
        throw StateError(
          'Insufficient native raster timing data: ${timings.length} frames',
        );
      }
      rows.add({
        'pass': index + 1,
        'shadows': true,
        'frame_count': timings.length,
        'build_p95_us': _p95(timings.map((t) => t.buildDuration)),
        'raster_p95_us': _p95(timings.map((t) => t.rasterDuration)),
        'total_span_p95_us': _p95(timings.map((t) => t.totalSpan)),
        'raster_over_16_7ms': timings
            .where((t) => t.rasterDuration.inMicroseconds > 16667)
            .length,
        'ui_samples_us': [
          for (final t in timings) t.buildDuration.inMicroseconds,
        ],
        'span_samples_us': [
          for (final t in timings) t.totalSpan.inMicroseconds,
        ],
        'raster_samples_us': [
          for (final t in timings) t.rasterDuration.inMicroseconds,
        ],
      });
    }
    final view = View.of(key.currentContext!);
    final file = File(output);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'method': 'SchedulerBinding.addTimingsCallback in a visible Windows Profile application',
        'viewport_px': [view.physicalSize.width, view.physicalSize.height],
        'dpr': view.devicePixelRatio,
        'scroll_extent_dp': position.maxScrollExtent,
        'passes': rows,
      }),
    );
  } finally {
    await data.dispose();
  }
  exit(0);
}

Future<T> _waitFor<T>(T? Function() find) async {
  for (var index = 0; index < 60; index++) {
    final result = find();
    if (result != null) return result;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('Viewport or synthetic feed did not become ready');
}

ScrollPosition? _feedPosition(BuildContext? context) {
  ScrollPosition? result;
  void visit(Element element, bool inChatView) {
    final inChat = inChatView || element.widget is ChatView;
    if (inChat &&
        element is StatefulElement &&
        element.state is ScrollableState) {
      final position = (element.state as ScrollableState).position;
      if (position.hasContentDimensions &&
          position.axis == Axis.vertical &&
          position.maxScrollExtent > 30) {
        result = position;
      }
    }
    if (result == null) {
      element.visitChildren((child) => visit(child, inChat));
    }
  }

  context?.visitChildElements((element) => visit(element, false));
  return result;
}

void _invalidatePhysicalLayers(RenderObject object) {
  if (object is RenderPhysicalShape || object is RenderPhysicalModel) {
    object.markNeedsPaint();
  }
  object.visitChildren(_invalidatePhysicalLayers);
}

int _p95(Iterable<Duration> timings) {
  final sorted = timings.map((t) => t.inMicroseconds).toList()..sort();
  return sorted[((sorted.length - 1) * .95).round()];
}

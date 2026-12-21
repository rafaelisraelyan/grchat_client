// Flutter Windows Profile. Synthetic data only, no network or media devices.
// Pass a new output file. The optional second argument --model-resumed
// explicitly models a foreground frame on a hidden test runner. It does
// not exercise real focus transitions or modify production code.
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase;

import 'package:flutter/material.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/chat/widgets/history_motion.dart';
import 'package:grchat_client/src/chat/widgets/reaction_motion.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'atlas4_scene.dart';

Future<void> main(List<String> args) async {
  final modeled = args.length == 2 && args.last == '--model-resumed';
  final file = File(modeled ? args.first : args.single);
  if (file.existsSync()) throw StateError('Expected a new output file');
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  await windowManager.setSize(const Size(1120, 760));
  SharedPreferences.setMockInitialValues({});
  final app = motionContainer();
  final root = GlobalKey();
  final errors = <String>[];
  FlutterError.onError = (error) {
    if (errors.length < 8) errors.add(error.exceptionAsString());
  };
  final frames = <List<int>>[];
  final intervals = <(String, int, int)>[];
  final particles = <int>[];
  binding.addTimingsCallback((batch) {
    for (final f in batch) {
      frames.add([
        f.timestampInMicroseconds(FramePhase.buildStart),
        f.buildDuration.inMicroseconds,
        f.rasterDuration.inMicroseconds,
        f.totalSpan.inMicroseconds,
      ]);
    }
  });
  runApp(motionScene(app, boundary: root));
  await binding.waitUntilFirstFrameRasterized;
  final view = binding.platformDispatcher.views.first;
  final home = app.read(homeStateProvider.notifier) as MotionInbox;
  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
  Element locate(bool Function(Element) match) {
    Element? result;
    void visit(Element e) {
      if (match(e)) {
        result = e;
        return;
      }
      if (result == null) e.visitChildren(visit);
    }

    root.currentContext!.visitChildElements(visit);
    return result!;
  }

  Future<void> observe(
    int round,
    String step,
    int ms,
    VoidCallback action,
  ) async {
    final start = Timeline.now;
    action();
    await wait(ms);
    if (round > 0) intervals.add((step, start, Timeline.now));
  }

  await wait(800);
  Future<Map<String, Object?>> windowState() async => {
    'lifecycle': binding.lifecycleState?.name,
    'focused': await windowManager.isFocused(),
    'visible': await windowManager.isVisible(),
    'minimized': await windowManager.isMinimized(),
    'disabled':
        binding.platformDispatcher.accessibilityFeatures.disableAnimations,
  };
  final initial = await windowState();
  if (modeled) {
    // Limit this timing fixture to an isolated, hidden and as-yet unbound
    // window. The production motion gates still run on the real code path.
    if (initial['visible'] != false ||
        binding.lifecycleState != null ||
        binding.platformDispatcher.accessibilityFeatures.disableAnimations) {
      throw StateError(
        'Expected an unbound hidden test window with motion enabled',
      );
    }
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await binding.endOfFrame;
  }

  try {
    for (int i = 0; i < 6; i++) {
      final id = 'own$i';
      final other = 'remote$i';
      await observe(
        i,
        'send',
        480,
        () => home.append(id, 'Встречаемся у маяка', local: true),
      );
      await observe(
        i,
        'incoming',
        270,
        () => home.append(other, 'До встречи!'),
      );
      final anchor = locate(
        (e) =>
            e.widget is ReactionLabel &&
            (e.widget as ReactionLabel).id == 'plan',
      );
      await observe(i, 'reaction', 910, () {
        final effect = ReactionStage.prepare(
          anchor,
          'plan',
          PostReaction.fire,
          remove: false,
        );
        if (effect == null) throw StateError('Disabled animations');
        effect();
      });
      await observe(i, 'delete', 1010, () {
        home.delete(id);
        final area =
            locate((e) => e.widget is HistoryMotion) as StatefulElement;
        particles.add((area.state as HistoryMotionState).particleCount);
      });
      await observe(i, 'cleanup', 1010, () => home.delete(other));
    }
  } on Object catch (error) {
    errors.add(error.toString());
  }
  await wait(1250);
  final groups = <String, Object>{};
  for (final step in intervals.map((item) => item.$1).toSet()) {
    final bins = intervals.where((i) => i.$1 == step);
    final points = frames
        .where((f) => bins.any((i) => f[0] >= i.$2 && f[0] < i.$3))
        .toList();
    if (points.isEmpty) {
      errors.add('No timings for $step');
      continue;
    }
    int p95(int column) {
      final values = points.map((f) => f[column]).toList()..sort();
      return values[(values.length * .95).ceil() - 1];
    }

    groups[step] = {
      'n': points.length,
      'buildUs95': p95(1),
      'rasterUs95': p95(2),
      'totalSpanUs95': p95(3),
      'over16667us': points.where((f) => f[1] > 16667 || f[2] > 16667).length,
      'overDisplayBudget': points
          .where(
            (f) =>
                f[1] > 1000000 / view.display.refreshRate ||
                f[2] > 1000000 / view.display.refreshRate,
          )
          .length,
    };
  }
  if (particles.length != 6 || particles.any((n) => n <= 0 || n > 4600)) {
    errors.add('Missing visible deletion');
  }
  await file.create(exclusive: true);
  await file.writeAsString(
    jsonEncode({
      'fixture': 'synthetic motion',
      'modeledForeground': modeled,
      'startWindow': initial,
      'endWindow': await windowState(),
      'warmup': 1,
      'measured': 5,
      'hz': view.display.refreshRate,
      'dpr': view.devicePixelRatio,
      'px': [view.physicalSize.width, view.physicalSize.height],
      'particles': particles,
      'groups': groups,
      'errors': errors,
      'intervals': [
        for (final (step, start, end) in intervals) [step, start, end],
      ],
      'frames': frames,
    }),
    flush: true,
  );
  exit(errors.isEmpty ? 0 : 1);
}

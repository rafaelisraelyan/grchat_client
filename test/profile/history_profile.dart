// Windows Profile, synthetic messages only. The optional fourth argument
// 'r323' reproduces the historical 60 ms inter-page cadence for comparisons.
// The default measures a fresh page per rendered frame, without that delay.
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import '../../tool/redesign_demo.dart';
import '../../tool/redesign_demo_data.dart';

class _HistoryConnection extends DemoConnection {
  _HistoryConnection(int count, bool single)
    : rows = [
        for (var i = 0; i < count; i++)
          {
            'message_id': 'history-$i',
            'author_id': single || i.isEven ? 'lena' : DemoConnection.selfId,
            'author_nick': single || i.isEven
                ? 'Лена'
                : DemoConnection.selfName,
            'channel_id': 'routes',
            'kind': 'text',
            'text':
                'Запись $i. Сверяем карту маршрута и место встречи перед выездом.',
            'created_at': DateTime.utc(2026, 12, 8, 9, i).toIso8601String(),
          },
      ];

  final List<Map<String, dynamic>> rows;
  final reads = <int>[];

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type != 'history' || fields['channel_id'] != 'routes') {
      return super.request(type, reqId: reqId, fields: fields);
    }
    final timer = Stopwatch()..start();
    final before = fields['before_id'] as String?;
    final end = before == null ? rows.length : int.parse(before.substring(8));
    final limit = fields['limit'] as int;
    final messages = rows.sublist((end - limit).clamp(0, end), end);
    reads.add(timer.elapsedMicroseconds);
    return {'messages': messages};
  }
}

Future<void> main(List<String> args) async {
  if (!const bool.fromEnvironment('GRCHAT_ATLAS31_DEMO') ||
      args.length < 3 ||
      !{'single', 'mixed'}.contains(args[2])) {
    throw ArgumentError(
      'Expected demo mode and <output.json> <count> single|mixed [r323]',
    );
  }
  final output = File(args[0]);
  final count = int.parse(args[1]);
  if (count < 1000 || count > 100000 || count % 50 != 0) {
    throw ArgumentError('Expected a multiple of 50 from 1000 to 100000');
  }
  final legacy = args.length == 4 && args.last == 'r323';
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final errors = <String>[];
  FlutterError.onError = (error) {
    if (errors.length < 10) errors.add(error.exceptionAsString());
  };
  await windowManager.ensureInitialized();
  await windowManager.setSize(const Size(1480, 940));
  SharedPreferences.setMockInitialValues({});
  final data = _HistoryConnection(count, args[2] == 'single');
  final container = await createDemoContainer(
    data,
    preferences: await loadAppearancePreferences(),
  );
  final timings = <List<int>>[];
  final marks = <String, int>{};
  final appendUs = <int>[];
  final details = <String, Object>{};
  final root = GlobalKey();
  void mark(String phase) => marks[phase] = Timeline.now;
  binding.addTimingsCallback((batch) {
    for (final t in batch) {
      timings.add([
        t.timestampInMicroseconds(FramePhase.buildStart),
        t.buildDuration.inMicroseconds,
        t.rasterDuration.inMicroseconds,
        t.totalSpan.inMicroseconds,
      ]);
    }
  });
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: KeyedSubtree(
        key: root,
        child: const GrchatApp(enableDesktopIntegrations: false),
      ),
    ),
  );
  await binding.waitUntilFirstFrameRasterized;
  final view = binding.platformDispatcher.views.first;
  final home = container.read(homeStateProvider.notifier);
  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
  MessageListState findList() {
    MessageListState? list;
    void visit(Element e) {
      if (e is StatefulElement && e.state is MessageListState) {
        list = e.state as MessageListState;
        return;
      }
      e.visitChildren(visit);
    }

    visit(root.currentContext! as Element);
    return list ?? (throw StateError('Expected the channel history'));
  }

  try {
    await wait(800);
    mark('historyLoad');
    await home.openByKey('c:routes');
    await wait(550);
    final list = findList();
    final position = list.widget.controller!.position;
    details['initialExtentAfter'] = position.extentAfter;
    for (var i = 1; i < count ~/ 50; i++) {
      final timer = Stopwatch()..start();
      final added = await home.loadOlder();
      appendUs.add(timer.elapsedMicroseconds);
      if (added != 50) throw StateError('Page $i contained $added messages');
      if (legacy) {
        await wait(60);
      } else {
        await binding.endOfFrame;
      }
    }
    mark('pagesDone');
    await wait(500);
    final messages = container.read(homeStateProvider).messages;
    if (messages.length != count ||
        messages.first.id != 'history-0' ||
        messages.last.id != 'history-${count - 1}') {
      throw StateError('History order or length changed');
    }
    details['rows'] = messages.length;
    details['extentAfter'] = position.extentAfter;
    details['loadedRss'] = ProcessInfo.currentRss;
    position.pointerScroll(
      position.extentBefore > position.extentAfter ? -900 : 900,
    );
    await wait(350);
    final start = position.pixels;
    final begin = position.minScrollExtent;
    final end = position.maxScrollExtent;
    final dest = (start + (start > (begin + end) / 2 ? -16000 : 16000)).clamp(
      begin,
      end,
    );
    details['extent'] = end - begin;
    mark('history');
    for (final direction in [1, -1]) {
      for (var i = 0; i < 80; i++) {
        position.pointerScroll((dest - start) / 80 * direction);
        await wait(16);
      }
      if (direction == 1) details['distance'] = (position.pixels - start).abs();
    }
    await wait(150);
    mark('idle');
    await wait(1400);
  } catch (error, stack) {
    errors.add('$error\n$stack');
  }
  output.writeAsStringSync(
    jsonEncode({
      'fixture': 'local-synthetic',
      'authors': args[2],
      'cadence': legacy ? 'r323' : 'nextFrame',
      'hz': view.display.refreshRate,
      'dpr': view.devicePixelRatio,
      'size': [view.physicalSize.width, view.physicalSize.height],
      'frames': timings,
      'marks': marks,
      'localReadUs': data.reads,
      'loadOlderUs': appendUs,
      'details': details,
      'errors': errors,
    }),
  );
  exit(errors.isEmpty ? 0 : 1);
}

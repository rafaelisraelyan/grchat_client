import 'package:grchat_client/src/media/media_capture_video.dart'
    show cameraPhaseProbe;
import 'package:grchat_client/src/chat/widgets/media_composer.dart'
    show captureArcProbe;

import 'dart:convert';
import 'dart:math' as math;

import 'package:grchat_client/src/media/media_playback.dart';

import 'dart:developer' show Timeline;
import 'dart:ui' show FramePhase;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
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

import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/chat/widgets/media_composer_timeline.dart';

const _output = String.fromEnvironment('GRCHAT_ATLAS31_PROFILE');
const _revision = String.fromEnvironment('GRCHAT_ATLAS31_REVISION');
const _wide = Size(1280, 800);

Future<void> main(List<String> args) async {
  if (!kProfileMode ||
      !Platform.isWindows ||
      _output.isEmpty ||
      _revision.isEmpty) {
    throw UnsupportedError(
      'Windows Flutter Profile with an evidence path and input digest is required',
    );
  }
  WidgetsFlutterBinding.ensureInitialized();
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  await windowManager.ensureInitialized();
  await windowManager.setTitle('GRChat · Atlas Profile');
  await windowManager.setSize(_wide);
  await windowManager.show(inactive: true);
  final connection = DemoConnection();
  await connection.seedMedia();
  connection.extendPublicationFixture();
  final temporary = await Directory.systemTemp.createTemp(
    'grchat-atlas31-profile-',
  );
  final provider = ProviderContainer(
    overrides: [
      connectionProvider.overrideWithValue(connection),
      callStateProvider.overrideWith(DemoCalls.new),
      voiceSessionProvider.overrideWith(DemoVoice.new),
      mediaDiskCacheProvider.overrideWithValue(
        MediaDiskCache(root: () async => temporary),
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
  final root = GlobalKey();
  runApp(
    KeyedSubtree(
      key: root,
      child: UncontrolledProviderScope(
        container: provider,
        child: const GrchatApp(enableDesktopIntegrations: false),
      ),
    ),
  );
  final records = <String, Object>{};
  try {
    final workspace = provider.read(homeStateProvider.notifier);
    final fixture = await _await(() {
      final value = provider.read(homeStateProvider);
      return value.communities.isNotEmpty && value.myChannels.isNotEmpty
          ? value
          : null;
    });
    final first = fixture.communities.first;
    final channel = first.channels.firstWhere(
      (channel) => channel.type == 'text',
    );
    final harness = _NativeActions(await _await(() => root.currentContext));
    await workspace.selectChannel(first, channel);
    await _settle();
    if (!harness.root.mounted) throw StateError('The workspace was closed');
    final view = View.of(harness.root);
    final viewport = [
      view.physicalSize.width.round(),
      view.physicalSize.height.round(),
    ];
    final ratio = view.devicePixelRatio;
    final part = const bool.fromEnvironment('GRCHAT_PAUSE_TRACE')
        ? 'interaction'
        : (args.isEmpty ? 'all' : args.first);
    if (part == 'interaction') {
      await workspace.selectDm(fixture.dms.first);
      await _settle();
      final position = await _await(harness.feed);
      Element? control(String name) =>
          harness._find((w) => w.key == ValueKey(name));
      records['mediaScroll'] = await _repeat(
        prepare: () => _scroll(position, legs: 2),
        action: () => _scroll(position, legs: 4),
      );
      records['viewer'] = await _repeat(
        prepare: () async {
          position.jumpTo(position.maxScrollExtent);
          await _settle();
        },
        action: () async {
          _stamp('open');
          harness.tap(await _await(() => control('open.scenic')));
          final play = await _await(() => control('viewer.play'));
          _stamp('ready');
          await _settle();
          harness.tap(play);
          await _settle();
          harness.tap(await _await(() => control('viewer.seek')));
          _stamp('seek');
          await _settle();
          harness.tap(await _await(() => control('viewer.close')));
          await _settle();
          _stamp('closed');
        },
      );
      final room = first.channels.firstWhere((v) => v.id == 'materials');
      await workspace.selectChannel(first, room);
      await _settle();
      final note = provider.read(homeStateProvider).messages.last;
      final player = provider.read(mediaPlaybackProvider.notifier);
      records['timeline'] = await _repeat(
        prepare: () async {
          if (provider.read(mediaPlaybackProvider).id != note.id) {
            await player.toggle(note);
            await player.pause();
          }
          await _settle();
        },
        action: () async {
          final element = await _await(() => control('timeline.ring'));
          final box = element.findRenderObject()! as RenderBox;
          final center = box.localToGlobal(box.size.center(Offset.zero));
          final r = box.size.width / 2 - 10;
          final pointer = ++harness._pointer;
          if (!harness.root.mounted) throw StateError('Window closed');
          final id = View.of(harness.root).viewId;
          final binding = GestureBinding.instance;
          Offset at(double a) => center + Offset(math.sin(a), -math.cos(a)) * r;
          binding.handlePointerEvent(
            PointerDownEvent(pointer: pointer, viewId: id, position: at(.3)),
          );
          for (var i = 1; i <= 88; i++) {
            binding.handlePointerEvent(
              PointerMoveEvent(
                pointer: pointer,
                viewId: id,
                position: at(.3 + i * .06),
                delta: at(.3 + i * .06) - at(.3 + (i - 1) * .06),
              ),
            );
            await Future<void>.delayed(const Duration(milliseconds: 15));
          }
          binding.handlePointerEvent(
            PointerUpEvent(
              pointer: pointer,
              viewId: id,
              position: at(.3 + 88 * .06),
            ),
          );
          await _settle();
          if (provider.read(mediaPlaybackProvider).position.inMilliseconds <
              1500) {
            throw StateError('Ring seek missing');
          }
        },
      );
      await player.stop();
    }

    if (part == 'all' || part == 'resize') {
      await harness.tapText('Лагерь');
      await _settle();
      records['resize'] = await _repeat(
        prepare: () async {
          await windowManager.setSize(_wide);
          await _settle();
          final button = harness.icon('Участники');
          if (button != null && harness.icon('Закрыть панель') == null) {
            harness.tap(button);
            await _settle();
          }
        },
        action: () async {
          for (final width in const [
            1220,
            1150,
            1040,
            925,
            860,
            760,
            680,
            760,
            860,
            925,
            1040,
            1150,
            1220,
            1280,
          ]) {
            _stamp("size-$width");
            await windowManager.setSize(
              Size(width.toDouble(), width < 900 ? 650 : 800),
            );
            _stamp("returned");
            await Future<void>.delayed(const Duration(milliseconds: 45));
          }
        },
      );
    }
    if (part == 'all' || part == 'feed' || part == 'search') {
      await windowManager.setSize(_wide);
      await workspace.selectStandaloneChannel(fixture.myChannels.single);
      await _settle();
    }
    if (part == 'all' || part == 'feed') {
      final position = await _await(harness.feed);
      records['feed'] = await _repeat(
        prepare: () => _scroll(position, legs: 2),
        action: () => _scroll(position, legs: 4),
      );
    }
    if (part == 'all' || part == 'search') {
      ScrollPosition? results;
      records['search'] = await _repeat(
        prepare: () async {
          await harness.tapText('Перейти · Ctrl+K');
          results = await _await(harness.searchResults);
          await _scroll(results!, legs: 2);
        },
        action: () async {
          await _scroll(results!, legs: 4);
          await harness.tapText('Отмена');
          await _settle();
        },
      );
    }
    if (part == 'all') {
      for (final scenario in ['collections', 'home', 'context']) {
        records[scenario] = await _repeat(
          prepare: () async {
            final back = harness.icon('Вернуться к переписке');
            if (back != null) {
              harness.tap(back);
              await _settle();
            }
            await harness.tapText('Личные');
          },
          action: () async {
            if (scenario == 'context') {
              final input = await _await(
                () => harness._find(
                  (w) => w.key == const ValueKey('scope.input'),
                ),
              );
              harness.tap(input);
              await _settle();
              final field = input.widget as TextField;
              for (final value in ['Л', 'Ле', 'Лен']) {
                field.controller!.text = value;
                field.onChanged!(value);
                await Future<void>.delayed(const Duration(milliseconds: 90));
              }
              final clear = await _await(() => harness.icon('Очистить поиск'));
              harness.tap(clear);
              await _settle();
            } else {
              await harness.tapText('Все');
              if (scenario == 'collections') await harness.tapText('Личные');
            }
          },
        );
      }
    }
    if (const bool.fromEnvironment('GRCHAT_PROFILE_CAPTURE')) {
      await workspace.selectDm(fixture.dms.first);
      await _settle();
      final scope = provider.read(homeStateProvider).scope!.key;
      final capture = provider.read(mediaCaptureProvider.notifier);
      final cadence = <Object>[];
      for (final video in [false, true]) {
        final clock = Stopwatch();
        final samples = <int>[];
        final arc = <int>[];
        cameraPhaseProbe = _stamp;
        captureArcProbe = (at) => arc.add(at);
        final paints = <int>[];
        try {
          records[video ? 'video' : 'waveform'] = await _repeat(
            prepare: () async {
              if (video) {
                final cameras = await capture.videoCameras();
                await capture.startVideo(scope, cameraId: cameras.first.id);
              } else {
                await capture.startVoice(scope);
              }
              final take = provider.read(mediaCaptureProvider);
              if (take.phase != MediaCapturePhase.recording) {
                throw StateError(take.error ?? 'Capture not started');
              }
            },
            action: () async {
              clock
                ..reset()
                ..start();
              samples.clear();
              arc.clear();
              paints.clear();
              waveformPaintProbe = (at) {
                paints.add(clock.elapsedMicroseconds);
                if (samples.lastOrNull != at) samples.add(at);
              };
              await Future<void>.delayed(const Duration(milliseconds: 1550));
              waveformPaintProbe = null;
              if (video) {
                cadence.add({
                  'arc_us': [...arc],
                });
                if (const bool.fromEnvironment('GRCHAT_PAUSE_TRACE')) {
                  _stamp('pause');
                  await capture.pause();
                  _stamp('paused');
                  await _settle();
                  _stamp('resume');
                  await capture.resume();
                  _stamp('resumed');
                  await _settle();
                }
              }
              if (!video) {
                cadence.add({
                  'samples_us': [...samples],
                  'paints_us': [...paints],
                });
                await capture.pause();
                await _settle();
                await capture.resume();
              }
              _stamp('to940');
              await windowManager.setSize(const Size(940, 720));
              _stamp('940done');
              await _settle();
              _stamp('to1280');
              await windowManager.setSize(_wide);
              _stamp('1280done');
              await Future<void>.delayed(const Duration(milliseconds: 800));
              _stamp("cancel");
              await capture.cancel();
              _stamp("cancelled");
            },
          );
        } finally {
          waveformPaintProbe = null;
          captureArcProbe = null;
          cameraPhaseProbe = null;
          _stamp("cancel");
          await capture.cancel();
          _stamp("cancelled");
        }
      }
      records['cadence'] = cadence;
    }
    final destination = File(_output);
    await destination.parent.create(recursive: true);
    await destination.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'method':
            'Visible Windows Flutter Profile and SchedulerBinding FrameTiming',
        'revision': _revision,
        'dpr': ratio,
        'viewport_px': viewport,
        'theme': 'atlas',
        'passes': records,
      }),
    );
  } finally {
    await connection.dispose();
  }
  exit(0);
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 300));

Future<T> _await<T>(T? Function() find) async {
  for (var attempt = 0; attempt < 120; attempt++) {
    final value = find();
    if (value != null) return value;
    await Future<void>.delayed(const Duration(milliseconds: 35));
  }
  throw StateError('Expected native scene was not rendered');
}

Future<void> _scroll(ScrollPosition position, {required int legs}) async {
  for (var leg = 0; leg < legs; leg++) {
    await position.animateTo(
      leg.isEven ? position.maxScrollExtent : position.minScrollExtent,
      duration: const Duration(milliseconds: 450),
      curve: Curves.linear,
    );
  }
}

final _events = <List<Object>>[];
void _stamp(String name) =>
    _events.add([Timeline.now, name, ProcessInfo.currentRss]);
Future<List<Map<String, Object>>> _repeat({
  required Future<void> Function() prepare,
  required Future<void> Function() action,
}) async {
  final evidence = <Map<String, Object>>[];
  final scheduler = SchedulerBinding.instance;
  for (var pass = 1; pass <= 3; pass++) {
    await prepare();
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final frames = <FrameTiming>[];
    void collect(List<FrameTiming> readings) => frames.addAll(readings);
    scheduler.addTimingsCallback(collect);
    try {
      _events.clear();
      _stamp('start');
      await action();
      _stamp('end');
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    } finally {
      scheduler.removeTimingsCallback(collect);
    }
    if (frames.length < 20) {
      throw StateError('Insufficient FrameTiming samples: ${frames.length}');
    }
    evidence.add({
      'pass': pass,
      'frame_count': frames.length,
      'events': [..._events],
      'phases': [
        for (final f in frames)
          [for (final p in FramePhase.values) f.timestampInMicroseconds(p)],
      ],
      'ui_samples_us': [
        for (final frame in frames) frame.buildDuration.inMicroseconds,
      ],
      'raster_samples_us': [
        for (final frame in frames) frame.rasterDuration.inMicroseconds,
      ],
      'span_samples_us': [
        for (final frame in frames) frame.totalSpan.inMicroseconds,
      ],
    });
  }
  return evidence;
}

class _NativeActions {
  _NativeActions(this.root);

  final BuildContext root;
  int _pointer = 700;

  Element? _find(bool Function(Widget) match, [Element? start]) {
    Element? found;
    void visit(Element element) {
      if (found != null ||
          element.widget is Offstage && (element.widget as Offstage).offstage) {
        return;
      }
      if (match(element.widget)) {
        found = element;
        return;
      }
      element.visitChildElements(visit);
    }

    visit(start ?? root as Element);
    return found;
  }

  Element? icon(String name) =>
      _find((widget) => widget is IconButton && widget.tooltip == name);

  Future<void> tapText(String label) async {
    final target = await _await(
      () => _find((widget) => widget is Text && widget.data == label),
    );
    tap(target);
    await _settle();
  }

  void tap(Element target) {
    final box = target.findRenderObject()! as RenderBox;
    final point = box.localToGlobal(box.size.center(Offset.zero));
    final pointer = ++_pointer;
    final viewId = View.of(root).viewId;
    GestureBinding.instance.handlePointerEvent(
      PointerDownEvent(pointer: pointer, position: point, viewId: viewId),
    );
    GestureBinding.instance.handlePointerEvent(
      PointerUpEvent(pointer: pointer, position: point, viewId: viewId),
    );
  }

  ScrollPosition? feed() {
    final chat = _find((widget) => widget is ChatView);
    if (chat == null) return null;
    return _scrollPosition(chat);
  }

  ScrollPosition? searchResults() {
    final dialog = _find(
      (widget) => widget.key == const ValueKey('search.palette'),
    );
    return dialog == null ? null : _scrollPosition(dialog);
  }

  ScrollPosition? _scrollPosition(Element area) {
    ScrollPosition? largest;
    void visit(Element element) {
      if (element case StatefulElement(state: final ScrollableState state)) {
        final position = state.position;
        if (position.hasContentDimensions &&
            position.maxScrollExtent > (largest?.maxScrollExtent ?? 0)) {
          largest = position;
        }
      }
      element.visitChildElements(visit);
    }

    visit(area);
    return largest;
  }
}

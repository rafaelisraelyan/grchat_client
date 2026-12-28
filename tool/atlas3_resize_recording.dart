import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/main.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/widgets/post_comments.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';

import 'redesign_demo_data.dart';

const _output = String.fromEnvironment('GRCHAT_ATLAS3_RESIZE_RECORDING');
const _wide = Size(1280, 680);
const _compact = Size(680, 510);

Future<void> main() async {
  if (!Platform.isWindows || _output.isEmpty) {
    throw UnsupportedError(
      'Atlas resize recording requires Windows and an output path',
    );
  }
  WidgetsFlutterBinding.ensureInitialized();
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  await windowManager.ensureInitialized();
  await windowManager.setTitle('GRChat · Atlas synthetic resize');
  await windowManager.setIgnoreMouseEvents(true);
  await windowManager.setSize(_wide);
  await windowManager.show(inactive: true);

  final connection = DemoConnection();
  await connection.seedMedia();
  final cache = await Directory.systemTemp.createTemp('grchat-atlas3-resize-');
  final provider = ProviderContainer(
    overrides: [
      connectionProvider.overrideWithValue(connection),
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
  final root = GlobalKey();
  runApp(
    RepaintBoundary(
      key: root,
      child: UncontrolledProviderScope(
        container: provider,
        child: const GrchatApp(enableDesktopIntegrations: false),
      ),
    ),
  );
  final recorder = _Recorder(root);
  try {
    await _wait(() => root.currentContext);
    final data = await _wait(() {
      final home = provider.read(homeStateProvider);
      return home.myChannels.isNotEmpty && home.dms.isNotEmpty ? home : null;
    });
    final actions = provider.read(homeStateProvider.notifier);
    await actions.selectStandaloneChannel(data.myChannels.single);
    final comments = await _wait(
      () => recorder.find(
        (widget) => widget is Text && widget.data == 'Комментарии 2',
      ),
    );
    await recorder.tap(comments);
    bool matchesPost(Widget widget) =>
        widget is PostDiscussionPane &&
        widget.postText.startsWith('Северный берег');
    await _wait(() => recorder.find(matchesPost));
    await Future<void>.delayed(const Duration(milliseconds: 320));
    void checkDiscussion() {
      if (recorder.find(matchesPost) == null) {
        throw StateError(
          'Selected publication and thread must survive the resize',
        );
      }
    }

    await recorder.sweep(
      'discussion-slow',
      _wide,
      _compact,
      18,
      90,
      checkDiscussion,
    );
    await _wait(
      () => recorder.find(
        (widget) =>
            widget is IconButton && widget.tooltip == 'Вернуться к ленте',
      ),
    );
    await recorder.sweep(
      'discussion-fast',
      _compact,
      _wide,
      9,
      12,
      checkDiscussion,
    );
    await _wait(
      () => recorder.find(
        (widget) =>
            widget is IconButton && widget.tooltip == 'Закрыть обсуждение',
      ),
    );
    recorder.writeLog();
    await actions.selectDm(data.dms.first);
    await SchedulerBinding.instance.endOfFrame;
    await _wait(
      () => recorder.find((widget) => widget is PostDiscussionPane) == null
          ? true
          : null,
    );
    final input = await _wait(
      () => recorder.find(
        (widget) =>
            widget is TextField && widget.key != const ValueKey('scope.input'),
      ),
    );
    const draft = 'Черновик Atlas · северный маршрут';
    (input.widget as TextField).controller!.text = draft;
    await recorder.sweep('dm-resize', _wide, const Size(560, 480), 11, 45, () {
      final field = recorder.find(
        (widget) =>
            widget is TextField && widget.key != const ValueKey('scope.input'),
      );
      if ((field?.widget as TextField?)?.controller?.text != draft) {
        throw StateError('The selected chat lost its draft');
      }
    });
    recorder.writeLog(requireCoverage: true);
  } catch (error, stack) {
    File.fromUri(
      Directory(_output).absolute.uri.resolve('native-resize-failure.txt'),
    ).writeAsStringSync('$error\n$stack\n');
    exit(1);
  } finally {
    provider.dispose();
    await connection.dispose();
  }
  exit(0);
}

Future<T> _wait<T>(T? Function() find) async {
  for (var attempt = 0; attempt < 80; attempt++) {
    final found = find();
    if (found != null) return found;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  throw StateError('Expected window state did not become ready');
}

class _Recorder {
  _Recorder(this.root);

  final GlobalKey root;
  final _clock = Stopwatch()..start();
  final _frames = <Map<String, Object>>[];
  Size get _viewport => View.of(root.currentContext!).physicalSize;

  Element? find(bool Function(Widget) match) {
    Element? found;
    void visit(Element e) {
      if (found != null) return;
      if (match(e.widget)) {
        found = e;
        return;
      }
      e.visitChildren(visit);
    }

    (root.currentContext! as Element).visitChildren(visit);
    return found;
  }

  Future<void> tap(Element element) async {
    await Scrollable.ensureVisible(element, alignment: .85);
    await SchedulerBinding.instance.endOfFrame;
    final box = element.findRenderObject()! as RenderBox;
    final view = View.of(element);
    final point = box.localToGlobal(box.size.center(Offset.zero));
    GestureBinding.instance.handlePointerEvent(
      PointerDownEvent(
        pointer: 1,
        position: point,
        kind: PointerDeviceKind.mouse,
        viewId: view.viewId,
      ),
    );
    GestureBinding.instance.handlePointerEvent(
      PointerUpEvent(
        pointer: 1,
        position: point,
        kind: PointerDeviceKind.mouse,
        viewId: view.viewId,
      ),
    );
  }

  Future<void> sweep(
    String scene,
    Size start,
    Size end,
    int steps,
    int pauseMs,
    void Function() verify,
  ) async {
    final folder = Directory.fromUri(
      Directory(_output).absolute.uri.resolve('$scene/'),
    )..createSync(recursive: true);
    for (var index = 0; index <= steps; index++) {
      final size = Size.lerp(start, end, index / steps)!;
      final previous = _viewport;
      await windowManager.setSize(size);
      if (index != 0) {
        // Windows can coalesce a size request while switching monitor bounds.
        // Only record real, distinct client sizes.
        for (var attempt = 0; attempt < 3 && _viewport == previous; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 55));
          if (_viewport == previous) await windowManager.setSize(size);
        }
        if (_viewport == previous && index < steps) continue;
        await _wait(() => _viewport == previous ? null : true);
      }
      await Future<void>.delayed(Duration(milliseconds: pauseMs));
      await SchedulerBinding.instance.endOfFrame;
      verify();
      final context = root.currentContext!;
      if (!context.mounted) throw StateError('Resize surface was unmounted');
      final view = View.of(context);
      final dpi = view.devicePixelRatio;
      final actual = view.physicalSize;
      final layer = context.findRenderObject()! as RenderRepaintBoundary;
      final image = await layer.toImage(pixelRatio: dpi);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final at = _clock.elapsedMilliseconds;
      final serial = index.toString().padLeft(3, '0');
      final width = image.width;
      final height = image.height;
      final name =
          '$serial-$at-'
          '$width'
          'x$height.png';
      await File.fromUri(folder.uri.resolve(name))
          .writeAsBytes(bytes.buffer.asUint8List());
      image.dispose();
      _frames.add({
        'scene': scene,
        'filename': name,
        'requested_window_dp': [size.width, size.height],
        'actual_client_px': [actual.width, actual.height],
        'dpi_scale': dpi,
        'client_dp': [layer.size.width, layer.size.height],
        'elapsed_ms': at,
      });
    }
  }

  void writeLog({bool requireCoverage = false}) {
    if (requireCoverage &&
        _frames.map((frame) => frame['client_dp'].toString()).toSet().length <=
            20) {
      throw StateError('Insufficient actual Windows viewport samples');
    }
    File.fromUri(
      Directory(_output).absolute.uri.resolve('native-resize-log.json'),
    ).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'method': 'WindowManager.setSize on native window and actual Flutter View repaint',
        'frames': _frames,
      }),
    );
  }
}

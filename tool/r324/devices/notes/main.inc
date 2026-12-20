// Compiled only by run-notes.ps1. Both DLLs must expose the private
// discard adapter before a device may be queried. No sample reaches Dart.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:grchat_client/src/call/camera_lock.dart';
import 'package:grchat_client/src/media/media_capture_backend.dart';
import 'package:grchat_client/src/media/media_capture_video.dart';
import 'package:grchat_client/src/media/media_prefs.dart';

typedef _Probe = int Function(int);

_Probe _checkedAdapter(String plugin) {
  final bundle = File(Platform.resolvedExecutable).parent.path;
  final lib = DynamicLibrary.open('$bundle/${plugin}_plugin.dll');
  final read = lib.lookupFunction<Uint64 Function(Int32), _Probe>(
    'GrChatDiscardProbe',
  );
  if (read(0) != 0x47524324 || read(1) != 0 || read(2) != 0) {
    throw StateError('Expected a fresh discard adapter');
  }
  return read;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final dir = env['GRCHAT_QA_BARRIER'];
  if (!kDebugMode || !Platform.isWindows || dir == null) exit(2);
  final voice = _checkedAdapter('record_windows');
  final video = _checkedAdapter('camera_windows');
  runApp(const SizedBox.shrink());
  final report = File('$dir/notes.jsonl');
  final observer = await Process.start(env['GRCHAT_QA_PWSH']!, [
    '-MTA',
    '-NoLogo',
    '-NoProfile',
    '-WindowStyle',
    'Hidden',
    '-File',
    env['GRCHAT_QA_OBSERVER']!,
    '-TargetPid',
    '$pid',
  ]);
  final lines = StreamIterator(
    observer.stdout.transform(utf8.decoder).transform(const LineSplitter()),
  );
  final timer = Stopwatch()..start();
  var stage = 'start';
  Future<void> point(
    String phase, [
    Map<String, Object?> details = const {},
  ]) async {
    stage = phase;
    if (phase != 'start') {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      observer.stdin.writeln('sample');
    }
    if (!await lines.moveNext().timeout(const Duration(seconds: 10))) {
      throw StateError('Missing observation');
    }
    final os = jsonDecode(lines.current) as Map<String, dynamic>;
    final data = {
      'ms': timer.elapsedMilliseconds,
      'phase': phase,
      'os': os,
      ...details,
    };
    await report.writeAsString(
      '${jsonEncode(data)}\n',
      mode: FileMode.append,
      flush: true,
    );
    if (phase == 'done' && (os['captureSessions'] as int) > 0) {
      throw StateError('Unreleased audio session');
    }
  }

  Future<void> take(
    MediaCaptureBackend backend,
    String kind,
    String action,
    _Probe counter,
  ) async {
    final isVideo = kind == 'video';
    final label = '$kind-$action';
    // In addition to the two native gates, require a Windows-invalid path.
    final target = File('$dir/<discard>.${isVideo ? 'mp4' : 'm4a'}');
    final before = counter(1);
    final attempts = counter(2);
    final refusing = action == 'failure';
    var rejected = false;
    var stopped = false;
    var paused = false;
    if (refusing && counter(3) != 1) throw StateError('Cannot arm refusal');
    try {
      stage = '$label-start';
      try {
        await backend.start(target);
      } catch (_) {
        if (!refusing) rethrow;
        rejected = true;
      }
      if (!rejected) {
        if (refusing) throw StateError('Missing refusal');
        await point('$label-open');
        if (action == 'cancel') {
          await backend.cancel();
        } else {
          if (!isVideo) {
            await backend.pause();
            paused = await backend.isPaused();
            await backend.resume();
          }
          await Future<void>.delayed(const Duration(milliseconds: 1350));
          stage = '$label-stop';
          stopped = await backend.stop() == target.path;
        }
      }
    } finally {
      await backend.dispose();
    }
    final writes = counter(1) - before;
    final sinks = counter(2) - attempts;
    final free = CameraLock.acquire();
    if (free) CameraLock.release();
    await point('$label-end', {
      'rejected': rejected,
      'stopped': stopped,
      'paused': paused,
      'cameraFree': free,
      'discardedBytes': writes,
      'sinks': sinks,
    });
    if (!free || sinks != 1 || rejected != refusing || target.existsSync()) {
      throw StateError('Unexpected sink state');
    }
    if (refusing && writes != 0) throw StateError('Unexpected output');
    if (action == 'stop' &&
        (!stopped || writes == 0 || (!isVideo && !paused))) {
      throw StateError('Missing encoded output');
    }
  }

  var failed = false;
  try {
    await point('start');
    final lookup = WindowsVideoCaptureBackend();
    final cameras = await lookup.cameras();
    await lookup.dispose();
    final physical = cameras.where((d) => !MediaPrefs.looksVirtual(d.label));
    final mics = await MediaPrefs.mics();
    await point('devices', {'physical': physical.length, 'mics': mics.length});
    if (mics.isNotEmpty) {
      for (final action in ['stop', 'cancel', 'failure']) {
        await take(VoiceCaptureBackend(), 'voice', action, voice);
      }
    }
    if (physical.isNotEmpty && mics.isNotEmpty) {
      for (final action in ['stop', 'cancel', 'failure']) {
        await take(
          WindowsVideoCaptureBackend(cameraId: physical.first.id),
          'video',
          action,
          video,
        );
      }
    }
    await point('done');
    await File('$dir/done').writeAsString('ok');
  } catch (e) {
    failed = true;
    final data = {'failedAt': stage, 'type': '${e.runtimeType}'};
    await report.writeAsString('${jsonEncode(data)}\n', mode: FileMode.append);
  } finally {
    observer.stdin.writeln('close');
    await observer.stdin.close();
    await observer.exitCode.timeout(
      const Duration(seconds: 4),
      onTimeout: () {
        observer.kill();
        return 1;
      },
    );
    await lines.cancel();
  }
  exit(failed ? 3 : 0);
}

// Debug-only, offline. The companion extension is copied into a throwaway
// source archive. It installs recording-free test senders before each action.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/camera_lock.dart';
import 'package:grchat_client/src/media/media_prefs.dart';

final labProvider = NotifierProvider<ProbeCall, ActiveCall?>(ProbeCall.new);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final dir = env['GRCHAT_QA_BARRIER'];
  final role = env['GRCHAT_QA_ROLE'];
  if (!kDebugMode ||
      !Platform.isWindows ||
      dir == null ||
      !{'a', 'b'}.contains(role)) {
    exit(2);
  }
  SharedPreferences.setMockInitialValues({});
  runApp(const SizedBox.shrink());
  final report = File('$dir/$role.jsonl');
  final other = role == 'a' ? 'b' : 'a';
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
  final container = ProviderContainer();
  final calls = container.read(labProvider.notifier);
  final time = Stopwatch()..start();
  var stage = 'start';
  Future<void> point(
    String label, [
    Map<String, Object?> extras = const {},
  ]) async {
    stage = label;
    if (label != 'start') {
      await Future<void>.delayed(const Duration(milliseconds: 450));
      observer.stdin.writeln('sample');
    }
    if (!await lines.moveNext().timeout(const Duration(seconds: 12))) {
      throw StateError('observer');
    }
    final row = {
      'role': role,
      'ms': time.elapsedMilliseconds,
      'phase': label,
      'videoTracks': calls.videos,
      'audioTracks': calls.audios,
      'os': jsonDecode(lines.current),
      ...extras,
    };
    await report.writeAsString(
      '${jsonEncode(row)}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  Future<void> barrier(String label) async {
    stage = label;
    await File('$dir/$role.$label').writeAsString('ready');
    for (var i = 0; i < 1200; i++) {
      if (await File('$dir/$other.$label').exists()) return;
      if (await File('$dir/$other.failed').exists()) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError('barrier');
  }

  Future<void> checkRelease(String label) async {
    await barrier('$label-ready');
    if (role == 'b') {
      final free = CameraLock.acquire();
      if (free) CameraLock.release();
      await point(label, {'cameraFree': free});
    }
    await barrier('$label-checked');
  }

  var failed = false;
  try {
    await point('start');
    final mics = await MediaPrefs.mics();
    final cameras = (await MediaPrefs.cameras())
        .where((e) => !MediaPrefs.looksVirtual(e.label))
        .toList();
    await point('devices', {
      'mics': mics.length,
      'physicalCameras': cameras.length,
    });
    await barrier('ready');
    if (role == 'a') {
      await calls.open(withMic: mics.isNotEmpty);
      if (mics.isNotEmpty) {
        stage = 'switch-mic';
        final ok = await calls.switchMicrophone(mics.first.deviceId);
        await point('muted-switch', {
          'ok': ok,
          'muted': calls.muted,
          'sawEnabled': calls.mic.sawEnabled,
          'allDisabled': calls.audioDisabled,
        });
        final beforeMissing = calls.mic.replacements;
        final missing = await calls.switchMicrophone(
          'grchat-test-missing-input',
        );
        await point('mic-missing', {
          'ok': missing,
          'replaced': calls.mic.replacements - beforeMissing,
          'allDisabled': calls.audioDisabled,
        });
        calls.mic.refuseNext = true;
        final rejected = await calls.switchMicrophone(mics.last.deviceId);
        await point('mic-refusal', {
          'ok': rejected,
          'allDisabled': calls.audioDisabled,
        });
        calls.toggleMute();
        await point('mic-unmuted', {
          'muted': calls.muted,
          'enabled': !calls.audioDisabled,
        });
        final old = calls.mic.attached;
        var held = false;
        calls.mic.beforeCommit = () => held = calls.audioDisabled;
        calls.mic.refuseNext = true;
        final refused = await calls.switchMicrophone(mics.last.deviceId);
        await point('mic-rollback', {
          'ok': refused,
          'held': held,
          'restored':
              old != null && identical(old, calls.mic.attached) && old.enabled,
          'muted': calls.muted,
        });
        calls.mic.beforeCommit = calls.toggleMute;
        final replaced = await calls.switchMicrophone(mics.last.deviceId);
        await point('mic-muted-during-replace', {
          'ok': replaced,
          'muted': calls.muted,
          'allDisabled': calls.audioDisabled,
          'sawEnabled': calls.mic.sawEnabled,
        });
        calls.mic.beforeCommit = calls.expire;
        final stale = await calls.switchMicrophone(mics.first.deviceId);
        await point('mic-stale-epoch', {'ok': stale});
      }
      if (cameras.isNotEmpty) {
        stage = 'select-camera-while-off';
        final ok = await calls.switchCamera(cameras.first.deviceId);
        await point('off-selection', {
          'ok': ok,
          'off': calls.off,
          'replaced': calls.camera.replacements,
        });
      }
      await calls.close();
      await point('first-end');
      await calls.open(withCamera: cameras.isNotEmpty && mics.isNotEmpty);
      if (cameras.isNotEmpty) {
        stage = 'enable';
        if (calls.off) await calls.toggleCamera();
        await point('camera-on', {'off': calls.off});
      }
    }
    await barrier('first-on');
    if (role == 'b') {
      final free = CameraLock.acquire();
      if (free) CameraLock.release();
      await point('second-window', {'cameraFree': free});
    }
    await barrier('checked');
    if (role == 'a') {
      if (!calls.off && calls.videos > 0) {
        stage = 'camera-reject';
        final previous = calls.opened;
        final ok = await calls.switchCamera('grchat-test-missing-input');
        await point('camera-invalid', {
          'ok': ok,
          'off': calls.off,
          'restored': previous.isNotEmpty && calls.opened == previous,
        });
        if (cameras.length > 1) {
          final target = cameras.firstWhere(
            (cam) => cam.deviceId != calls.opened,
          );
          final switched = await calls.switchCamera(target.deviceId);
          await point('camera-switch', {
            'ok': switched,
            'matched': calls.opened == target.deviceId,
          });
        }
        await calls.toggleCamera();
        await point('camera-off', {'off': calls.off});
      }
      await calls.close();
      await point('second-end');
    }
    await barrier('released');
    if (role == 'b') {
      final free = CameraLock.acquire();
      if (free) CameraLock.release();
      await point('after-first', {'cameraFree': free});
      if (cameras.isNotEmpty && free) {
        await calls.open();
        await calls.toggleCamera();
        await point('second-camera-on', {
          'off': calls.off,
          'enabled': calls.camera.attached?.enabled,
          'sawEnabled': calls.camera.sawEnabled,
        });
        await calls.close();
        await point('second-camera-end');
      }
    }
    await barrier('second-released');
    if (role == 'a' && cameras.isNotEmpty) {
      await calls.open();
      await calls.toggleCamera();
      calls.camera.refuseNext = true;
      final ok = await calls.switchCamera('grchat-test-missing-input');
      await point('camera-restore-refusal', {
        'ok': ok,
        'off': calls.off,
        'rejected': !calls.camera.refuseNext,
      });
    }
    await checkRelease('after-restore-refusal');
    if (role == 'a' && cameras.isNotEmpty) {
      await calls.close();
      await calls.open();
      final replacements = await calls.staleEnable();
      await point('camera-stale-epoch', {
        'off': calls.off,
        'otherReplacements': replacements,
      });
    }
    await checkRelease('after-stale-epoch');
    if (role == 'a' && cameras.isNotEmpty) {
      await calls.close();
      await calls.open();
      final accepted = await calls.switchCamera('grchat-test-missing-input');
      await calls.toggleCamera();
      await point('deferred-camera-missing', {
        'accepted': accepted,
        'off': calls.off,
        'attached': calls.camera.attached != null,
      });
    }
    await checkRelease('after-deferred-missing');
    if (role == 'a' && cameras.isNotEmpty) {
      await calls.close();
      await calls.open();
      await calls.rejectLateEnable();
      await point('camera-add-refusal', {'off': calls.off});
    }
    await checkRelease('after-add-refusal');
    Future<void>? delayedCamera;
    if (role == 'a' && cameras.isNotEmpty && mics.isNotEmpty) {
      await calls.close();
      await calls.open();
      final blocked = calls.camera.holdNext();
      delayedCamera = calls.toggleCamera();
      await blocked;
      await point('replace-in-flight');
      await calls.close();
      await point('closed-before-replace');
    }
    await checkRelease('after-pending-close');
    if (delayedCamera != null) {
      await calls.open();
      final blocked = calls.mic.holdNext();
      final delayedMic = calls.switchMicrophone(mics.first.deviceId);
      await blocked;
      calls.camera.resume();
      await delayedCamera;
      final overlapping = await calls.switchMicrophone(mics.last.deviceId);
      calls.mic.resume();
      final applied = await delayedMic;
      await point('replacement-next-call', {
        'overlapping': overlapping,
        'applied': applied,
        'allDisabled': calls.audioDisabled,
      });
    }
    if (role == 'a' && cameras.isNotEmpty) {
      await calls.close();
      await calls.open();
      calls.camera.refuseNext = true;
      await calls.toggleCamera();
      await point('camera-replace-refusal', {
        'off': calls.off,
        'rejected': !calls.camera.refuseNext,
      });
    }
    await checkRelease('after-replace-refusal');
    if (role == 'a' && cameras.isNotEmpty) {
      await calls.close();
    }
    await barrier('complete');
    await point('done');
  } catch (e) {
    failed = true;
    await File('$dir/$role.failed').writeAsString('$stage ${e.runtimeType}');
  } finally {
    if (container.read(labProvider) != null) await calls.close();
    container.dispose();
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

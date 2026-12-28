import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:camera_windows/camera_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/call/camera_lock.dart';
import 'package:grchat_client/src/media/media_capture_backend.dart';
import 'package:grchat_client/src/media/media_capture_video.dart';

class _InputTrack extends Fake implements MediaStreamTrack {
  @override
  bool enabled = true;
}

class _PendingSender extends Fake implements RTCRtpSender {
  final done = Completer<void>();
  final seen = <bool>[];

  @override
  Future<void> replaceTrack(MediaStreamTrack? track) {
    seen.add(track!.enabled);
    return done.future;
  }
}

class _DeniedCamera extends Fake implements CameraWindows {
  @override
  Future<List<CameraDescription>> availableCameras() async => const [
    CameraDescription(
      name: 'Synthetic',
      lensDirection: CameraLensDirection.external,
      sensorOrientation: 0,
    ),
  ];

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings? mediaSettings,
  ) async {
    throw CameraException('CameraAccessDenied', 'Synthetic denial');
  }
}

void main() {
  group('Checking a selected Windows input', () {
    MediaDeviceInfo camera(String id, String label) =>
        MediaDeviceInfo(kind: 'videoinput', deviceId: id, label: label);

    test('an empty or incomplete catalog does not prove a removal', () {
      for (final devices in <List<MediaDeviceInfo>>[
        [],
        [camera('', 'No id')],
        [camera('other', '')],
        [camera('other', 'Visible'), camera('', '')],
        [MediaDeviceInfo(kind: 'audioinput', deviceId: 'target', label: 'Mic')],
      ]) {
        expect(inputListed(devices, 'videoinput', 'target'), isNull);
      }
    });

    test('a complete enumeration can reject a missing device', () {
      final devices = [camera('one', 'A'), camera('two', 'B')];
      expect(inputListed(devices, 'videoinput', 'target'), isFalse);
    });

    test('an exact device id remains usable with a redacted label', () {
      final devices = [camera('target', '')];
      expect(inputListed(devices, 'videoinput', 'target'), isTrue);
    });

    test('an output device cannot authorize microphone capture', () {
      final devices = [
        MediaDeviceInfo(kind: 'audioinput', deviceId: 'in', label: 'Mic'),
        MediaDeviceInfo(kind: 'audiooutput', deviceId: 'out', label: 'Speaker'),
      ];
      expect(inputListed(devices, 'audioinput', 'out'), isFalse);
    });
  });

  test('denied camera access releases the video note reservation', () async {
    final dir = Directory.systemTemp.createTempSync('grchat-denied-');
    final lock = File('${dir.path}/camera.lock');
    final target = File('${dir.path}/unused.mp4');
    final reservation = CameraReservation(lock);
    final take = WindowsVideoCaptureBackend.testing(
      _DeniedCamera(),
      reservation,
    );
    addTearDown(() async {
      await take.dispose();
      reservation.release();
      if (lock.existsSync()) lock.deleteSync();
      dir.deleteSync();
    });
    await expectLater(
      take.start(target),
      throwsA(
        isA<MediaCaptureException>().having(
          (e) => e.message,
          'permission notice',
          contains('доступ к камере'),
        ),
      ),
    );
    await take.dispose();
    expect(reservation.acquire(), isTrue);
    expect(target.existsSync(), isFalse);
  });

  group('Binding replacement capture to a call', () {
    late _InputTrack track;
    late _PendingSender sender;
    late bool active;
    late bool muted;
    late List<bool> adopted;

    setUp(() {
      track = _InputTrack();
      sender = _PendingSender();
      active = true;
      muted = false;
      adopted = [];
    });

    Future<bool> bind() => bindReplacementTrack(
      track: track,
      sender: sender,
      current: () => active,
      shouldSend: () => !muted,
      adopt: () => adopted.add(track.enabled),
    );

    test('does not replace a sender after its call ended', () async {
      active = false;
      expect(await bind(), isFalse);
      expect(sender.seen, isEmpty);
      expect(adopted, isEmpty);
    });

    test('stays disabled if muted before replacement', () async {
      muted = true;
      final complete = bind();
      expect(sender.seen, [false]);
      sender.done.complete();
      expect(await complete, isTrue);
      expect(adopted, [false]);
      expect(track.enabled, isFalse);
    });

    test('honors mute while native replaceTrack is pending', () async {
      final complete = bind();
      expect(sender.seen, [false]);
      muted = true;
      sender.done.complete();
      expect(await complete, isTrue);
      expect(adopted, [false]);
      expect(track.enabled, isFalse);
    });

    test('honors unmute only after the sender succeeds', () async {
      muted = true;
      final complete = bind();
      muted = false;
      expect(sender.seen, [false]);
      expect(track.enabled, isFalse);
      expect(adopted, isEmpty);
      sender.done.complete();
      expect(await complete, isTrue);
      expect(adopted, [true]);
    });

    test('a different session never inherits a late replacement', () async {
      final complete = bind();
      active = false;
      sender.done.complete();
      expect(await complete, isFalse);
      expect(sender.seen, [false]);
      expect(track.enabled, isFalse);
      expect(adopted, isEmpty);
    });

    test('a rejected replacement remains disabled and unowned', () async {
      final result = expectLater(bind(), throwsStateError);
      sender.done.completeError(StateError('rejected'));
      await result;
      expect(sender.seen, [false]);
      expect(track.enabled, isFalse);
      expect(adopted, isEmpty);
    });
  });
}

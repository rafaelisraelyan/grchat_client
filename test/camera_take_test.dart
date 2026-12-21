import 'dart:async';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:camera_windows/camera_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/camera_lock.dart';
import 'package:grchat_client/src/media/media_capture_video.dart';

class _Driver extends Fake implements CameraWindows {
  final enumerating = Completer<void>();
  final listed = Completer<void>();
  final creating = Completer<void>();
  final handle = Completer<int>();
  final closing = Completer<void>();
  final released = Completer<void>();
  int creates = 0;
  final disposed = <int>[];

  @override
  Future<List<CameraDescription>> availableCameras() async {
    enumerating.complete();
    await listed.future;
    return const [
      CameraDescription(
        name: 'Fixture',
        lensDirection: CameraLensDirection.external,
        sensorOrientation: 0,
      ),
    ];
  }

  @override
  Future<int> createCameraWithSettings(
    CameraDescription cameraDescription,
    MediaSettings? mediaSettings,
  ) {
    creates++;
    creating.complete();
    return handle.future;
  }

  @override
  Future<void> dispose(int cameraId) {
    disposed.add(cameraId);
    closing.complete();
    return released.future;
  }
}

void main() {
  late Directory folder;
  late CameraReservation reservation;
  late _Driver driver;
  late WindowsVideoCaptureBackend backend;
  late File target;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('grchat-take-');
    target = File('${folder.path}/unused.mp4');
    reservation = CameraReservation(File('${folder.path}/take.lock'));
    driver = _Driver();
    backend = WindowsVideoCaptureBackend.testing(driver, reservation);
  });
  tearDown(() {
    reservation.release();
    folder.deleteSync(recursive: true);
  });

  test(
    'Closing during enumeration cannot start capture after unlock',
    () async {
      final opening = backend.start(target);
      await driver.enumerating.future;
      final close = backend.dispose();
      driver.listed.complete();
      driver.handle.complete(5);
      await Future.wait([opening, close]);
      expect(driver.creates, 0);
      expect(reservation.acquire(), isTrue);
    },
  );

  test(
    'A delayed handle stays reserved through a single native dispose',
    () async {
      driver.listed.complete();
      final opening = backend.start(target);
      await driver.creating.future;
      backend.requestCancellation();
      final closes = [backend.dispose(), backend.dispose()];
      expect(reservation.acquire(), isFalse);
      driver.handle.complete(9);
      await driver.closing.future;
      await opening;
      expect(reservation.acquire(), isFalse);
      driver.released.complete();
      await Future.wait(closes);
      expect(driver.disposed, [9]);
      expect(reservation.acquire(), isTrue);
    },
  );

  test('A closed take cannot reacquire the camera', () async {
    await backend.dispose();
    driver.listed.complete();
    driver.handle.complete(1);
    await expectLater(backend.start(target), throwsStateError);
    expect(driver.enumerating.isCompleted, isFalse);
    expect(reservation.acquire(), isTrue);
  });
}

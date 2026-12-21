import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/call/camera_lock.dart';

void main() {
  late Directory dir;
  late CameraReservation lock;
  late Object oldNote;
  late Object nextNote;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('grchat-camera-owner-');
    lock = CameraReservation(File('${dir.path}/only-this-test.lock'));
    oldNote = Object();
    nextNote = Object();
  });

  tearDown(() {
    lock.release();
    lock.release(owner: oldNote);
    lock.release(owner: nextNote);
    dir.deleteSync(recursive: true);
  });

  test('Cancellation during a file retry must not take ownership', () async {
    final missing = Directory('${dir.path}/late');
    final delayed = CameraReservation(File('${missing.path}/camera.lock'));
    var cancelled = false;
    final result = delayed.acquireForNote(oldNote, () => cancelled);
    missing.createSync();
    cancelled = true;
    expect(await result, isFalse);
    expect(delayed.acquire(), isTrue);
    delayed.release();
  });

  test('A delayed acquisition rechecks the owner after waiting', () async {
    final missing = Directory('${dir.path}/late');
    final delayed = CameraReservation(File('${missing.path}/camera.lock'));
    final result = delayed.acquireForNote(oldNote, () => false);
    missing.createSync();
    expect(delayed.acquire(), isTrue);
    expect(await result, isFalse);
    delayed.release();
  });

  test('Call teardown cannot unlock a video note during dispose', () {
    expect(lock.acquire(owner: oldNote), isTrue);
    expect(lock.acquire(), isFalse);
    lock.release();
    expect(lock.acquire(), isFalse);
    expect(lock.acquire(owner: nextNote), isFalse);
    lock.release(owner: oldNote);
    expect(lock.acquire(), isTrue);
  });

  test('Late note callback cannot free a subsequent note or call', () {
    expect(lock.acquire(owner: oldNote), isTrue);
    lock.release(owner: oldNote);
    expect(lock.acquire(owner: nextNote), isTrue);
    lock.release(owner: oldNote);
    expect(lock.acquire(), isFalse);
    lock.release(owner: nextNote);
    expect(lock.acquire(), isTrue);
    lock.release(owner: nextNote);
    expect(lock.acquire(owner: oldNote), isFalse);
  });

  test('Camera switch may reacquire for the same owner without a gap', () {
    expect(lock.acquire(), isTrue);
    expect(lock.acquire(), isTrue);
    expect(lock.acquire(owner: oldNote), isFalse);
    lock.release();
    expect(lock.acquire(owner: oldNote), isTrue);
    expect(lock.acquire(owner: oldNote), isTrue);
    lock.release(owner: oldNote);
    expect(lock.acquire(), isTrue);
  });
}

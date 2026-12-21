// Runs in a disposable TEMP shared by two Dart processes. No capture APIs.
import 'dart:convert';
import 'dart:io';

import 'package:grchat_client/src/call/camera_lock.dart';

void check(bool value) {
  if (!value) throw StateError('Unexpected camera ownership');
}

Future<void> main(List<String> args) async {
  final temp = Directory.systemTemp;
  if (!File('${temp.path}/gr321-test-only').existsSync()) exit(3);
  if (args.firstOrNull == 'rival') {
    if (!CameraLock.acquire()) exit(7);
    CameraLock.release();
    exit(0);
  }
  if (args.firstOrNull == 'holder') {
    check(CameraLock.acquire(owner: Object()));
    stdout.writeln('ready');
    await stdout.flush();
    await Future<void>.delayed(const Duration(seconds: 30));
    exit(4);
  }
  final executable = Platform.resolvedExecutable;
  final script = Platform.script.toFilePath();
  Future<int> rival() async =>
      (await Process.run(executable, [script, 'rival'])).exitCode;
  final video = Object();
  check(CameraLock.acquire(owner: video));
  try {
    CameraLock.release();
    check(!CameraLock.acquire());
    check(await rival() == 7);
  } finally {
    CameraLock.release(owner: video);
  }
  check(await rival() == 0);
  final holder = await Process.start(executable, [script, 'holder']);
  try {
    final ready = await holder.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 10));
    check(ready == 'ready');
    check(!CameraLock.acquire());
  } finally {
    holder.kill();
    await holder.exitCode.timeout(const Duration(seconds: 5));
  }
  final sinceExit = Stopwatch()..start();
  final immediate = CameraLock.acquire(owner: video);
  final acquired =
      immediate || await CameraLock.acquireForNote(video, () => false);
  check(acquired);
  final elapsed = sinceExit.elapsedMicroseconds;
  CameraLock.release(owner: video);
  stdout.writeln(
    jsonEncode({
      'parent': pid,
      'crashedOwner': holder.pid,
      'rivalDenied': true,
      'rivalReacquired': true,
      'samePathAfterCrash': acquired,
      'immediate': immediate,
      'observedReacquisitionUs': elapsed,
    }),
  );
}

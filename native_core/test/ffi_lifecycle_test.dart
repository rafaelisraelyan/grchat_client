// Separate Windows Debug process with the real bridge, no fixture CA.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/native_core/generated/api.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'windows_metrics.dart';

const _timeout = Duration(seconds: 5);
const _batchSize = 128;

Map<String, int> _process() => {
  'handles': processHandles(),
  'rss_bytes': ProcessInfo.currentRss,
  'cpu_us': processCpuUs(),
};

/// Closed state is deliberate. No network, JSON or idle time waiting for a peer.
/// The empty Future is only a measure of the asynchronous Dart harness.
Future<void> _measureCalls(Transport closed) async {
  final dart = GrchatConnection();
  addTearDown(dart.dispose);
  final sync = <String, List<int>>{'dart_generation': [], 'frb_generation': []};
  final async = <String, List<int>>{
    'dart_empty_future': [],
    'frb_empty_poll': [],
  };
  final watch = Stopwatch();
  int batch(int Function() generation) {
    var sum = 0;
    watch
      ..reset()
      ..start();
    for (var i = 0; i < _batchSize; i++) {
      sum += generation();
    }
    watch.stop();
    expect(sum, 0);
    return watch.elapsedTicks * 1000000000 ~/ watch.frequency;
  }

  Future<int> poll(Future<List<TransportEvent>> Function() read) async {
    watch
      ..reset()
      ..start();
    final list = await read();
    watch.stop();
    expect(list, isEmpty);
    return watch.elapsedMicroseconds;
  }

  int direct() => dart.socketGeneration;
  Future<List<TransportEvent>> empty() => Future.value(const []);
  for (var i = -32; i < 1024; i++) {
    if (i < 256) {
      final baseline = batch(direct);
      final bridge = batch(closed.liveGeneration);
      if (i >= 0) {
        sync['dart_generation']!.add(baseline);
        sync['frb_generation']!.add(bridge);
      }
    }
    final baseline = await poll(empty);
    final bridge = await poll(closed.nextBatch);
    if (i >= 0) {
      async['dart_empty_future']!.add(baseline);
      async['frb_empty_poll']!.add(bridge);
    }
  }
  stdout.writeln(
    jsonEncode({
      'case': 'ffi-closed-calls',
      'calls_per_sync_batch': _batchSize,
      'timer_hz': watch.frequency,
      'sync_batch_ns': {
        for (final e in sync.entries)
          e.key: distribution(e.value, unitsPerUs: 1000),
      },
      'async_single_us': {
        for (final e in async.entries) e.key: distribution(e.value),
      },
    }),
  );
}

/// The loopback peer only observes the initial TLS record and eventual EOF
/// or WSAECONNRESET. It sends nothing, so no handshake can complete.
Future<bool> _cycle(
  StreamIterator<Socket> peers,
  int port, {
  bool measure = false,
}) async {
  final transport = await openTransport(
    host: '127.0.0.1',
    port: port,
    publicKey: '1' * 64,
    requireSigned: true,
    maxQueued: 4,
  ).timeout(_timeout);
  Socket? peer;
  var closed = false;
  try {
    expect(await peers.moveNext().timeout(_timeout), isTrue);
    peer = peers.current;
    final hello = Completer<void>();
    final ended = Completer<bool>();
    peer.listen(
      (data) {
        if (!hello.isCompleted && data.isNotEmpty) {
          if (data.first != 22) {
            hello.completeError(StateError('Missing TLS handshake record'));
          } else {
            hello.complete();
          }
        }
      },
      onError: (Object error, StackTrace trace) {
        if (!hello.isCompleted) {
          hello.completeError(error, trace);
        } else if (error is SocketException &&
            error.osError?.errorCode == 10054) {
          ended.complete(true);
        } else {
          ended.completeError(error, trace);
        }
      },
      onDone: () {
        if (!hello.isCompleted) {
          hello.completeError(StateError('No ClientHello'));
        } else {
          ended.complete(false);
        }
      },
      cancelOnError: true,
    );
    await hello.future.timeout(_timeout);
    final initial = await transport.nextBatch().timeout(_timeout);
    expect(initial.single.kind, TransportKind.connecting);
    final polls = Future.wait([
      for (var i = 0; i < 4; i++) transport.nextBatch(),
    ]);
    await Future.wait([transport.close(), transport.close()]).timeout(_timeout);
    closed = true;
    final results = await polls.timeout(_timeout);
    expect(results, everyElement(isEmpty));
    expect(transport.liveGeneration(), 0);
    expect(
      () => transport.submit(generation: 1, verb: 'ping', fields: '{}'),
      throwsA(TransportFault.offline),
    );
    final reset = await ended.future.timeout(_timeout);
    if (measure) await _measureCalls(transport);
    return reset;
  } finally {
    try {
      if (!closed) await transport.close().timeout(_timeout);
    } finally {
      peer?.destroy();
      transport.dispose();
      expect(transport.isDisposed, isTrue);
      transport.dispose();
      expect(transport.isDisposed, isTrue);
    }
  }
}

void main() {
  test(
    'real FRB drains pending polls and closes uncompleted handshakes',
    () async {
      expect(Platform.isWindows && nativeCoreEnabled, isTrue);
      await ensureCoreLibrary();
      final listener = await ServerSocket.bind('127.0.0.1', 0);
      final peers = StreamIterator(listener);
      try {
        for (var i = 0; i < 8; i++) {
          await _cycle(peers, listener.port, measure: i == 0);
        }
        final samples = [_process()];
        final elapsed = <int>[];
        var resets = 0;
        for (var i = 1; i <= 1024; i++) {
          final watch = Stopwatch()..start();
          if (await _cycle(peers, listener.port)) resets++;
          elapsed.add(watch.elapsedMicroseconds);
          if (i % 128 == 0) samples.add(_process());
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
        stdout.writeln(
          jsonEncode({
            'case': 'ffi-lifecycle',
            'cycle_us': distribution(elapsed),
            'eof': elapsed.length - resets,
            'reset': resets,
            'polls_retired': elapsed.length * 4,
            'process_every_128': samples,
            'process_after_250ms': _process(),
          }),
        );
      } finally {
        await peers.cancel();
        await listener.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

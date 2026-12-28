// Run in a fresh Flutter test process for each selected transport.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';

import 'windows_metrics.dart';

const _timeout = Duration(seconds: 5);
const _cycles = 2048;
const _delay = Duration(milliseconds: 350);
const _cancellable = bool.fromEnvironment('GRCHAT_EXPERIMENTAL_TLS_CANCEL');

/// The listener consumes the first TLS record, but never sends a certificate
/// or any application data. No external server or trust override is used.
final class _Handshake {
  _Handshake(this.listener) : peers = StreamIterator(listener);

  final ServerSocket listener;
  final StreamIterator<Socket> peers;

  Future<bool> run({required bool cancelFirst}) async {
    final client = applicationConnection();
    final ready = client
        .connect('127.0.0.1', listener.port)
        .then(
          (_) => true,
          onError: (Object error, StackTrace trace) {
            if (error is TlsException || error is SocketException) return false;
            Error.throwWithStackTrace(error, trace);
          },
        );
    Socket? peer;
    try {
      expect(await peers.moveNext().timeout(_timeout), isTrue);
      peer = peers.current;
      final hello = Completer<int>();
      final ended = Completer<bool>();
      peer.listen(
        (data) {
          if (!hello.isCompleted && data.isNotEmpty) hello.complete(data.first);
        },
        onDone: () {
          if (!hello.isCompleted) hello.complete(-1);
          ended.complete(true);
        },
        onError: (Object error, StackTrace trace) {
          if (!hello.isCompleted) hello.completeError(error, trace);
          if (error is SocketException && error.osError?.errorCode == 10054) {
            ended.complete(true);
          } else {
            ended.completeError(error, trace);
          }
        },
        cancelOnError: true,
      );
      expect(await hello.future.timeout(_timeout), 22);
      expect(client.socketGeneration, 0);
      var released = false;
      if (cancelFirst) {
        await client.dispose().timeout(_timeout);
        released = await ended.future.timeout(_delay, onTimeout: () => false);
      }
      peer.destroy();
      // Retired connect calls resolve quietly. A current handshake failure
      // reaches its caller, and must never publish a connected generation.
      expect(await ready.timeout(_timeout), cancelFirst);
      expect(client.isOpen, isFalse);
      expect(client.socketGeneration, 0);
      return released;
    } finally {
      peer?.destroy();
      await client.dispose().timeout(_timeout);
    }
  }

  Future<void> close() async {
    await peers.cancel();
    await listener.close();
  }
}

Map<String, int> _process() => {
  'handles': processHandles(),
  'rss_bytes': ProcessInfo.currentRss,
  'cpu_us': processCpuUs(),
};

void main() {
  test('application connection handles interrupted TLS handshakes', () async {
    expect(Platform.isWindows, isTrue);
    expect(const bool.fromEnvironment('GRCHAT_REQUIRE_SIGNED'), isTrue);
    expect(const String.fromEnvironment('GRCHAT_DEV_CA'), isEmpty);
    final fixture = _Handshake(await ServerSocket.bind('127.0.0.1', 0));
    addTearDown(fixture.close);
    var released = 0;
    for (var i = 0; i < 4; i++) {
      if (await fixture.run(cancelFirst: true)) released++;
    }
    for (var i = 0; i < 16; i++) {
      await fixture.run(cancelFirst: false);
    }
    final samples = [_process()];
    final elapsed = <int>[];
    for (var i = 1; i <= _cycles; i++) {
      final watch = Stopwatch()..start();
      await fixture.run(cancelFirst: false);
      elapsed.add(watch.elapsedMicroseconds);
      if (i % 256 == 0) samples.add(_process());
    }
    // Allow backoff timers scheduled before disposal to wake and exit.
    await Future<void>.delayed(const Duration(milliseconds: 1250));
    stdout.writeln(
      jsonEncode({
        'case': 'app-handshake-probe',
        'implementation': nativeCoreEnabled
            ? 'rust'
            : _cancellable
            ? 'dart-cancellable'
            : 'dart',
        'dispose_before_peer_close': 4,
        'release_observed_within_350ms': released,
        'peer_closed_cycle_us': distribution(elapsed),
        'process_every_256': samples,
        'process_after_1250ms': _process(),
      }),
    );
    if (nativeCoreEnabled || _cancellable) expect(released, 4);
  }, timeout: const Timeout(Duration(minutes: 4)));
}

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/transport/cancellable_tls.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

const _host = '127.0.0.1';
const _timeout = Duration(seconds: 3);

/// Emulates an already authenticated SDK socket at the byte-stream boundary.
/// Read and write readiness are independent of the number of bytes accepted.
final class _PartialSocket extends Fake implements RawSecureSocket {
  final events = StreamController<RawSocketEvent>();
  final writes = <int>[];
  final reads = ListQueue<Uint8List>();
  var availableForWrite = 0;
  var failures = false;
  var closes = 0;

  @override
  bool writeEventsEnabled = true;

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => events.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Uint8List? read([int? length]) => reads.isEmpty ? null : reads.removeFirst();

  @override
  int write(List<int> data, [int offset = 0, int? bytes]) {
    if (failures) throw const SocketException('peer retired');
    final count = min(availableForWrite, bytes ?? data.length - offset);
    writes.addAll(data.getRange(offset, offset + count));
    availableForWrite -= count;
    return count;
  }

  Future<void> allow(int size) async {
    expect(writeEventsEnabled, isTrue);
    writeEventsEnabled = false;
    availableForWrite = size;
    events.add(RawSocketEvent.write);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<RawSecureSocket> close() async {
    closes++;
    unawaited(events.close());
    return this;
  }
}

final class _Peer {
  _Peer(this.socket) {
    socket.listen(
      (packet) {
        if (!hello.isCompleted && packet.isNotEmpty) {
          hello.complete(packet.first);
        }
      },
      onDone: () {
        if (!closed.isCompleted) closed.complete();
      },
      onError: (Object error, StackTrace trace) {
        if (!hello.isCompleted) hello.completeError(error, trace);
        if (error is SocketException && error.osError?.errorCode == 10054) {
          closed.complete();
        } else {
          closed.completeError(error, trace);
        }
      },
      cancelOnError: true,
    );
  }
  final Socket socket;
  final hello = Completer<int>();
  final closed = Completer<void>();
}

final class _Listener {
  _Listener(this.socket) : peers = StreamIterator(socket);
  final ServerSocket socket;
  final StreamIterator<Socket> peers;
  final all = <_Peer>[];
  int get port => socket.port;

  static Future<_Listener> create() async {
    final result = _Listener(await ServerSocket.bind(_host, 0));
    addTearDown(result.close);
    return result;
  }

  Future<_Peer> next() async {
    expect(await peers.moveNext().timeout(_timeout), isTrue);
    final peer = _Peer(peers.current);
    all.add(peer);
    expect(await peer.hello.future.timeout(_timeout), 22);
    return peer;
  }

  Future<void> close() async {
    for (final p in all) {
      p.socket.destroy();
    }
    await peers.cancel();
    await socket.close();
  }
}

void main() {
  test(
    'partial and zero writes preserve UTF-8 bytes and frame order',
    () async {
      final fake = _PartialSocket()..availableForWrite = 1;
      final wire = TlsWire(fake);
      final frames = ['Ж🦀\n', 'second\n', 'третья\n'];
      final received = wire.incoming
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .toList();
      for (final line in frames) {
        wire.write(line);
      }
      expect(fake.writes, hasLength(1));
      await fake.allow(0);
      expect(fake.writes, hasLength(1));
      for (var i = 0; i < 10 && fake.writeEventsEnabled; i++) {
        await fake.allow(i + 2);
      }
      expect(fake.writes, utf8.encode(frames.join()));
      expect(fake.writeEventsEnabled, isFalse);
      for (final byte in fake.writes) {
        fake.reads.add(Uint8List.fromList([byte]));
        fake.events.add(RawSocketEvent.read);
      }
      fake.events.add(RawSocketEvent.readClosed);
      expect(await received.timeout(_timeout), ['Ж🦀', 'second', 'третья']);
      wire.destroy();
      expect(fake.closes, 1);
      expect(() => wire.write('later\n'), throwsA(isA<SocketException>()));
    },
  );

  test('write saturation rejects only the new frame without evicting earlier bytes', () async {
    final fake = _PartialSocket();
    final wire = TlsWire(fake);
    final done = wire.incoming.drain<void>();
    final lines = [for (var i = 0; i < 128; i++) '$i\n'];
    for (final line in lines) {
      wire.write(line);
    }
    expect(() => wire.write('excess\n'), throwsA(isA<SocketException>()));
    await fake.allow(10000);
    expect(fake.writes, utf8.encode(lines.join()));
    wire.write('last\n');
    expect(fake.writes, utf8.encode('${lines.join()}last\n'));
    wire.destroy();
    await done.timeout(_timeout);
    expect(fake.closes, 1);
  });

  test(
    'delayed write failure retires the stream and discards the old suffix',
    () async {
      final fake = _PartialSocket()..availableForWrite = 2;
      final wire = TlsWire(fake);
      final done = expectLater(
        wire.incoming.drain<void>(),
        throwsA(isA<SocketException>()),
      );
      wire.write('order\n');
      wire.write('later\n');
      fake.failures = true;
      await fake.allow(8);
      await done.timeout(_timeout);
      expect(fake.closes, 1);
      expect(fake.writes, utf8.encode('or'));
      expect(() => wire.write('retired\n'), throwsA(isA<SocketException>()));
    },
  );

  if (Platform.isWindows) {
    test(
      'cancellation before TCP completion cannot publish a writer',
      () async {
        final listener = await ServerSocket.bind(_host, 0);
        listener.listen((socket) => socket.destroy());
        addTearDown(listener.close);
        for (var i = 0; i < 32; i++) {
          final attempt = PendingTls();
          final pending = expectLater(
            attempt.connect(_host, listener.port, null),
            throwsA(isA<SocketException>()),
          );
          attempt.cancel();
          await pending.timeout(_timeout);
        }
      },
    );

    test('cancel settles a silent or partially responding TLS handshake and closes TCP', () async {
      final server = await _Listener.create();
      for (var i = 0; i < 16; i++) {
        final attempt = PendingTls();
        final pending = expectLater(
          attempt.connect(_host, server.port, null),
          throwsA(isA<HandshakeException>()),
        );
        final peer = await server.next();
        if (i.isOdd) {
          peer.socket.add(const [22, 3, 3]);
          await peer.socket.flush();
        }
        attempt.cancel();
        attempt.cancel();
        await Future.wait([pending, peer.closed.future]).timeout(_timeout);
      }
    });

    test('plain reply is rejected before exposing a writer', () async {
      final server = await _Listener.create();
      final attempt = PendingTls();
      final pending = expectLater(
        attempt.connect(_host, server.port, null),
        throwsA(isA<HandshakeException>()),
      );
      final peer = await server.next();
      peer.socket.add(utf8.encode('not a TLS peer\n'));
      await peer.socket.flush();
      await Future.wait([pending, peer.closed.future]).timeout(_timeout);
    });

    if (const bool.fromEnvironment('GRCHAT_EXPERIMENTAL_TLS_CANCEL')) {
      test('unreadable debug trust fails before any TCP writer is created', () async {
        final listener = await ServerSocket.bind(_host, 0);
        var connections = 0;
        listener.listen((socket) {
          connections++;
          socket.destroy();
        });
        addTearDown(listener.close);
        final missing =
            '${Directory.systemTemp.path}/absent-tls-fixture-${DateTime.now().microsecondsSinceEpoch}/peer.pem';
        final client = GrchatConnection(devCaPath: missing, isDebug: true);
        addTearDown(client.dispose);
        await expectLater(
          client.connect(_host, listener.port).timeout(_timeout),
          throwsA(isA<FileSystemException>()),
        );
        expect(client.socketGeneration, 0);
        expect(connections, 0);
      });

      test(
        'connect, retry and dispose retire only their own handshake',
        () async {
          final server = await _Listener.create();
          final other = await _Listener.create();
          final client = GrchatConnection();
          addTearDown(client.dispose);
          final observed = <ConnStatus>[];
          final statuses = client.status.listen(observed.add);
          addTearDown(statuses.cancel);
          final first = client.connect(_host, server.port);
          final old = await server.next();
          final second = client.connect(_host, other.port);
          final current = await other.next();
          await Future.wait([first, old.closed.future]).timeout(_timeout);
          expect(current.closed.isCompleted, isFalse);
          final third = client.retryNow();
          final retried = await other.next();
          await Future.wait([second, current.closed.future]).timeout(_timeout);
          expect(retried.closed.isCompleted, isFalse);
          await client.dispose().timeout(_timeout);
          await Future.wait([third, retried.closed.future]).timeout(_timeout);
          expect(client.socketGeneration, 0);
          expect(client.isOpen, isFalse);
          expect(observed, [
            ConnStatus.connecting,
            ConnStatus.connecting,
            ConnStatus.connecting,
          ]);
        },
      );
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/native_core/generated/api.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

final class _Transport implements Transport {
  final input = StreamController<List<TransportEvent>>();
  late final _reader = StreamIterator(input.stream);
  final calls = <(int, String, String?)>[];
  int closes = 0;
  bool disposed = false;
  int live = 0;
  NativeTransfer? download;

  @override
  int liveGeneration() => live;

  @override
  bool get isDisposed => disposed;

  @override
  void dispose() {
    expect(disposed, isFalse);
    disposed = true;
  }

  @override
  Future<void> close() async {
    closes++;
    unawaited(input.close());
  }

  @override
  Future<List<TransportEvent>> nextBatch() async {
    if (!await _reader.moveNext()) return [];
    for (final event in _reader.current) {
      if (event.kind == TransportKind.connected) live = event.generation;
      if (event.kind == TransportKind.disconnected &&
          live == event.generation) {
        live = 0;
      }
    }
    return _reader.current;
  }

  @override
  int submit({
    required int generation,
    required String verb,
    required String fields,
    String? reqId,
  }) {
    expect(disposed, isFalse);
    expect(jsonDecode(fields), isA<Map>());
    calls.add((generation, verb, reqId));
    if (verb == 'file_get' && download != null) {
      input.add([
        _reply(
          generation,
          calls.length,
          jsonEncode({
            'type': 'file_begin',
            'file_id': 'file',
            'transfer_id': jsonDecode(fields)['transfer_id'],
            'size_bytes': 3,
            'total_chunks': 1,
            'mime': 'application/octet-stream',
          }),
        ),
      ]);
    }
    return calls.length;
  }

  @override
  void cancel({required int generation, required int ticket}) {}

  @override
  Future<NativeTransfer> startDownload({
    required TransferScope scope,
    required String transferId,
    required int window,
    required bool hash,
    String? path,
    String? expectedSha256,
  }) async => download ?? fail('unexpected download');

  @override
  Future<NativeTransfer> startUpload({
    required TransferScope scope,
    required String path,
    required int chunkSize,
    required int received,
    required String sha256,
  }) async => fail('unexpected upload');
}

final class _CompletedDownload implements NativeTransfer {
  _CompletedDownload(this.transport);
  final _Transport transport;

  @override
  bool isDisposed = false;

  @override
  Future<TransferBatch> advance() async {
    // Rust has committed. Its response is delivered after socket retirement.
    transport.live = 0;
    return TransferBatch(completed: 3, done: true, data: Uint8List(0));
  }

  @override
  void cancel() {}

  @override
  Future<void> close() async {}

  @override
  void dispose() => isDisposed = true;
}

TransportEvent _online(int generation) =>
    TransportEvent(kind: TransportKind.connected, generation: generation);

TransportEvent _offline(int generation) => TransportEvent(
  kind: TransportKind.disconnected,
  generation: generation,
  fault: TransportFault.network,
);

TransportEvent _reply(int generation, int ticket, String text) =>
    TransportEvent(
      kind: TransportKind.reply,
      generation: generation,
      ticket: ticket,
      line: text,
    );

TransportEvent _push(int generation, String text) => TransportEvent(
  kind: TransportKind.push,
  generation: generation,
  line: text,
);

void main() {
  test('native library is opt-in before opening the first socket', () async {
    final connection = applicationConnection();
    expect(connection is NativeGrchatConnection, nativeCoreEnabled);
    await connection.dispose();
  });

  test('no request before connect, no fallback after TLS failure', () async {
    final transport = _Transport();
    final client = NativeGrchatConnection.testing((_, _, _) async => transport);
    await expectLater(
      client.request('ping'),
      throwsA(isA<NotConnectedException>()),
    );
    final first = client.connect('test.invalid', 443);
    transport.input.add([_offline(0)]);
    await expectLater(first, throwsA(isA<Exception>()));
    expect(client.isOpen, isFalse);
    expect(transport.calls, isEmpty);
    await client.dispose();
    expect(transport.closes, 1);
    expect(transport.isDisposed, isTrue);
  });

  test(
    'wire order, retired generation, cached capability invalidation',
    () async {
      final transport = _Transport();
      final client = NativeGrchatConnection.testing(
        (_, _, _) async => transport,
      );
      addTearDown(client.dispose);
      final events = <String>[];
      final sub = client.pushes.listen(
        (push) => events.add(push['type'] as String),
      );
      addTearDown(sub.cancel);
      transport.input.add([_online(1)]);
      await client.connect('TEST.invalid', 8443);
      expect(client.cacheEndpoint, 'test.invalid:8443');
      final first = client.serverFeatures();
      transport.input.add([
        _push(1, '{"type":"before"}'),
        _reply(1, 1, '{"type":"pong","media_v":1,"sig":"private"}'),
        _push(1, '{"type":"after"}'),
      ]);
      expect(await first, {'type': 'pong', 'media_v': 1});
      expect(await client.serverFeatures(), {'type': 'pong', 'media_v': 1});
      expect(transport.calls, [(1, 'ping', null)]);
      final lost = client.request('message_send', reqId: 'original');
      final failure = expectLater(lost, throwsStateError);
      final connected = client.status.firstWhere(
        (s) => s == ConnStatus.connected,
      );
      transport.input.add([_offline(1), _online(2)]);
      await failure;
      await connected;
      expect(client.socketGeneration, 2);
      final fresh = client.serverFeatures();
      transport.input.add([
        _push(1, '{"type":"stale"}'),
        _offline(1),
        _reply(1, 3, '{"type":"pong","media_v":0}'),
        _reply(2, 3, '{"type":"pong","media_v":2}'),
      ]);
      expect(await fresh, {'type': 'pong', 'media_v': 2});
      expect(transport.calls, [
        (1, 'ping', null),
        (1, 'message_send', 'original'),
        (2, 'ping', null),
      ]);
      expect(events, ['before', 'after']);
      expect(client.isOpen, isTrue);
    },
  );

  test(
    'replacing a handle retires its loop and preserves generation uniqueness',
    () async {
      final old = _Transport();
      final current = _Transport();
      final client = NativeGrchatConnection.testing(
        (host, _, _) async => host == 'first' ? old : current,
      );
      old.input.add([_online(1)]);
      await client.connect('first', 8443);
      current.input.add([_online(1)]);
      await client.connect('second', 8443);
      expect(old.isDisposed, isTrue);
      expect(client.socketGeneration, 2);
      final pending = client.request('history');
      final failure = expectLater(pending, throwsStateError);
      await Future.wait([client.dispose(), client.dispose()]);
      await failure;
      expect(client.socketGeneration, 0);
      expect(current.closes, 1);
      expect(current.isDisposed, isTrue);
    },
  );

  test('a stalled reader cannot publish an already retired batch', () async {
    final transport = _Transport();
    final client = NativeGrchatConnection.testing((_, _, _) async => transport);
    addTearDown(client.dispose);
    transport.input.add([_online(1)]);
    await client.connect('test.invalid', 8443);
    final pushes = <Object>[];
    final sub = client.pushes.listen(pushes.add);
    addTearDown(sub.cancel);
    final pending = client.request('message_send');
    final failure = expectLater(pending, throwsStateError);
    transport.live = 0;
    expect(client.isOpen, isFalse);
    await expectLater(
      client.request('ping'),
      throwsA(isA<NotConnectedException>()),
    );
    transport.input.add([
      _push(1, '{"type":"old"}'),
      _reply(1, 1, '{"type":"message_sent"}'),
      _offline(1),
    ]);
    await failure;
    expect(pushes, isEmpty);
    expect(transport.calls, [(1, 'message_send', null)]);
  });

  test('only committed disk results survive a late disconnect', () async {
    for (final disk in [false, true]) {
      final transport = _Transport();
      final download = _CompletedDownload(transport);
      transport.download = download;
      final client = NativeGrchatConnection.testing(
        (_, _, _) async => transport,
      );
      addTearDown(client.dispose);
      transport.input.add([_online(1)]);
      await client.connect('fixture', 8443);
      final files = FileApi(
        client,
        Session(userId: 'id', nick: 'test', token: 'test'),
        transfers: () => true,
      );
      final token = MediaTransferCancellation();
      if (disk) {
        await files.downloadTo(
          Attachment(
            fileId: 'file',
            filename: 'file',
            sizeBytes: 3,
            mime: 'application/octet-stream',
          ),
          File('unused.part'),
          token,
          onProgress: (_) => fail('progress belongs to the old socket'),
        );
      } else {
        await expectLater(
          files.receiveAddressed('file', token),
          throwsA(isA<MediaTransferCancelled>()),
        );
      }
      expect(download.isDisposed, isTrue);
      expect(transport.calls, [(1, 'file_get', null)]);
    }
  });

  test('Dart reference quietly retires a first attempt on dispose', () async {
    final entered = Completer<void>();
    final open = Completer<Socket>();
    final client = GrchatConnection(
      connector: (_, _) {
        entered.complete();
        return open.future;
      },
    );
    final first = client.connect('first', 8443);
    await entered.future;
    await client.dispose();
    open.completeError(const SocketException('late failure'));
    await first;
    expect(client.isOpen, isFalse);
  });

  test(
    'replaced opening quietly retires without reporting connected',
    () async {
      final old = _Transport();
      final current = _Transport();
      final entered = Completer<void>();
      final open = Completer<Transport>();
      final client = NativeGrchatConnection.testing((host, _, _) {
        if (host == 'second') return Future.value(current);
        entered.complete();
        return open.future;
      });
      addTearDown(client.dispose);
      final states = <ConnStatus>[];
      final sub = client.status.listen(states.add);
      addTearDown(sub.cancel);
      final first = client.connect('first', 8443);
      await entered.future;
      final second = client.connect('second', 8443);
      await first;
      expect(client.isOpen, isFalse);
      expect(client.socketGeneration, 0);
      expect(states, isEmpty);
      await expectLater(
        client.request('ping'),
        throwsA(isA<NotConnectedException>()),
      );
      old.input.add([_online(1)]);
      open.complete(old);
      current.input.add([_online(1)]);
      await second;
      await Future<void>.delayed(Duration.zero);
      expect(old.isDisposed, isTrue);
      expect(old.closes, 1);
      expect(states, [ConnStatus.connected]);
      expect(client.cacheEndpoint, 'second:8443');
      expect(client.socketGeneration, 1);
      expect(client.isOpen, isTrue);
    },
  );

  test('late opening after shutdown disposes the unused handle', () async {
    final transport = _Transport();
    final entered = Completer<void>();
    final open = Completer<Transport>();
    final client = NativeGrchatConnection.testing((_, _, _) {
      entered.complete();
      return open.future;
    });
    final first = client.connect('first', 8443);
    await entered.future;
    final shutdown = client.dispose();
    open.complete(transport);
    await Future.wait([first, shutdown]);
    expect(transport.closes, 1);
    expect(transport.isDisposed, isTrue);
    expect(client.isOpen, isFalse);
  });
}

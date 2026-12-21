import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/native_core/generated/api.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixture_preferences.dart';

typedef _Response = Map<String, dynamic>;

final class _Transport implements Transport {
  final input = StreamController<List<TransportEvent>>();
  late final _reader = StreamIterator(input.stream);
  final calls = <(int, String, String?)>[];
  int closes = 0;
  bool disposed = false;
  int live = 0;
  NativeTransfer? download;
  _Response Function(String, _Response)? respond;
  Future<NativeTransfer> Function(TransferScope, String, String)? attachment;
  _SplitPlan? plan;
  final readPlans = <_ReadPlan>[];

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
    if (respond case final answer?) {
      final response = answer(verb, jsonDecode(fields) as _Response);
      input.add([_reply(generation, calls.length, jsonEncode(response))]);
    }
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
  int submitLogin({
    required int generation,
    required String login,
    required String password,
  }) => submit(generation: generation, verb: 'typed-login', fields: '{}');

  @override
  NativeReadPlan readPlan({required int generation, required int count}) {
    expect(generation, live);
    final plan = _ReadPlan(count);
    readPlans.add(plan);
    return plan;
  }

  @override
  int submitReads({
    required int generation,
    required String token,
    required List<String> keys,
    String? mark,
  }) => submit(
    generation: generation,
    verb: mark == null ? 'typed-read' : 'typed-mark',
    fields: jsonEncode({'keys': keys, 'mark': ?mark}),
  );

  @override
  int submitListing({
    required int generation,
    required String token,
    required NativeListing listing,
  }) => submit(
    generation: generation,
    verb: 'typed-${listing.name}',
    fields: '{}',
  );

  @override
  int submitHistory({
    required int generation,
    required String token,
    required NativeTarget target,
    required String targetId,
    required int limit,
    String? beforeId,
  }) => submit(
    generation: generation,
    verb: 'typed-history',
    fields: jsonEncode({
      'scope': target.name,
      'id': targetId,
      'limit': limit,
      'before': ?beforeId,
    }),
  );

  @override
  NativeHistoryPlan splitHistory({
    required int generation,
    required int limit,
    String? beforeId,
  }) {
    expect(generation, live);
    expect(limit, 3);
    expect(beforeId, '4');
    return plan = _SplitPlan();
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
  Future<NativeTransfer> startAttachment({
    required TransferScope scope,
    required String path,
    required String sha256,
  }) async =>
      await attachment?.call(scope, path, sha256) ??
      fail('unexpected attachment');

  @override
  Future<NativeTransfer> startUpload({
    required TransferScope scope,
    required String path,
    required int chunkSize,
    required int received,
    required String sha256,
  }) async => fail('unexpected upload');
}

final class _SplitPlan implements NativeHistoryPlan {
  @override
  bool isDisposed = false;

  final steps = <List<String>?>[];

  @override
  HistoryStep? advance({List<String>? ids}) {
    expect(isDisposed, isFalse);
    steps.add(ids);
    return switch (steps.length) {
      1 => const HistoryStep(limit: 1, beforeId: '4'),
      2 => HistoryStep(limit: 2, beforeId: ids!.first),
      3 => null,
      _ => fail('extra split'),
    };
  }

  @override
  void dispose() => isDisposed = true;
}

final class _ReadPlan implements NativeReadPlan {
  _ReadPlan(this.count);
  final int count;
  int start = 0;
  @override
  bool isDisposed = false;

  @override
  ReadWindow? nextWindow() {
    expect(isDisposed, isFalse);
    if (start >= count) return null;
    final end = (start + 64).clamp(0, count);
    final window = ReadWindow(start: start, end: end);
    start = end;
    return window;
  }

  @override
  void dispose() {
    expect(isDisposed, isFalse);
    isDisposed = true;
  }
}

final class _Upload implements NativeTransfer {
  _Upload(this.advanceBatch);
  final TransferBatch Function() advanceBatch;
  @override
  bool isDisposed = false;
  bool closed = false;

  @override
  Future<TransferBatch> advance() async => advanceBatch();

  @override
  void cancel() {}

  @override
  Future<void> close() async => closed = true;

  @override
  void dispose() {
    expect(closed, isTrue);
    isDisposed = true;
  }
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
  test('a lost read_mark reply is retired once and never replayed', () async {
    final wire = _Transport();
    final client = NativeGrchatConnection.testing((_, _, _) async => wire);
    addTearDown(client.dispose);
    wire.input.add([_online(8)]);
    await client.connect('fixture', 8443);
    final chats = ChatRepository(
      client,
      Session(userId: 'id', nick: 'n', token: 'fixture'),
    );
    final pending = expectLater(
      chats.readCounts(['d:one'], mark: 'message'),
      throwsStateError,
    );
    final connected = client.status.firstWhere(
      (s) => s == ConnStatus.connected,
    );
    wire.input.add([_offline(8), _online(9)]);
    await pending;
    await connected;
    final result = chats.readCounts(['d:one']);
    wire.input.add([
      _reply(
        8,
        1,
        '{"type":"read_marked","states":[{"dm_id":"one","unread":0}]}',
      ),
      _reply(
        9,
        2,
        '{"type":"read_state","states":[{"dm_id":"one","unread":1}]}',
      ),
    ]);
    expect(await result, {'d:one': 1});
    expect(wire.calls, [(8, 'typed-mark', null), (9, 'typed-read', null)]);
  });

  test(
    'read windows use the budget and retire on cancellation or failure',
    () async {
      final wire = _Transport();
      final client = NativeGrchatConnection.testing((_, _, _) async => wire);
      addTearDown(client.dispose);
      wire.input.add([_online(8)]);
      await client.connect('fixture', 8443);
      final chats = ChatRepository(
        client,
        Session(userId: 'id', nick: 'n', token: 'fixture'),
      );
      final keys = [for (var i = 0; i < 129; i++) 'd:$i', 'd:42'];
      const limited = {
        'type': 'error',
        'code': 'RATE_LIMITED',
        'rate_scope': 'connection',
        'retry_after_ms': 1,
      };
      final seen = <int>[];
      wire.respond = (verb, fields) {
        if (verb == 'typed-mark') {
          expect(fields['keys'], ['c:active']);
          expect(fields['mark'], 'last');
          return limited;
        }
        if (verb == 'read_state') {
          expect(fields['extension'], true);
          return {'type': 'read_state', 'states': []};
        }
        expect(verb, 'typed-read');
        seen.add((fields['keys'] as List).length);
        if (seen.length == 1) return limited;
        return {'type': 'read_state', 'states': []};
      };
      await chats.visitReadPages(
        keys,
        current: () => true,
        visit: (page) async {
          await Future.wait([chats.readCounts(page), chats.readCounts(page)]);
        },
      );
      expect(seen, [64, 64, 64, 1]); // one definite refusal and three pages
      expect(wire.readPlans.single.isDisposed, isTrue);
      await expectLater(
        chats.readCounts(['c:active'], mark: 'last'),
        throwsA(isA<GrchatException>()),
      );
      expect(wire.calls.where((c) => c.$2 == 'typed-mark'), hasLength(1));
      await client.request(
        'read_state',
        fields: {
          'session_token': 'fixture',
          'scopes': [
            {'channel_id': 'active'},
          ],
          'extension': true,
        },
      );
      expect(wire.calls.last.$2, 'read_state');
      var valid = true;
      await chats.visitReadPages(
        keys,
        current: () => valid,
        visit: (_) async => valid = false,
      );
      expect(wire.readPlans.last.start, 64);
      await expectLater(
        chats.visitReadPages(
          keys,
          current: () => true,
          visit: (_) async => throw StateError('cancelled'),
        ),
        throwsStateError,
      );
      expect(wire.readPlans, hasLength(3));
      expect(wire.readPlans.every((p) => p.isDisposed), isTrue);
    },
  );

  for (final native in [false, true]) {
    test(
      'batch cancellation, revocation and receipts, native=$native',
      () async {
        resetFixturePreferences();
        final wire = _Transport();
        final client = NativeGrchatConnection.testing((_, _, _) async => wire);
        addTearDown(client.dispose);
        wire.input.add([_online(8)]);
        await client.connect('fixture', 8443);
        var reliable = true;
        final api = FileApi(
          client,
          Session(userId: 'id', nick: 'n', token: 'fixture'),
          recovery: () => reliable,
        );
        final path = File('picked.txt').absolute.path;
        const chunk = 24576;
        final content = Uint8List(chunk + 1);
        final alternative = Uint8List.fromList(content)..last = 1;
        final cursors = <_Upload>[];
        final commits = <String>[];
        final aborts = <String>[];
        var offers = 0;
        var received = 0;
        String? failure;
        var disk = content;
        wire.respond = (verb, fields) {
          switch (verb) {
            case 'file_offer':
              received = 0;
              return {
                'type': 'file_offered',
                'file_id': 'f${++offers}',
                'chunk_size': chunk,
              };
            case 'file_chunk':
              expect(native, isFalse);
              received += base64Decode(fields['data'] as String).length;
              return {'type': 'file_chunk_ok', 'received_bytes': received};
            case 'file_commit':
              commits.add(fields['file_id'] as String);
              if (failure != null) return {'type': 'error', 'code': failure};
              return {'type': 'message_sent', 'message_id': 'saved'};
            case 'file_abort':
              aborts.add(fields['file_id'] as String);
              return {'type': 'file_aborted'};
            default:
              fail('unexpected command $verb');
          }
        };
        wire.attachment = (scope, source, digest) async {
          expect(scope.generation, 8);
          expect(scope.size, content.length);
          expect(source, path);
          if (digest != sha256.convert(disk).toString()) {
            throw TransportFault.fileChanged;
          }
          final cursor = _Upload(() {
            received = received == 0 ? chunk : scope.size;
            return TransferBatch(
              completed: received,
              done: received == scope.size,
              data: Uint8List(0),
            );
          });
          cursors.add(cursor);
          return cursor;
        };

        Future<void> send(
          Uint8List bytes, {
          bool interrupt = false,
          Digest? reviewed,
        }) {
          disk = bytes;
          var active = true;
          return api.uploadFiles(
            dmId: 'target',
            text: 'caption',
            active: () => active,
            paths: native ? [path] : null,
            files: [
              (
                name: 'picked.txt',
                mime: 'text/plain',
                length: bytes.length,
                digest: reviewed,
                open: () => Stream.value(bytes),
              ),
            ],
            onProgress: (done) {
              if (interrupt && done > 0) active = false;
            },
          );
        }

        Matcher code(String value) => throwsA(
          isA<GrchatException>().having((e) => e.code, 'code', value),
        );
        final preferences = await SharedPreferences.getInstance();
        await expectLater(
          send(content, interrupt: true),
          throwsA(isA<MediaTransferCancelled>()),
        );
        expect(received, chunk);
        expect(aborts, ['f1']);
        expect(commits, isEmpty);
        expect(preferences.getKeys(), isEmpty);
        await expectLater(
          send(alternative, reviewed: sha256.convert(content)),
          code('BAD_DIGEST'),
        );
        expect(aborts, ['f1', 'f2']);
        expect(commits, isEmpty);
        failure = 'NOT_MEMBER';
        await expectLater(send(content), code('NOT_MEMBER'));
        expect(aborts.last, 'f3');
        expect(preferences.getKeys(), isEmpty);
        failure = 'SERVER_ERROR';
        await expectLater(send(content), code('BATCH_PENDING'));
        expect(offers, 4);
        expect(commits, ['f3', 'f4']);
        expect(preferences.getKeys(), hasLength(1));
        failure = null;
        final before = wire.calls.length;
        reliable = false;
        await expectLater(send(content), code('BATCH_PENDING'));
        expect(wire.calls, hasLength(before));
        reliable = true;
        final key = preferences.getKeys().single;
        final receipt = preferences.getStringList(key)!;
        await preferences.setStringList(key, ['wrong-id', receipt.last]);
        await expectLater(send(content), code('BATCH_PENDING'));
        expect(wire.calls, hasLength(before));
        await preferences.setStringList(key, receipt);
        await send(alternative);
        expect(commits.last, 'f5');
        expect(preferences.getKeys(), hasLength(1));
        await send(content);
        expect(offers, 5);
        expect(commits, ['f3', 'f4', 'f5', 'f4']);
        expect(preferences.getKeys(), isEmpty);
        expect(cursors, hasLength(native ? 4 : 0));
        expect(cursors.every((c) => c.isDisposed), isTrue);
      },
    );
  }

  test(
    'typed reads share the socket budget and keep extension fields',
    () async {
      final wire = _Transport();
      addTearDown(() => expect(wire.disposed, isTrue));
      final client = NativeGrchatConnection.testing((_, _, _) async => wire);
      addTearDown(client.dispose);
      wire.input.add([_online(8)]);
      await client.connect('fixture', 8443);
      var rateRejected = false;
      wire.respond = (verb, fields) {
        switch (verb) {
          case 'typed-login':
            return {
              'type': 'login_ok',
              'account_v': 1,
              'session_id': 's',
              'session_token': 'fixture',
              'user_id': 'user',
              'nick': 'name',
            };
          case 'typed-communities':
            return {'type': 'my_communities', 'communities': []};
          case 'typed-dialogs':
            if (!rateRejected) {
              rateRejected = true;
              return {
                'type': 'error',
                'code': 'RATE_LIMITED',
                'rate_scope': 'connection',
                'retry_after_ms': 2,
              };
            }
            return {
              'type': 'dm_list',
              'dms': [
                {'dm_id': 'target', 'members': [], 'pinned': true},
              ],
            };
          case 'dm_list':
            expect(fields['future_extension'], 12);
            return {'type': 'dm_list', 'dms': []};
          case 'history':
            return {'type': 'history', 'messages': []};
          default:
            fail('unexpected command $verb');
        }
      };
      final auth = AuthRepository(client);
      final session = await auth.login(login: 'name', password: 'synthetic');
      final chats = ChatRepository(client, session);
      expect(await auth.ensureSession(), isTrue);
      final reads = await Future.wait([chats.dmList(), chats.dmList()]);
      expect(reads.map((list) => list.single.id), ['target', 'target']);
      await client.request(
        'dm_list',
        fields: {'session_token': session.token, 'future_extension': 12},
      );
      await client.request(
        'history',
        reqId: 'original',
        fields: {'session_token': session.token, 'dm_id': 'target', 'limit': 1},
      );
      expect(wire.calls, [
        (8, 'typed-login', null),
        (8, 'typed-communities', null),
        (8, 'typed-dialogs', null),
        (8, 'typed-dialogs', null),
        (8, 'dm_list', null),
        (8, 'history', 'original'),
      ]);
    },
  );

  test(
    'a split native history keeps all messages in ascending order',
    () async {
      final wire = _Transport();
      final client = NativeGrchatConnection.testing((_, _, _) async => wire);
      addTearDown(client.dispose);
      wire.input.add([_online(8)]);
      await client.connect('fixture', 8443);
      final queries = <(int, String)>[];
      wire.respond = (verb, fields) {
        expect(verb, 'typed-history');
        expect(fields['scope'], 'dialog');
        expect(fields['id'], 'dm');
        queries.add((fields['limit'] as int, fields['before'] as String));
        if (queries.length == 1) {
          return {'type': 'error', 'code': 'FRAME_TOO_LARGE'};
        }
        return {
          'type': 'history',
          'messages': [
            for (final id in queries.length == 2 ? ['3'] : ['1', '2'])
              {'message_id': id, 'dm_id': 'dm', 'text': 'message-$id'},
          ],
        };
      };
      final chats = ChatRepository(
        client,
        Session(userId: 'id', nick: 'n', token: 'fixture'),
      );
      final page = await chats.historyDm('dm', beforeId: '4', limit: 3);
      expect(page.map((message) => message.id), ['1', '2', '3']);
      expect(page.last.text, 'message-3');
      expect(queries, [(3, '4'), (1, '4'), (2, '3')]);
      expect(wire.plan!.steps, [
        null,
        ['3'],
        ['1', '2'],
      ]);
      expect(wire.plan!.isDisposed, isTrue);
    },
  );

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

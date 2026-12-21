import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/transport/request_budget.dart';
import 'package:grchat_client/src/transport/server_sign.dart';

typedef _Reply = Map<String, dynamic>;
typedef _Sent = ({String type, String? reqId, _Reply fields});

class _Socket implements Socket {
  final _stream = StreamController<List<int>>();
  final ids = <String>[];
  void receive(_Reply message) =>
      _stream.add(utf8.encode('${jsonEncode(message)}\n'));

  @override
  void write(Object? object) {
    ids.add((jsonDecode(object as String) as _Reply)['req_id'] as String);
  }

  @override
  Stream<R> cast<R>() => _stream.stream.cast<R>();

  @override
  void destroy() => unawaited(_stream.close());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Wire {
  final calls = <_Sent>[];
  Future<_Reply> Function(_Sent)? respond;

  Future<_Reply> send(String type, {String? reqId, required _Reply fields}) {
    final request = (type: type, reqId: reqId, fields: fields);
    calls.add(request);
    return respond?.call(request) ?? Future.value({'type': 'ok'});
  }
}

class _Probe extends GrchatConnection {
  int generation = 1;
  final replies = <Completer<_Reply>>[];

  @override
  int get socketGeneration => generation;

  @override
  Future<_Reply> request(
    String type, {
    String? reqId,
    _Reply fields = const {},
  }) {
    expect(type, 'ping');
    final response = Completer<_Reply>();
    replies.add(response);
    return response.future;
  }
}

RequestBudget _budget(WidgetTester tester) => RequestBudget(
  nowMs: () => tester.binding.clock.now().millisecondsSinceEpoch,
);

void main() {
  test('a late reply cannot become a push or fulfil another request', () async {
    var socket = _Socket();
    final connection = GrchatConnection(
      connector: (_, _) async => socket,
      verifier: (_) async => ServerSigCheck.ok,
    );
    final pushes = <_Reply>[];
    final sub = connection.pushes.listen(pushes.add);
    Future<void> expire(String type, String id) => runZoned(
      () => expectLater(
        connection.request(type, reqId: id),
        throwsA(isA<TimeoutException>()),
      ),
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, delay, callback) => parent.createTimer(
          zone,
          delay == const Duration(seconds: 15)
              ? const Duration(milliseconds: 25)
              : delay,
          callback,
        ),
      ),
    );
    try {
      await connection.connect('localhost', 0);
      await expire('login', 'r0');
      await expectLater(
        connection.request('ping', reqId: 'r0'),
        throwsStateError,
      );
      final fresh = connection.request('ping');
      expect(socket.ids, ['r0', 'r1']);
      socket.receive({
        'type': 'login_ok',
        'req_id': 'r0',
        'session_token': 'fixture',
      });
      socket.receive({'type': 'login_ok', 'req_id': 'unknown'});
      socket.receive({'type': 'pong', 'req_id': 'r1'});
      final delivered = connection.pushes.first;
      socket.receive({'type': 'message_new'});
      expect((await fresh)['type'], 'pong');
      await delivered;
      expect(pushes, [
        {'type': 'message_new'},
      ]);
      for (var i = 0; i < 2; i++) {
        final reuse = connection.request('ping', reqId: 'r0');
        socket.receive({'type': 'pong', 'req_id': 'r0'});
        expect((await reuse)['type'], 'pong');
      }
      await expire('history', 'old');
      socket = _Socket();
      await connection.connect('localhost', 0);
      final next = connection.request('ping', reqId: 'old');
      socket.receive({'type': 'pong', 'req_id': 'old'});
      expect((await next)['type'], 'pong');
    } finally {
      await sub.cancel();
      await connection.dispose();
    }
  });

  test('only negotiated feature versions survive on one live socket', () async {
    final probe = _Probe();
    addTearDown(probe.dispose);
    final first = probe.serverFeatures();
    probe.replies.single.complete({'type': 'error', 'code': 'RATE_LIMITED'});
    expect((await first)['type'], 'error');
    final second = probe.serverFeatures();
    probe.replies.last.complete({
      'type': 'pong',
      'req_id': 'probe',
      'channel_posts_v': 1,
      'bad_v': 'wrong type',
      'ts': 1234,
    });
    final valid = await second;
    expect(valid, {'type': 'pong', 'channel_posts_v': 1});
    expect(await probe.serverFeatures(), valid);
    expect(probe.replies, hasLength(2));
    probe.generation++;
    final stale = probe.serverFeatures();
    probe.generation++;
    probe.replies.last.complete({'type': 'pong', 'social_v': 1});
    await expectLater(stale, throwsStateError);
    final updated = probe.serverFeatures();
    probe.replies.last.complete({'type': 'pong', 'social_v': 2});
    expect((await updated)['social_v'], 2);
    expect(probe.replies, hasLength(4));
    probe.generation = 0;
    for (var i = 0; i < 2; i++) {
      final result = probe.serverFeatures();
      probe.replies.last.complete({'type': 'pong'});
      expect((await result)['type'], 'pong');
    }
    expect(probe.replies, hasLength(6));
  });

  test(
    'only matching reads on the same side of a mutation are joined',
    () async {
      final budget = RequestBudget();
      final wire = _Wire();
      Future<_Reply> history(String session, int before, {String? reqId}) =>
          budget.request(
            'history',
            fields: {
              'session_token': session,
              'dm_id': 'room',
              'before_id': before,
            },
            reqId: reqId,
            send: wire.send,
          );
      final a = history('a', 1);
      final b = history('a', 1);
      final c = history('b', 1);
      final d = history('a', 2);
      final e = history('a', 1, reqId: 'explicit');
      expect(wire.calls, hasLength(4));
      final write = budget.request('message_edit', send: wire.send);
      final f = history('a', 1);
      expect(wire.calls, hasLength(6));
      budget.invalidateReads();
      final g = history('a', 1);
      expect(wire.calls, hasLength(7));
      await Future.wait([a, b, c, d, e, f, g, write]);
      await history('a', 1);
      expect(wire.calls, hasLength(8));
      await Future.wait([
        for (var i = 0; i < 2; i++)
          budget.request('missed_calls', send: wire.send),
      ]);
      expect(wire.calls, hasLength(10));
    },
  );

  testWidgets('a burst preserves capacity for writing and signaling', (
    t,
  ) async {
    final budget = _budget(t);
    final wire = _Wire();
    final queued = [
      for (var i = 0; i < 18; i++)
        budget.request(
          'dm_list',
          fields: {'session_token': '$i'},
          send: wire.send,
        ),
    ];
    expect(wire.calls, hasLength(17));
    await budget.request('post_comment_send', send: wire.send);
    await budget.request('post_react', send: wire.send);
    await budget.request('ice', send: wire.send);
    expect(wire.calls, hasLength(20));
    final comments = budget.request('post_comments', send: wire.send);
    await t.pump(const Duration(milliseconds: 999));
    expect(wire.calls, hasLength(20));
    await t.pump(const Duration(milliseconds: 1));
    expect(wire.calls.last.type, 'post_comments');
    await comments;
    await t.pump(const Duration(milliseconds: 1500));
    await Future.wait(queued);
    expect(wire.calls.last.type, 'dm_list');
  });

  testWidgets('an explicit read rejection observes the server wait once', (
    t,
  ) async {
    final budget = _budget(t);
    final wire = _Wire();
    wire.respond = (_) async => {
      'type': 'error',
      'code': 'RATE_LIMITED',
      'rate_scope': 'connection',
      'retry_after_ms': 730,
    };
    final result = budget.request('post_comments', send: wire.send);
    await t.pump();
    await t.pump(const Duration(milliseconds: 729));
    expect(wire.calls, hasLength(1));
    await t.pump(const Duration(milliseconds: 1));
    expect(wire.calls, hasLength(2));
    expect((await result)['code'], 'RATE_LIMITED');
    await t.pump(const Duration(seconds: 20));
    expect(wire.calls, hasLength(2));
  });

  testWidgets(
    'legacy read rejection recovers without retrying an ambiguous write',
    (t) async {
      final budget = _budget(t);
      final wire = _Wire();
      wire.respond = (request) async {
        if (request.type == 'message_send') {
          throw TimeoutException('lost reply');
        }
        if (wire.calls.length == 1 || request.type == 'post_comment_send') {
          return {'type': 'error', 'code': 'RATE_LIMITED'};
        }
        return {'type': 'post_comments'};
      };
      final read = budget.request('post_comments', send: wire.send);
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect((await read)['type'], 'post_comments');
      expect(
        (await budget.request('post_comment_send', send: wire.send))['code'],
        'RATE_LIMITED',
      );
      await expectLater(
        budget.request('message_send', send: wire.send),
        throwsA(isA<TimeoutException>()),
      );
      await t.pump(const Duration(seconds: 20));
      expect(wire.calls.map((c) => c.type), [
        'post_comments',
        'post_comments',
        'post_comment_send',
        'message_send',
      ]);
    },
  );

  testWidgets(
    'batch forwarding costs all messages and snapshots queued fields',
    (t) async {
      final budget = _budget(t);
      final wire = _Wire();
      await budget.request(
        'message_forward',
        send: wire.send,
        fields: {
          'source_message_ids': List.generate(7, (i) => '$i'),
          'comment': 'comment',
        },
      );
      final sources = ['original'];
      final pending = budget.request(
        'message_forward',
        send: wire.send,
        reqId: 'next',
        fields: {'source_message_ids': sources},
      );
      sources[0] = 'mutated';
      await expectLater(
        budget.request('message_forward', send: wire.send, reqId: 'next'),
        throwsStateError,
      );
      await budget.request('file_chunk', send: wire.send);
      await budget.request('file_read', send: wire.send);
      await t.pump(const Duration(milliseconds: 1249));
      expect(wire.calls, hasLength(3));
      await t.pump(const Duration(milliseconds: 1));
      await pending;
      expect(wire.calls.last.fields['source_message_ids'], ['original']);
      expect(wire.calls.last.reqId, 'next');
    },
  );

  testWidgets('message saturation leaves reads and signaling responsive', (
    t,
  ) async {
    final budget = _budget(t);
    final wire = _Wire();
    await budget.request(
      'message_forward',
      fields: {
        'source_message_ids': List.generate(7, (i) => '$i'),
        'comment': 'comment',
      },
      send: wire.send,
    );
    final batch = budget.request(
      'message_forward',
      fields: {
        'source_message_ids': ['a', 'b'],
      },
      send: wire.send,
    );
    final write = budget.request('message_send', send: wire.send);
    await budget.request('ping', send: wire.send);
    await budget.request('history', send: wire.send);
    await budget.request('call_offer', send: wire.send);
    expect(wire.calls.map((c) => c.type), [
      'message_forward',
      'ping',
      'history',
      'call_offer',
    ]);
    await t.pump(const Duration(milliseconds: 2500));
    await batch;
    expect(wire.calls.last.type, 'message_forward');
    await t.pump(const Duration(milliseconds: 1250));
    await write;
    expect(wire.calls.last.type, 'message_send');
  });

  testWidgets(
    'backpressure is finite and expired requests never hit the wire',
    (t) async {
      final budget = _budget(t);
      final wire = _Wire();
      final burst = [
        for (var i = 0; i < 50; i++)
          budget.request('history', fields: {'before_id': i}, send: wire.send),
      ];
      expect(wire.calls, hasLength(19));
      expect((await burst.last)['rate_scope'], 'client_queue');
      await t.pump(const Duration(seconds: 20));
      final results = await Future.wait(burst);
      expect(results.where((r) => r['type'] == 'ok').length, wire.calls.length);
      expect(wire.calls.length, lessThan(47));
      final total = wire.calls.length;
      await t.pump(const Duration(seconds: 20));
      expect(wire.calls, hasLength(total));
    },
  );

  testWidgets(
    'reset drops a queued retry and ignores a retired socket response',
    (t) async {
      final budget = _budget(t);
      final wire = _Wire();
      final late = Completer<_Reply>();
      wire.respond = (request) async => request.type == 'history'
          ? {'type': 'error', 'code': 'RATE_LIMITED'}
          : await late.future;
      final old = expectLater(
        budget.request('message_send', reqId: 'id', send: wire.send),
        throwsStateError,
      );
      final retry = expectLater(
        budget.request('history', send: wire.send),
        throwsStateError,
      );
      await t.pump();
      budget.reset();
      wire.respond = null;
      final next = await budget.request(
        'history',
        reqId: 'id',
        send: wire.send,
      );
      expect(next['type'], 'ok');
      late.complete({
        'type': 'error',
        'code': 'RATE_LIMITED',
        'rate_scope': 'connection',
      });
      await t.pump();
      await Future.wait([old, retry]);
      await budget.request('history', send: wire.send);
      await t.pump(const Duration(seconds: 20));
      expect(wire.calls, hasLength(4));
    },
  );
}

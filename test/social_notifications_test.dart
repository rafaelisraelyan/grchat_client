import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/social_notifications.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Json = Map<String, dynamic>;
typedef _Answer = FutureOr<_Json> Function(String type, _Json fields);

const _modern = {'type': 'pong', 'social_v': 1, 'social_notifications_v': 1};
const _fail = {'type': 'error', 'code': 'BUSY'};

_Json _edge(
  String id, {
  String kind = 'friend',
  String status = 'pending',
  bool read = false,
  bool outgoing = false,
  String? target,
}) => {
  'id': id,
  'nick': 'peer-$id',
  'kind': kind,
  'status': status,
  'seen': read,
  'outgoing': outgoing,
  'target_id': ?target,
  'created_at': '2026-01-03T02:01:00Z',
};

_Json _page(
  List<_Json> items, {
  int? pending,
  int? unread,
  String? cursor,
  int? expires,
}) => {
  'type': 'social_notifications_ok',
  'items': items,
  'pending_count': pending ?? items.length,
  'unread_count': unread ?? pending ?? items.length,
  'cursor': ?cursor,
  'next_expiry_ms': ?expires,
};

class _Wire extends GrchatConnection {
  _Wire(this.answer, {this.features = _modern});
  final _Json features;
  final _Answer answer;
  final events = StreamController<_Json>.broadcast(sync: true);
  final changes = StreamController<ConnStatus>.broadcast(sync: true);
  final calls = <(String, _Json)>[];
  int generation = 1;

  int count(String type) => calls.where((c) => c.$1 == type).length;
  void wake({bool privacy = false}) =>
      events.add({'type': 'social_changed', 'privacy': privacy});
  @override
  Stream<_Json> get pushes => events.stream;
  @override
  Stream<ConnStatus> get status => changes.stream;
  @override
  bool get isOpen => generation > 0;
  @override
  int get socketGeneration => generation;
  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    calls.add((type, fields));
    if (type == 'ping') return features;
    return answer(type, fields);
  }

  @override
  Future<void> dispose() async {
    await changes.close();
    await events.close();
    await super.dispose();
  }
}

Session _session(String id) =>
    Session(userId: id, nick: id, token: 'session-$id');

Future<ProviderContainer> _open(_Wire wire) async {
  final container = ProviderContainer(
    overrides: [connectionProvider.overrideWithValue(wire)],
  );
  addTearDown(wire.dispose);
  addTearDown(container.dispose);
  container.read(sessionProvider.notifier).set(_session('one'));
  container.listen(
    socialNotificationsProvider,
    (_, _) {},
    fireImmediately: true,
  );
  await pumpEventQueue();
  return container;
}

void main() {
  final provider = socialNotificationsProvider;
  test('unread and pending differ, two devices converge and a duplicate tap cannot resend', () async {
    var seen = false, closed = false;
    final gate = Completer<void>();
    late _Wire a, b;
    Future<_Json> answer(String type, _Json fields) async {
      if (type == 'social_notifications') {
        return _page(
          closed ? [] : [_edge('one', read: seen)],
          unread: seen ? 0 : 1,
        );
      }
      if (type == 'social_read') {
        await gate.future;
        seen = true;
        a.wake();
        b.wake();
        b.wake();
        return {'type': 'social_read_ok'};
      }
      if (type == 'social_decide') {
        closed = true;
        a.wake();
        b.wake();
        return {'type': 'social_decide_ok', 'state': 'declined'};
      }
      return _fail;
    }

    a = _Wire(answer);
    b = _Wire(answer);
    final first = await _open(a);
    final second = await _open(b);
    final center = first.read(provider.notifier);
    final item = first.read(provider).pending.single;
    expect(first.read(provider).unreadCount, 1);
    final read = center.act(item, 'read');
    expect(first.read(provider).changing, {'one'});
    expect(await center.act(item, 'read'), isNull);
    expect(a.count('social_read'), 1);
    expect(a.calls.last.$2['event_stamp'], item.created);
    gate.complete();
    expect(await read, 'seen');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(b.count('social_notifications'), 2);
    for (final device in [first, second]) {
      expect(device.read(provider).pending.single.seen, isTrue);
      expect(device.read(provider).unreadCount, 0);
      expect(device.read(provider).pendingCount, 1);
    }
    expect(
      await center.act(first.read(provider).pending.single, 'decline'),
      'declined',
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(second.read(provider).pending, isEmpty);
    expect(first.read(provider).pendingCount, 0);
    expect(a.count('social_decide'), 1);
    expect(first.read(provider).changing, isEmpty);
  });

  test('history is lazy, both views have independent page cursors and preserve aggregate counts', () async {
    final wire = _Wire((type, f) {
      final next = f['cursor'];
      if (f['view'] == 'history') {
        return _page(
          [
            if (next == null)
              _edge('revoked', status: 'revoked')
            else
              _edge(
                'member',
                kind: 'group',
                status: 'accepted',
                target: 'team',
              ),
          ],
          pending: 2,
          unread: 1,
          cursor: next == null ? 'history' : null,
        );
      }
      return _page(
        [if (next == null) _edge('b') else _edge('a', read: true)],
        pending: 2,
        unread: 1,
        cursor: next == null ? 'pending' : null,
      );
    });
    final container = await _open(wire);
    final center = container.read(provider.notifier);
    expect(container.read(provider).pendingCount, 2);
    expect(container.read(provider).countsExact, isTrue);
    expect(container.read(provider).historyLoaded, isFalse);
    expect(wire.count('social_notifications'), 1);
    await center.loadHistory();
    expect(container.read(provider).history.single.actions, isEmpty);
    await center.more(history: true);
    expect(wire.calls.last.$2['cursor'], 'history');
    await center.more();
    expect(wire.calls.last.$2['cursor'], 'pending');
    final state = container.read(provider);
    expect(state.hasMorePending || state.hasMoreHistory, isFalse);
    expect(state.history.last.targetId, 'team');
    expect(state.unreadCount, 1);
    expect(state.pending.map((i) => i.id), ['b', 'a']);
    expect(state.history.map((i) => i.id), ['revoked', 'member']);
  });

  test('older social_v uses both existing filters and never overstates a partial count', () async {
    var read = false;
    final wire = _Wire((type, f) {
      if (type == 'social_read') {
        read = true;
        return {'type': 'social_read_ok'};
      }
      final friends = f['filter'] == 'friends', first = f['cursor'] == null;
      return {
        'type': 'social_feed_ok',
        if (friends && first) 'cursor': 'friends-next',
        'items': [
          if (friends && first) _edge('already', status: 'accepted'),
          if (friends && !first) _edge('friend'),
          if (!friends) _edge('incoming', kind: 'community', read: read),
          if (!friends) _edge('outgoing', kind: 'group', outgoing: true),
        ],
      };
    }, features: const {'type': 'pong', 'social_v': 1});
    final container = await _open(wire);
    final center = container.read(provider.notifier);
    final initial = container.read(provider);
    expect(initial.modern, isFalse);
    expect(initial.available, isTrue);
    expect(initial.countsExact, isFalse);
    expect(initial.pendingCount, 1);
    expect(initial.history, hasLength(2));
    await center.more();
    expect(container.read(provider).pendingCount, 2);
    expect(container.read(provider).countsExact, isTrue);
    expect(
      wire.calls.where((c) => c.$1 == 'social_feed').map((c) => c.$2['filter']),
      ['friends', 'invitations', 'friends'],
    );
    final item = container
        .read(provider)
        .pending
        .firstWhere((i) => i.id == 'incoming');
    expect(await center.act(item, 'read'), 'seen');
    final readCall = wire.calls.singleWhere((c) => c.$1 == 'social_read');
    expect(readCall.$2.containsKey('event_stamp'), isFalse);
    expect(wire.count('social_notifications'), 0);
  });

  test('unsupported servers receive only a capability check', () async {
    final wire = _Wire((_, _) => _fail, features: const {'type': 'pong'});
    final c = await _open(wire);
    expect(c.read(provider).available, isFalse);
    expect(c.read(provider).loading, isFalse);
    expect(wire.calls.map((c) => c.$1), ['ping']);
  });

  test(
    'privacy invalidation clears rows immediately even if the next page fails',
    () async {
      var failed = false;
      final wire = _Wire((_, _) => failed ? _fail : _page([_edge('x')]));
      final c = await _open(wire);
      final center = c.read(provider.notifier);
      failed = true;
      await center.refresh();
      expect(c.read(provider).error, isNotNull);
      expect(c.read(provider).pending.single.id, 'x');
      expect(c.read(provider).countsExact, isFalse);
      wire.wake(privacy: true);
      expect(c.read(provider).pending, isEmpty);
      expect(c.read(provider).unreadCount, 0);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(c.read(provider).pending, isEmpty);
      expect(c.read(provider).error, isNotNull);
    },
  );

  test('a failed write is never replayed, an acknowledged read survives refresh failure', () async {
    var failure = false;
    final wire = _Wire((type, f) {
      if (type == 'social_decide') throw TimeoutException('lost reply');
      if (type == 'social_read') {
        failure = true;
        return {'type': 'social_read_ok'};
      }
      return failure ? _fail : _page([_edge('x')]);
    });
    final c = await _open(wire);
    final center = c.read(provider.notifier);
    final item = c.read(provider).pending.single;
    expect(await center.act(item, 'accept'), isNull);
    expect(wire.count('social_decide'), 1);
    expect(c.read(provider).error, isNotNull);
    expect(c.read(provider).pending.single, item);
    expect(await center.act(item, 'read'), 'seen');
    expect(c.read(provider).error, isNotNull);
    expect(c.read(provider).pending.single.seen, isTrue);
    expect(c.read(provider).unreadCount, 0);
    expect(c.read(provider).pendingCount, 1);
    expect(wire.count('social_decide'), 1);
  });

  test('a response for another account cannot enter the new inbox', () async {
    final old = Completer<_Json>();
    final wire = _Wire(
      (_, f) => f['session_token'] == 'session-one'
          ? old.future
          : _page([_edge('new')]),
    );
    final c = await _open(wire);
    expect(c.read(provider).loading, isTrue);
    c.read(sessionProvider.notifier).set(_session('two'));
    expect(c.read(provider).pending, isEmpty);
    await pumpEventQueue();
    expect(c.read(provider).pending.single.id, 'new');
    old.complete(_page([_edge('secret')]));
    await pumpEventQueue();
    expect(c.read(provider).pending.single.id, 'new');
    c.read(sessionProvider.notifier).set(null);
    expect(c.read(provider).pending, isEmpty);
    expect(wire.events.hasListener, isFalse);
    expect(wire.changes.hasListener, isFalse);
  });

  test(
    'reconnect discards the old generation and loads the replacement socket',
    () async {
      final old = Completer<_Json>();
      var replaced = false;
      final wire = _Wire(
        (_, _) => replaced ? _page([_edge('live')]) : old.future,
      );
      final c = await _open(wire);
      wire.generation = 0;
      wire.changes.add(ConnStatus.offline);
      replaced = true;
      wire.generation = 2;
      wire.changes.add(ConnStatus.connected);
      old.complete(_page([_edge('stale')]));
      await pumpEventQueue();
      expect(c.read(provider).pending.single.id, 'live');
      expect(c.read(provider).error, isNull);
      expect(wire.count('ping'), 2);
    },
  );

  test(
    'expiry rechecks server time once and moves the invitation to history',
    () async {
      var expired = false;
      final wire = _Wire((type, f) {
        if (f['view'] == 'history') {
          return _page([
            if (expired) _edge('x', status: 'expired', kind: 'group'),
          ], pending: expired ? 0 : 1);
        }
        return expired
            ? _page([])
            : _page([_edge('x', kind: 'group')], expires: 5);
      });
      final c = await _open(wire);
      await c.read(provider.notifier).loadHistory();
      expired = true;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(c.read(provider).history.single.status, 'expired');
      expect(c.read(provider).pending, isEmpty);
      expect(c.read(provider).pendingCount, 0);
      expect(wire.count('social_notifications'), 5);
    },
  );

  test(
    'invalid count or non-social row cannot replace a known-good snapshot',
    () async {
      final replies = [
        _page([_edge('present')]),
        _page([_edge('forged', kind: 'post')]),
        _page([], pending: 0, unread: 1),
      ];
      final wire = _Wire((_, _) => replies.removeAt(0));
      final c = await _open(wire);
      for (var i = 0; i < 2; ++i) {
        await c.read(provider.notifier).refresh();
        expect(c.read(provider).pending.single.id, 'present');
        expect(c.read(provider).error, isNotNull);
      }
    },
  );
}

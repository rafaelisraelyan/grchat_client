import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'fixture_preferences.dart';

typedef _Json = Map<String, dynamic>;
Session _account() => Session(userId: 'same', nick: 'n', token: 'fixture');

class _Wire extends GrchatConnection {
  final incoming = StreamController<_Json>.broadcast(sync: true);
  final pages = <List<String>>[];
  final marks = <String>[];
  int generation = 1;
  FutureOr<_Json> Function(List<String>)? answer;
  void Function()? duringList;

  @override
  int get socketGeneration => generation;
  @override
  Stream<_Json> get pushes => incoming.stream;

  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    switch (type) {
      case 'dm_list':
        duringList?.call();
        return {
          'type': type,
          'dms': [
            for (var i = 0; i < 65; i++) {'dm_id': '$i'},
          ],
        };
      case 'history':
        return {
          'type': type,
          'messages': [
            {
              'message_id': 'visible',
              'dm_id': fields['dm_id'],
              'text': 'fixture',
            },
          ],
        };
      case 'read_state':
        final ids = [
          for (final m in fields['scopes'] as List)
            (m['dm_id'] ?? m['channel_id']) as String,
        ];
        pages.add(ids);
        return answer?.call(ids) ?? _snapshot(ids);
      case 'read_mark':
        final id = fields['dm_id'] as String;
        marks.add(id);
        return {
          'type': 'read_marked',
          'states': [
            {'dm_id': id, 'unread': 0},
          ],
        };
      default:
        return {'type': 'ok'};
    }
  }

  @override
  Future<void> dispose() async {
    await incoming.close();
    await super.dispose();
  }
}

_Json _snapshot(List<String> ids) => {
  'type': 'read_state',
  'states': [
    for (final id in ids)
      {'dm_id': id, 'unread': 3, 'first_unread_id': 'first-$id'},
  ],
};

Future<ProviderContainer> _start(
  _Wire wire, {
  bool supports = true,
  bool relogin = false,
}) async {
  resetFixturePreferences();
  addTearDown(wire.dispose);
  final c = ProviderContainer(
    overrides: [
      connectionProvider.overrideWithValue(wire),
      messageFeaturesProvider.overrideWith(
        (_) async => {if (supports) 'read_state_v'},
      ),
    ],
  );
  addTearDown(c.dispose);
  c.read(sessionProvider.notifier).set(_account());
  await c.read(messageFeaturesProvider.future);
  if (relogin) {
    wire.duringList = () => c.read(sessionProvider.notifier).set(_account());
  }
  await c.read(homeStateProvider.notifier).init();
  await Future<void>.delayed(Duration.zero);
  expect(c.read(homeStateProvider).error, isNull);
  expect(c.read(homeStateProvider).messages.single.id, 'visible');
  return c;
}

void main() {
  test(
    'a previous login cannot start a refresh after fetching dialogs',
    () async {
      final wire = _Wire();
      final c = await _start(wire, relogin: true);
      expect(wire.pages, isEmpty);
      wire.duringList = null;
      await c.read(homeStateProvider.notifier).init();
      await Future<void>.delayed(Duration.zero);
      expect(wire.pages.map((p) => p.length), [64, 1]);
    },
  );

  test(
    'Dart pages keep order and discard duplicate keys, including final page',
    () async {
      final wire = _Wire();
      addTearDown(wire.dispose);
      final repo = ChatRepository(wire, _account());
      final keys = [for (var i = 0; i < 129; i++) 'd:$i'];
      final seen = <String>[];
      await repo.visitReadPages(
        [...keys, 'd:11'],
        current: () => true,
        visit: (page) async {
          seen.addAll(page);
          await repo.readCounts(page);
        },
      );
      expect(seen, keys);
      expect(wire.pages.map((p) => p.length), [64, 64, 1]);
      wire.pages.clear();
      await repo.visitReadPages(
        keys,
        current: () => true,
        visit: (page) async {
          await repo.readCounts(page);
          wire.generation++;
        },
      );
      expect(wire.pages, hasLength(1));
    },
  );

  test('bad pages never publish partial anchors, absent scopes clear stale markers', () async {
    final wire = _Wire();
    addTearDown(wire.dispose);
    final repo = ChatRepository(wire, _account());
    final first = {'d:1': 'old', 'd:other': 'untouched'};
    const good = {'dm_id': '1', 'unread': 2, 'first_unread_id': 'new'};
    for (final rows in [
      [good, good],
      [
        good,
        {'dm_id': '2', 'unread': -1},
      ],
      [
        good,
        {'dm_id': '2', 'unread': 1001},
      ],
      [
        good,
        {'dm_id': '2', 'unread': 2.5},
      ],
      [
        good,
        {'dm_id': '2', 'channel_id': '2', 'unread': 1},
      ],
      [
        good,
        {'dm_id': '2', 'unread': 0, 'first_unread_id': 'bad'},
      ],
      [
        {'dm_id': 'foreign', 'unread': 1},
      ],
      [
        for (var i = 0; i < 65; i++) {'dm_id': '$i', 'unread': 1},
      ],
    ]) {
      wire.answer = (_) => {'type': 'read_state', 'states': rows};
      await expectLater(
        repo.readCounts(['d:1', 'd:2'], first: first),
        throwsA(isA<GrchatException>()),
      );
      expect(first, {'d:1': 'old', 'd:other': 'untouched'});
    }
    wire.answer = (_) => {'type': 'read_state', 'states': []};
    expect(await repo.readCounts(['d:1'], first: first), isEmpty);
    expect(first, {'d:other': 'untouched'});
    wire.answer = (_) {
      wire.generation++;
      return _snapshot(['1']);
    };
    await expectLater(repo.readCounts(['d:1'], first: first), throwsStateError);
    expect(first, {'d:other': 'untouched'});
    await expectLater(
      repo.readCounts(['d:1', 'd:2'], mark: 'm'),
      throwsArgumentError,
    );
    await expectLater(
      repo.readCounts(List.filled(65, 'd:1')),
      throwsArgumentError,
    );
    expect(wire.marks, isEmpty);
  });

  for (final key in ['0', '64']) {
    test(
      'an explicit mark wins over an earlier snapshot of scope $key',
      () async {
        final original = Completer<_Json>();
        final wire = _Wire()..answer = (_) => original.future;
        final c = await _start(wire);
        final home = c.read(homeStateProvider.notifier);
        expect(wire.pages.single, hasLength(64));
        if (key != '0') await home.selectDm(c.read(homeStateProvider).dms.last);
        await home.markRead(c.read(homeStateProvider).messages.single);
        wire.answer = null;
        original.complete(_snapshot(wire.pages.first));
        await Future<void>.delayed(Duration.zero);
        expect(wire.marks, [key]);
        expect(c.read(homeStateProvider).unread['d:$key'], isNull);
        expect(home.firstUnread['d:$key'], isNull);
        expect(home.firstUnread['d:1'], 'first-1');
        expect(wire.pages.length, key == '0' ? 2 : 1);
      },
    );
  }

  for (final target in ['1', '64']) {
    test(
      'a failed 64-scope snapshot preserves an earlier queued push for $target',
      () async {
        final wire = _Wire();
        final c = await _start(wire);
        final home = c.read(homeStateProvider.notifier);
        wire.pages.clear();
        wire.incoming.add({'type': 'read_changed', 'dm_id': target});
        wire.answer = (ids) {
          if (ids.length > 1) throw StateError('snapshot unavailable');
          return {
            'type': 'read_state',
            'states': [
              {'dm_id': target, 'unread': 7, 'first_unread_id': 'updated'},
            ],
          };
        };
        await home.init();
        await Future<void>.delayed(const Duration(milliseconds: 540));
        expect(wire.pages.map((p) => p.length), [64, 1]);
        expect(wire.pages.last, [target]);
        expect(c.read(homeStateProvider).unread['d:$target'], 7);
        expect(home.firstUnread['d:$target'], 'updated');
        expect(c.read(homeStateProvider).unread['d:2'], 3);
      },
    );
  }

  test(
    'a successful snapshot consumes pending changes without a third page',
    () async {
      final wire = _Wire();
      final c = await _start(wire);
      final home = c.read(homeStateProvider.notifier);
      wire.pages.clear();
      wire.incoming.add({'type': 'read_changed', 'dm_id': '64'});
      await home.init();
      await Future<void>.delayed(const Duration(milliseconds: 540));
      expect(wire.pages.map((p) => p.length), [64, 1]);
      expect(c.read(homeStateProvider).unread['d:64'], 3);
      expect(home.firstUnread['d:64'], 'first-64');
    },
  );

  for (final change in ['reconnect', 'same-user login', 'switch back']) {
    test('first page completion is retired by $change', () async {
      final original = Completer<_Json>();
      final wire = _Wire()..answer = (_) => original.future;
      final c = await _start(wire);
      final initial = c.read(sessionProvider);
      if (change == 'reconnect') {
        wire.generation++;
      } else {
        c.read(sessionProvider.notifier).set(_account());
        if (change == 'switch back') {
          c.read(sessionProvider.notifier).set(initial);
        }
      }
      original.complete(_snapshot(wire.pages.single));
      await Future<void>.delayed(Duration.zero);
      expect(c.read(homeStateProvider).unread, isEmpty);
      expect(c.read(homeStateProvider.notifier).firstUnread, isEmpty);
      expect(wire.pages, hasLength(1));
    });
  }

  test(
    'a pending push does not leak into a replacement socket or login',
    () async {
      final wire = _Wire();
      final c = await _start(wire);
      wire.pages.clear();
      void push(String id) =>
          wire.incoming.add({'type': 'read_changed', 'dm_id': id});
      push('0');
      wire.generation++;
      push('1');
      c.read(sessionProvider.notifier).set(_account());
      push('2');
      push('2');
      push('0');
      await c
          .read(homeStateProvider.notifier)
          .markRead(c.read(homeStateProvider).messages.single);
      await Future<void>.delayed(const Duration(milliseconds: 510));
      expect(wire.pages, [
        ['2'],
      ]);
      expect(wire.marks, ['0']);
      expect(c.read(homeStateProvider).unread['d:0'], isNull);
    },
  );

  test(
    'a legacy server never receives a read_state or read_mark command',
    () async {
      final wire = _Wire();
      final c = await _start(wire, supports: false);
      wire.incoming.add({'type': 'read_changed', 'dm_id': '0'});
      await expectLater(
        c
            .read(homeStateProvider.notifier)
            .markRead(c.read(homeStateProvider).messages.single),
        throwsStateError,
      );
      expect(wire.pages, isEmpty);
      expect(wire.marks, isEmpty);
    },
  );
}

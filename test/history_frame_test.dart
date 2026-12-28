import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

final _session = Session(userId: 'owner', nick: 'Owner', token: 'fixture');

class _Wire extends GrchatConnection {
  int capacity = 100;
  int generation = 1;
  bool disconnect = false;
  final reads = <(int, String?)>[];

  @override
  int get socketGeneration => generation;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    expect(type, 'history');
    final limit = fields['limit'] as int;
    final cursor = fields['before_id'] as String?;
    reads.add((limit, cursor));
    if (disconnect) generation++;
    if (limit > capacity) {
      return {'type': 'error', 'code': 'FRAME_TOO_LARGE'};
    }
    final end = cursor == null ? 137 : int.parse(cursor);
    return {
      'messages': [
        for (var i = (end - limit).clamp(0, end); i < end; i++)
          {'message_id': '$i', 'author_id': 'owner', 'text': 'item $i'},
      ],
    };
  }
}

class _History extends HomeState {
  @override
  HomeData build() => super.build().copyWith(loading: false);

  void open({int count = 100, bool broadcast = false, bool media = false}) {
    state = state.copyWith(
      scope: ChannelScope(
        null,
        Channel(id: 'a', name: 'chat', type: broadcast ? 'broadcast' : 'text'),
      ),
      messages: [
        for (var i = 137; i < 137 + count; i++)
          Message(
            id: '$i',
            authorId: 'owner',
            authorNick: 'Owner',
            text: 'message $i',
            createdAt: '',
            kind: media && i == 137 ? 'video_note' : 'text',
          ),
      ],
      hasMore: true,
    );
  }
}

void main() {
  test(
    'split a large page without dropping rows or losing the oldest cursor',
    () async {
      final wire = _Wire()..capacity = 25;
      addTearDown(wire.dispose);
      final repo = ChatRepository(wire, _session);
      final full = await repo.historyDm('dm', limit: 100);
      expect(full.map((m) => m.id), List.generate(100, (i) => '${37 + i}'));
      expect(wire.reads, [
        (100, null),
        (50, null),
        (25, null),
        (25, '112'),
        (50, '87'),
        (25, '87'),
        (25, '62'),
      ]);
      final older = await repo.historyDm(
        'dm',
        limit: 100,
        beforeId: full.first.id,
      );
      expect(older.map((m) => m.id), List.generate(37, (i) => '$i'));
      expect(wire.reads.length, 11);
    },
  );

  test('never retry a split page on a replacement socket', () async {
    final wire = _Wire()
      ..capacity = 0
      ..disconnect = true;
    addTearDown(wire.dispose);
    final repo = ChatRepository(wire, _session);
    await expectLater(repo.historyChannel('room'), throwsStateError);
    expect(wire.reads, [(50, null)]);
  });

  test('never publish successful history from a retired generation', () async {
    final wire = _Wire()..disconnect = true;
    addTearDown(wire.dispose);
    final repo = ChatRepository(wire, _session);
    await expectLater(repo.historyDm('dm'), throwsStateError);
    expect(wire.reads, [(50, null)]);
  });

  for (final capable in [false, true]) {
    test('deep pages use the negotiated size, capability=$capable', () async {
      final wire = _Wire();
      addTearDown(wire.dispose);
      final c = ProviderContainer(
        overrides: [
          connectionProvider.overrideWithValue(wire),
          chatRepositoryProvider.overrideWithValue(
            ChatRepository(wire, _session),
          ),
          messageFeaturesProvider.overrideWith(
            (ref) async => {if (capable) 'history_page_v'},
          ),
          homeStateProvider.overrideWith(_History.new),
        ],
      );
      addTearDown(c.dispose);
      c.read(sessionProvider.notifier).set(_session);
      await c.read(messageFeaturesProvider.future);
      final home = c.read(homeStateProvider.notifier) as _History;
      home.open(count: 50);
      expect(await home.loadOlder(), 50);
      home.open(media: true);
      expect(await home.loadOlder(), 50);
      home.open(broadcast: true);
      expect(await home.loadOlder(), 50);
      home.open();
      expect(await home.loadOlder(), capable ? 100 : 50);
      expect(wire.reads.map((v) => v.$1), [50, 50, 50, capable ? 100 : 50]);

      home.open();
      final original = c.read(homeStateProvider).messages;
      wire.capacity = 0;
      expect(await home.loadOlder(), 0);
      final failed = c.read(homeStateProvider);
      expect(failed.error, HomeState.historyFrameError);
      expect(failed.messages, same(original));
      expect(failed.loadingOlder, isFalse);
      expect(failed.hasMore, isTrue);
      expect(wire.reads.length, 7);
      wire.capacity = 25;
      expect(await home.loadOlder(), capable ? 100 : 50);
      expect(c.read(homeStateProvider).error, isNull);
    });
  }
}

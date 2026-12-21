import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/social_publications.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Json = Map<String, dynamic>;
final _now = DateTime.utc(2026, 1, 1);
_Json _data(
  String id,
  String source, {
  int age = 0,
  bool seen = false,
  bool friend = false,
}) => {
  'kind': 'post',
  'id': id,
  'channel_id': source,
  'nick': 'author',
  'snippet': 'Publication',
  'activity': friend,
  'seen': seen,
  'created_at': _now.subtract(Duration(hours: age)).toIso8601String(),
};

class _Peer extends GrchatConnection {
  _Peer({this.modern = true});
  final bool modern;
  final calls = <(String, _Json)>[];
  final reply = Completer<_Json>();
  int generation = 1;

  @override
  int get socketGeneration => generation;
  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    if (type == 'ping') {
      return {
        'type': 'pong',
        'social_v': 1,
        if (modern) 'social_publications_v': 1,
      };
    }
    calls.add((type, fields));
    return reply.future;
  }
}

Session _session(String id) =>
    Session(userId: id, nick: id, token: 'session-$id');

ProviderContainer _scope(_Peer peer) {
  final scope = ProviderContainer(
    overrides: [connectionProvider.overrideWithValue(peer)],
  );
  addTearDown(peer.dispose);
  addTearDown(scope.dispose);
  scope.read(sessionProvider.notifier).set(_session('one'));
  return scope;
}

void main() {
  test(
    'subscription chronology excludes DM and sorts ties, friends only activity',
    () {
      final rank = _scope(_Peer())
          .read(publicationPreferencesProvider.notifier);
      final items = [
        DiscoveryItem(_data('aa', 'a', friend: true)),
        DiscoveryItem(_data('zz', 'b')),
        DiscoveryItem(_data('aa', 'a', friend: true)),
        DiscoveryItem({..._data('xx', 'b'), 'kind': 'mention', 'dm_id': 'd'}),
        DiscoveryItem({..._data('yy', 'c'), 'dm_id': 'd'}),
        DiscoveryItem(_data('cc', 'c', age: 1, friend: true)),
      ];
      rank.hide(items.first);
      expect(
        rank
            .rank(items, mode: PublicationMode.subscriptions, asOf: _now)
            .map((x) => x.item.id),
        ['zz', 'aa', 'cc'],
      );
      expect(
        rank
            .rank(items, mode: PublicationMode.friends, asOf: _now)
            .map((x) => x.item.id),
        ['aa', 'cc'],
      );
      final personal = rank.rank(
        items,
        mode: PublicationMode.forYou,
        asOf: _now,
      );
      expect(personal.map((x) => x.item.id), ['cc', 'zz']);
      expect(personal.first.reason, PublicationReason.friend);
    },
  );

  test('account replacement discards an otherwise successful page', () async {
    final peer = _Peer();
    final scope = _scope(peer);
    final repo = scope.read(socialPublicationsRepositoryProvider);
    final response = repo.page(PublicationMode.forYou);
    await pumpEventQueue();
    scope.read(sessionProvider.notifier).set(_session('two'));
    peer.reply.complete({
      'type': 'social_publications_ok',
      'mode': 'for_you',
      'items': [_data('id', 'post')],
      'as_of': _now.toIso8601String(),
    });
    await expectLater(response, throwsStateError);
    await expectLater(repo.page(PublicationMode.forYou), throwsStateError);
    expect(peer.calls, hasLength(1));
  });

  test('cold start, fairness across merged pages and explanations', () {
    final rank = _scope(_Peer()).read(publicationPreferencesProvider.notifier);
    expect(rank.rank([], mode: PublicationMode.forYou, asOf: _now), isEmpty);
    final items = [
      for (var i = 0; i < 80; i++) DiscoveryItem(_data('busy-$i', 'a')),
      DiscoveryItem(_data('b1', 'b', age: 8)),
      DiscoveryItem(_data('b2', 'b', age: 30)),
      DiscoveryItem(_data('c1', 'c', age: 48)),
      DiscoveryItem(_data('c2', 'c', age: 50)),
    ];
    final ranked = rank.rank(items, mode: PublicationMode.forYou, asOf: _now);
    expect(ranked.take(6).map((x) => x.item.channelId), [
      'a',
      'b',
      'c',
      'a',
      'b',
      'c',
    ]);
    expect(ranked.first.reason, PublicationReason.recent);
    expect(ranked.map((x) => x.item.id).toSet().length, 84);
    expect(ranked.every((x) => x.reason.label.isNotEmpty), isTrue);
  });

  test(
    'only opt-in visits and feedback influence ranking, no behavioral request',
    () {
      final peer = _Peer();
      final scope = _scope(peer);
      final rank = scope.read(publicationPreferencesProvider.notifier);
      final fresh = DiscoveryItem(_data('fresh', 'a'));
      final older = DiscoveryItem(_data('older', 'b', age: 2));
      RankedPublication first() => rank
          .rank([fresh, older], mode: PublicationMode.forYou, asOf: _now)
          .first;
      rank.visit('b');
      rank.visit('b');
      rank.saved(older, active: true);
      rank.reaction(older, active: true);
      expect(first().item.id, 'fresh');
      rank.configure(
        const PublicationPreferences(visits: true, feedback: true),
      );
      expect(first().item.id, 'fresh');
      rank.visit('b');
      rank.visit('b');
      expect(first().reason, PublicationReason.visit);
      rank.configure(const PublicationPreferences(feedback: true));
      expect(first().item.id, 'fresh');
      rank.reaction(older, active: true);
      expect(first().reason, PublicationReason.reaction);
      rank.reaction(older, active: false);
      rank.saved(older, active: true);
      expect(first().reason, PublicationReason.saved);
      rank.configure(const PublicationPreferences());
      rank.configure(
        const PublicationPreferences(visits: true, feedback: true),
      );
      expect(first().item.id, 'fresh');
      expect(peer.calls, isEmpty);
    },
  );

  test('negative feedback, explicit reset, session isolation and bounded hidden set', () {
    final scope = _scope(_Peer());
    final rank = scope.read(publicationPreferencesProvider.notifier);
    final post = DiscoveryItem(_data('post', 'a'));
    rank.hide(post);
    expect(rank.isHidden(post), isTrue);
    rank.unhide(post);
    expect(rank.isHidden(post), isFalse);
    rank.hide(post);
    for (var i = 0; i < 256; i++) {
      rank.hide(DiscoveryItem(_data('i-$i', 'b')));
    }
    expect(rank.isHidden(post), isFalse);
    rank.hide(post);
    rank.configure(const PublicationPreferences(visits: true));
    rank.visit('b');
    rank.reset();
    expect(scope.read(publicationPreferencesProvider).visits, isFalse);
    expect(rank.isHidden(post), isFalse);
    rank.configure(const PublicationPreferences(feedback: true));
    rank.hide(post);
    scope.read(sessionProvider.notifier).set(_session('two'));
    expect(scope.read(publicationPreferencesProvider).feedback, isFalse);
    expect(
      scope.read(publicationPreferencesProvider.notifier).isHidden(post),
      isFalse,
    );
  });

  test('friend opt-in and own viewed marker are independent signals', () {
    final rank = _scope(_Peer()).read(publicationPreferencesProvider.notifier);
    final items = [
      DiscoveryItem(_data('a', 'a', friend: true, age: 1)),
      DiscoveryItem(_data('b', 'b', seen: true)),
    ];
    RankedPublication first() =>
        rank.rank(items, mode: PublicationMode.forYou, asOf: _now).first;
    expect(first().reason, PublicationReason.friend);
    rank.configure(const PublicationPreferences(friendActivity: false));
    expect(first().item.id, 'a');
    rank.configure(
      const PublicationPreferences(friendActivity: false, downrankSeen: false),
    );
    expect(first().item.id, 'b');
  });

  test(
    'new endpoint sends no habits and enforces a valid mode and clock',
    () async {
      final peer = _Peer();
      final repo = _scope(peer).read(socialPublicationsRepositoryProvider);
      peer.reply.complete({
        'type': 'social_publications_ok',
        'mode': 'for_you',
        'items': [_data('p', 'c')],
        'as_of': _now.toIso8601String(),
        'cursor': 'next',
      });
      final result = await repo.page(PublicationMode.forYou, cursor: 'cut');
      expect(result.items.single.id, 'p');
      expect(result.asOf, _now);
      expect(result.modern, isTrue);
      expect(result.cursor, 'next');
      expect(peer.calls.single.$1, 'social_publications');
      expect(peer.calls.single.$2, {
        'session_token': 'session-one',
        'mode': 'for_you',
        'cursor': 'cut',
      });
      await expectLater(
        repo.page(PublicationMode.friends),
        throwsFormatException,
      );
    },
  );

  test(
    'legacy server never uses mixed activity filter and hides non-posts',
    () async {
      final peer = _Peer(modern: false);
      final repo = _scope(peer).read(socialPublicationsRepositoryProvider);
      peer.reply.complete({
        'type': 'social_feed_ok',
        'cursor': 'next',
        'items': [
          _data('public', 'c', friend: true),
          _data('notfriend', 'd'),
          {
            ..._data('security', 'c', friend: true),
            'kind': 'mention',
            'dm_id': 'd',
          },
          {..._data('request', 'c', friend: true), 'kind': 'friend'},
        ],
      });
      final result = await repo.page(PublicationMode.friends);
      expect(result.modern, isFalse);
      expect(result.items.single.id, 'public');
      expect(result.cursor, 'next');
      expect(peer.calls.single.$2['filter'], 'posts');
    },
  );

  test(
    'stale generation and malformed private row cannot reach the feed',
    () async {
      for (final reconnect in [true, false]) {
        final peer = _Peer();
        final repo = _scope(peer).read(socialPublicationsRepositoryProvider);
        final result = repo.page(PublicationMode.forYou);
        await pumpEventQueue();
        if (reconnect) peer.generation++;
        peer.reply.complete({
          'type': 'social_publications_ok',
          'mode': 'for_you',
          'as_of': _now.toIso8601String(),
          'items': [
            {..._data('p', 'c'), 'dm_id': 'd'},
          ],
        });
        await expectLater(
          result,
          reconnect ? throwsStateError : throwsFormatException,
        );
      }
    },
  );
}

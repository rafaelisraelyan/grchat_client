import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/social_notifications.dart';
import 'package:grchat_client/src/chat/social_publications.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Map = Map<String, dynamic>;

class _Peer extends GrchatConnection {
  final requests = <String>[];
  Completer<void>? readBarrier;
  @override
  int get socketGeneration => 1;
  @override
  bool get isOpen => true;
  @override
  Future<_Map> request(
    String type, {
    String? reqId,
    _Map fields = const {},
  }) async {
    requests.add(type);
    if (type == 'ping') {
      return {
        'type': 'pong',
        'social_notifications_v': 1,
        'social_v': 1,
        'social_publications_v': 1,
      };
    }
    final token = fields['session_token'];
    final viewer = token == 'test-A'
        ? 'A'
        : token == 'test-B'
        ? 'B'
        : throw StateError('Stale request');
    const date = '2026-01-03T02:01:00Z';
    final common = {
      'id': 'item-$viewer',
      'nick': 'user-$viewer',
      'created_at': date,
    };
    if (type == 'social_notifications') {
      await readBarrier?.future;
      return {
        'type': 'social_notifications_ok',
        'pending_count': 1,
        'unread_count': 1,
        'items': [
          {
            ...common,
            'kind': 'friend',
            'status': 'pending',
            'seen': false,
            'outgoing': false,
          },
        ],
      };
    }
    if (type == 'social_publications') {
      return {
        'type': 'social_publications_ok',
        'mode': fields['mode'],
        'as_of': date,
        'items': [
          {
            ...common,
            'kind': 'post',
            'channel_id': 'readable',
            'snippet': 'post-$viewer',
          },
        ],
      };
    }
    throw StateError('Unexpected operation');
  }
}

Session _session(String id) => Session(userId: id, nick: id, token: 'test-$id');

void main() {
  test(
    'signed out the repository remains inactive without a wire request',
    () async {
      final peer = _Peer();
      final app = ProviderContainer(
        overrides: [connectionProvider.overrideWithValue(peer)],
      );
      addTearDown(peer.dispose);
      addTearDown(app.dispose);
      final inactive = app.read(discoveryRepositoryProvider);
      expect(() => inactive.session, throwsStateError);
      await expectLater(
        SocialPublicationsRepository(inactive).page(PublicationMode.forYou),
        throwsStateError,
      );
      await expectLater(inactive.feed(), throwsStateError);
      await expectLater(inactive.decide('pending', 'accept'), throwsStateError);
      await expectLater(
        app
            .read(socialPublicationsRepositoryProvider)
            .page(PublicationMode.forYou),
        throwsStateError,
      );
      expect(peer.requests, isEmpty);
    },
  );

  for (final feed in [false, true]) {
    testWidgets(
      'logout and subsequent login with active ${feed ? "feed" : "inbox"}',
      (tester) async {
        final peer = _Peer();
        final app = ProviderContainer(
          overrides: [connectionProvider.overrideWithValue(peer)],
        );
        final account = app.read(sessionProvider.notifier);
        account.set(_session('A'));
        try {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: app,
              child: MaterialApp(
                home: Consumer(
                  builder: (_, ref, _) {
                    if (ref.watch(sessionProvider) == null) {
                      return const Text('signed out');
                    }
                    if (feed) {
                      final repo = ref.watch(
                        socialPublicationsRepositoryProvider,
                      );
                      return Text(repo.discovery.session.userId);
                    }
                    final inbox = ref.watch(socialNotificationsProvider);
                    return Text(inbox.pending.firstOrNull?.nick ?? 'loading');
                  },
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.text(feed ? 'A' : 'user-A'), findsOneWidget);
          final old = app.read(discoveryRepositoryProvider);
          final calls = peer.requests.length;
          account.set(null);
          await tester.pump();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('signed out'), findsOneWidget);
          expect(peer.requests, hasLength(calls));
          expect(() => old.session, throwsStateError);
          await expectLater(old.notifications(), throwsA(isA<StateError>()));
          await expectLater(old.read('item-A'), throwsStateError);
          await expectLater(old.decide('item-A', 'accept'), throwsStateError);
          await expectLater(
            app.read(discoveryRepositoryProvider).notifications(),
            throwsA(isA<StateError>()),
          );
          await expectLater(
            app
                .read(socialPublicationsRepositoryProvider)
                .page(PublicationMode.forYou),
            throwsA(isA<StateError>()),
          );
          expect(peer.requests, hasLength(calls));

          account.set(_session('B'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 450));
          expect(find.text(feed ? 'B' : 'user-B'), findsOneWidget);
          expect(find.text(feed ? 'A' : 'user-A'), findsNothing);
          final list = await app
              .read(socialPublicationsRepositoryProvider)
              .page(PublicationMode.forYou);
          expect(list.items.single.snippet, 'post-B');
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          app.dispose();
          await peer.dispose();
        }
      },
    );
  }

  test(
    'late successful read cannot reach another account on the same connection',
    () async {
      final peer = _Peer();
      final app = ProviderContainer(
        overrides: [connectionProvider.overrideWithValue(peer)],
      );
      addTearDown(peer.dispose);
      addTearDown(app.dispose);
      final account = app.read(sessionProvider.notifier);
      account.set(_session('A'));
      final wait = peer.readBarrier = Completer<void>();
      final initial = app.read(discoveryRepositoryProvider);
      final pending = initial.notifications();
      expect(peer.requests, ['social_notifications']);
      account.set(_session('B'));
      wait.complete();
      await expectLater(pending, throwsA(isA<StateError>()));
      final next = await app.read(discoveryRepositoryProvider).notifications();
      expect(next.items.single.nick, 'user-B');
    },
  );
}

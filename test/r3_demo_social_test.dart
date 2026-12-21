import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/post_repository.dart';

import '../tool/redesign_demo_data.dart';

void main() {
  late DemoConnection connection;
  late AuthRepository auth;
  late DiscoveryRepository discovery;
  late ChatRepository chat;
  late PostRepository posts;

  setUp(() async {
    connection = DemoConnection();
    auth = AuthRepository(connection);
    final session = await auth.login(login: 'demo', password: 'atlas');
    discovery = DiscoveryRepository(connection, session);
    chat = ChatRepository(connection, session);
    posts = PostRepository(connection, session);
  });
  tearDown(() => connection.dispose());

  Matcher failure(String code) =>
      throwsA(isA<GrchatException>().having((e) => e.code, 'code', code));

  group('Demo Social Home', () {
    test(
      'capabilities, subscriptions, friend activity and mention context',
      () async {
        final pong = await connection.request('ping');
        expect(pong['social_v'], 1);
        expect(pong['content_search_v'], 1);
        final subscriptions = await discovery.feed(filter: 'posts');
        expect(subscriptions.items.map((e) => e.id), ['post2', 'post1']);
        final activity = await discovery.feed(filter: 'activity');
        expect(activity.items.map((e) => e.id), ['post2', 'camp2']);
        final mention = activity.items.singleWhere((e) => e.kind == 'mention');
        final context = await chat.messageContext(
          mention.id,
          channelId: mention.channelId,
          dmId: mention.dmId,
        );
        expect(
          context.singleWhere((m) => m.id == mention.id).text,
          mention.snippet,
        );
        expect(mention.seen, isFalse);
        await discovery.read(mention.id);
        final all = await discovery.feed();
        expect(all.items.singleWhere((e) => e.id == mention.id).seen, isTrue);
        expect(all.items.singleWhere((e) => e.id == 'post2').seen, isFalse);
        await expectLater(discovery.read('missing'), failure('NOT_FOUND'));
      },
    );

    test(
      'blocking a peer invalidates visible items and stale decisions',
      () async {
        final before = (await discovery.feed()).items;
        final invite = before.singleWhere((e) => e.kind == 'group');
        expect(invite.nick, 'Лена');
        await auth.accountRequest('account_block', {
          'nick': invite.nick,
          'blocked': true,
        });
        expect(
          (await discovery.feed()).items.map((e) => e.nick),
          isNot(contains('Лена')),
        );
        expect((await discovery.search('павильон')).items, isEmpty);
        await expectLater(
          discovery.decide(invite.id, 'accept'),
          failure('NOT_FOUND'),
        );
        await expectLater(discovery.read(invite.id), failure('NOT_FOUND'));
        await expectLater(
          discovery.send(invite.nick, 'friend', null, 'blocked'),
          failure('NOT_FOUND'),
        );
        await auth.accountRequest('account_block', {
          'nick': invite.nick,
          'blocked': false,
        });
        expect((await discovery.search('павильон')).items, hasLength(3));
        for (final filter in ['friends', 'invitations']) {
          expect(
            (await discovery.feed(filter: filter)).items.map((e) => e.nick),
            isNot(contains('Лена')),
          );
        }
      },
    );

    test(
      'accept and remove friends, reject stale decisions and revoke outgoing',
      () async {
        final friends = (await discovery.feed(filter: 'friends')).items;
        final incoming = friends.singleWhere((e) => e.status == 'pending');
        expect(incoming.actions, ['accept', 'decline']);
        expect(await discovery.decide(incoming.id, 'accept'), 'accepted');
        await expectLater(
          discovery.decide(incoming.id, 'decline'),
          failure('CONFLICT'),
        );
        final accepted = (await discovery.feed(filter: 'friends')).items;
        expect(accepted.singleWhere((e) => e.id == incoming.id).actions, [
          'remove',
        ]);
        final lena = accepted.singleWhere((e) => e.nick == 'Лена');
        expect(await discovery.decide(lena.id, 'remove'), 'removed');
        final activity = await discovery.feed(filter: 'activity');
        expect(activity.items.map((e) => e.id), isNot(contains('post2')));
        expect((await discovery.feed(filter: 'posts')).items, hasLength(2));
        await discovery.send('сАшА', 'friend', null, 'ask');
        await discovery.send('Саша', 'friend', null, 'ask');
        await expectLater(
          discovery.send('Саша', 'friend', null, 'another'),
          failure('ALREADY_EXISTS'),
        );
        final request = (await discovery.feed(filter: 'friends')).items
            .singleWhere((e) => e.outgoing);
        expect(request.actions, ['revoke']);
        await expectLater(
          discovery.decide(request.id, 'accept'),
          failure('CONFLICT'),
        );
        expect(await discovery.decide(request.id, 'revoke'), 'revoked');
      },
    );

    test(
      'membership and searchable history appear only after acceptance',
      () async {
        final invites = (await discovery.feed(filter: 'invitations')).items;
        expect(invites, hasLength(2));
        expect((await discovery.search('стоянка')).items, isEmpty);
        expect((await discovery.search('пристани')).items, isEmpty);
        final pushes = <String>[];
        final listener = connection.pushes.listen((event) {
          final type = event['type'] as String;
          if (type.startsWith('social_')) pushes.add(type);
        });
        addTearDown(listener.cancel);
        for (final invite in invites) {
          expect(invite.expires, isNotNull);
          expect(await discovery.decide(invite.id, 'accept'), 'accepted');
          await Future<void>.delayed(Duration.zero);
          expect(pushes, ['social_changed', 'social_membership_changed']);
          pushes.clear();
          // Same idempotent result as SocialNotificationsTest on PostgreSQL.
          expect(await discovery.decide(invite.id, 'accept'), 'accepted');
          await expectLater(
            discovery.decide(invite.id, 'decline'),
            failure('CONFLICT'),
          );
          await Future<void>.delayed(Duration.zero);
          expect(pushes, isEmpty);
        }
        expect(
          (await chat.myCommunities()).where((e) => e.id == 'base'),
          hasLength(1),
        );
        expect(
          (await chat.dmList()).where((e) => e.id == 'route-party'),
          hasLength(1),
        );
        final server = (await chat.myCommunities()).singleWhere(
          (s) => s.name == 'Базовый лагерь',
        );
        final room = (await discovery.search(
          'стоянка',
          scopes: ['server:${server.id}'],
        )).items.single;
        expect(room.channelId, server.channels.single.id);
        final hit = (await discovery.search('пристани')).items.single;
        expect(
          (await chat.dmList()).singleWhere((d) => d.id == hit.dmId).isGroup,
          isTrue,
        );
        expect((await chat.historyDm(hit.dmId!)).single.id, hit.id);
      },
    );

    test('decline does not join, invalid sends fail and outgoing invites can be revoked', () async {
      final invites = (await discovery.feed(filter: 'invitations')).items;
      for (final item in invites) {
        expect(await discovery.decide(item.id, 'decline'), 'declined');
      }
      expect(
        (await chat.myCommunities()).map((c) => c.id),
        isNot(contains('base')),
      );
      expect(
        (await chat.dmList()).map((d) => d.id),
        isNot(contains('route-party')),
      );
      await expectLater(
        discovery.send('Мира', 'friend', null, 'self'),
        failure('NOT_FOUND'),
      );
      await expectLater(
        discovery.send('Лена', 'community', 'lab', 'bad'),
        failure('NO_PERMISSION'),
      );
      await expectLater(
        discovery.send('Антон', 'group', 'team', 'member'),
        failure('ALREADY_EXISTS'),
      );
      await discovery.send('Лена', 'group', 'team', 'group');
      await discovery.send('Саша', 'community', 'field', 'community');
      final outgoing = (await discovery.feed(filter: 'invitations')).items
          .where((e) => e.outgoing);
      expect(outgoing, hasLength(2));
      for (final item in outgoing) {
        expect(item.title, isNotEmpty);
        expect(await discovery.decide(item.id, 'revoke'), 'revoked');
      }
    });
  });

  group('Demo content search', () {
    test(
      'search scopes overlap without duplicates and hits open original content',
      () async {
        final result = await discovery.search('  пАВИЛЬОН  ');
        expect(result.items.map((e) => e.id), ['dm3', 'post2', 'camp1']);
        final dm = (await discovery.search(
          'павильон',
          scopes: ['d:lena'],
        )).items.single;
        final context = await chat.messageContext(dm.id, dmId: dm.dmId);
        expect(dm.snippet, contains('‹павильон›'));
        String plain(String snippet) => snippet.replaceAll(RegExp('[‹›]'), '');
        expect(
          context.singleWhere((m) => m.id == dm.id).text,
          plain(dm.snippet),
        );
        final post = (await discovery.search(
          'павильон',
          scopes: ['c:journal'],
        )).items.single;
        expect(
          (await posts.getPost(post.channelId!, post.id)).text,
          plain(post.snippet),
        );
        final room = (await discovery.search(
          'павильон',
          scopes: ['server:field', 'c:main'],
        )).items.single;
        expect(room.channelId, 'main');
        expect((await discovery.search('павильон', scopes: [])).items, isEmpty);
        expect(
          (await discovery.search('павильон', scopes: ['server:lab'])).items,
          isEmpty,
        );
      },
    );

    test(
      'edits and deletions change search results in the same session',
      () async {
        await chat.sendDm('lena', 'Сиреневый маяк');
        final hit = (await discovery.search('маяк')).items.single;
        expect(
          (await discovery.search('сиреневый')).items.single.snippet,
          '‹Сиреневый› маяк',
        );
        await chat.editMessage(hit.id, 'Песчаный мыс');
        expect((await discovery.search('маяк')).items, isEmpty);
        expect((await discovery.search('песчаный')).items.single.id, hit.id);
        await chat.deleteMessage(hit.id);
        expect((await discovery.search('песчаный')).items, isEmpty);
      },
    );

    test(
      'continuation uses the original boundary even if it is deleted',
      () async {
        connection.extendPublicationFixture();
        final first = await discovery.search('.', scopes: ['c:journal']);
        expect(first.items, hasLength(20));
        expect(first.cursor, isNotNull);
        final boundary = first.items.last.id;
        final next = await discovery.search(
          '.',
          scopes: ['c:journal'],
          cursor: first.cursor,
        );
        expect(next.items, isNotEmpty);
        await chat.deleteMessage(boundary);
        final resumed = await discovery.search(
          '.',
          scopes: ['c:journal'],
          cursor: first.cursor,
        );
        expect(resumed.items.map((e) => e.id), next.items.map((e) => e.id));
        expect(resumed.cursor, isNull);
        expect((await discovery.feed(filter: 'posts')).cursor, isNotNull);
      },
    );
  });
}

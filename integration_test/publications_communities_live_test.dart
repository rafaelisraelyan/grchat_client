import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/community_channel_access.dart';
import 'package:grchat_client/src/chat/community_roles.dart';
import 'package:grchat_client/src/chat/community_roster.dart';
import 'package:grchat_client/src/chat/community_layout.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/post_repository.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Atlas 3 direct delivery and text plus file publication on two clients',
    () async {
      final config = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final nonce = Random.secure().nextInt(0xffffff).toRadixString(16);
      final author = await openMediaFixtureAccount(
        config,
        ports['A'] as int,
        'atlas_a_$nonce',
      );
      addTearDown(author.dispose);
      final readerNick = 'atlas_b_$nonce';
      final reader = await openMediaFixtureAccount(
        config,
        ports['B'] as int,
        readerNick,
      );
      addTearDown(reader.dispose);
      final authorChat = author.read(chatRepositoryProvider);
      final readerChat = reader.read(chatRepositoryProvider);
      final dmId = await authorChat.openDm(readerNick);
      final dmPush = reader
          .read(connectionProvider)
          .pushes
          .firstWhere(
            (event) => event['type'] == 'message_new' && event['dm_id'] == dmId,
          )
          .timeout(const Duration(seconds: 10));
      await authorChat.sendDm(dmId, 'Тест личной доставки $nonce');
      final delivered = Message.fromJson(await dmPush);
      expect(delivered.text, 'Тест личной доставки $nonce');
      expect((await readerChat.historyDm(dmId)).single.id, delivered.id);

      final alias = 'atlas_pub_$nonce';
      final channel = await _request(author, 'create_channel', {
        'name': 'Проверка Atlas 3',
        'alias': alias,
      });
      final channelId = channel['channel_id'] as String;
      await _request(reader, 'subscribe_channel', {'alias': alias});
      final caption = 'Контрольная запись $nonce';
      await author
          .read(fileApiProvider)
          .upload(
            channelId: channelId,
            dmId: null,
            filename: 'check.txt',
            bytes: Uint8List.fromList(
              utf8.encode('Изолированные данные $nonce'),
            ),
            mime: 'text/plain',
            text: caption,
          );
      final received = (await readerChat.historyChannel(channelId)).single;
      expect(received.isPost, isTrue);
      expect(received.text, caption);
      expect(received.attachments.single.filename, 'check.txt');
      expect(received.attachments.single.mime, 'text/plain');
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'Flutter talks to Java for publication tools, scheduled posts and categories',
    () async {
      final ready = await File('$_fixtureRoot/ready.json').readAsString();
      final config = jsonDecode(ready) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final nonce = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(
        config,
        ports['A'] as int,
        'feed_a_$nonce',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(
        config,
        ports['B'] as int,
        'feed_b_$nonce',
      );
      addTearDown(b.dispose);

      final created = await _request(a, 'create_channel', {
        'name': 'Публикации проверки',
        'alias': 'feed_$nonce',
      });
      final channelId = created['channel_id'] as String;
      await _request(b, 'subscribe_channel', {'alias': 'feed_$nonce'});
      final aPosts = a.read(postRepositoryProvider);
      final bPosts = b.read(postRepositoryProvider);
      expect(await aPosts.supportsPosts(), isTrue);
      expect(await aPosts.supportsPublicationTools(), isTrue);
      await a
          .read(chatRepositoryProvider)
          .sendChannel(channelId, 'Текст поиска $nonce');
      final post = (await bPosts.searchPosts(
        channelId,
        'поиска $nonce',
      )).posts.single;
      expect((await bPosts.getPost(channelId, post.id)).text, post.text);
      expect((await bPosts.view(channelId, [post.id])).posts.single.views, 1);
      expect((await bPosts.view(channelId, [post.id])).posts.single.views, 1);
      expect(
        (await bPosts.react(
          channelId,
          post.id,
          PostReaction.like,
        )).posts.single.myReaction,
        PostReaction.like,
      );
      final comment = await bPosts.sendComment(
        channelId,
        post.id,
        'Ответ читателя',
      );
      expect(
        (await aPosts.comments(channelId, post.id)).comments.single.id,
        comment.id,
      );
      expect((await aPosts.pin(channelId, post.id)).pinnedPostId, post.id);

      await aPosts.schedulePost(
        channelId,
        'Публикация из очереди $nonce',
        DateTime.now().add(const Duration(seconds: 6)),
      );
      expect(
        (await aPosts.listScheduledPosts(channelId)).single.pending,
        isTrue,
      );

      final community = await _request(a, 'create_community', {
        'name': 'Сообщество проверки',
        'alias': 'group_$nonce',
      });
      final communityId = community['community_id'] as String;
      final invite = await _request(a, 'create_invite', {
        'community_id': communityId,
      });
      await _request(b, 'join_by_invite', {'code': invite['code']});
      final aLayout = a.read(communityLayoutRepositoryProvider);
      final bLayout = b.read(communityLayoutRepositoryProvider);
      expect(await aLayout.supported(), isTrue);
      final rootLayout = await aLayout.load(communityId);
      expect(rootLayout.canManage, isTrue);
      expect((await bLayout.load(communityId)).canManage, isFalse);
      final survivingChannel = rootLayout.channels.first.channelId;
      final withCategory = await aLayout.saveCategory(
        communityId,
        'Категория проверки',
      );
      final categoryId = withCategory.categories.single.id;
      await aLayout.moveChannel(
        communityId,
        survivingChannel,
        categoryId: categoryId,
        beforeId: null,
      );
      expect(
        (await bLayout.load(communityId)).channels
            .singleWhere((entry) => entry.channelId == survivingChannel)
            .categoryId,
        categoryId,
      );
      final afterDelete = await aLayout.deleteCategory(communityId, categoryId);
      expect(afterDelete.categories, isEmpty);
      expect(
        afterDelete.channels.map((entry) => entry.channelId),
        contains(survivingChannel),
      );

      await Future<void>.delayed(const Duration(seconds: 6));
      String status = 'pending';
      for (var attempt = 0; attempt < 30 && status == 'pending'; attempt++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        status = (await aPosts.listScheduledPosts(channelId)).single.status;
      }
      expect(status, 'published');
      expect(
        (await bPosts.searchPosts(channelId, 'очереди $nonce')).posts,
        hasLength(1),
      );
      // ignore: avoid_print
      print(
        'FEATURES: one unique view, reaction, comment, pin, one scheduled post, category move and deletion preserving channel',
      );

      await Future<void>.delayed(const Duration(seconds: 5));
      final newChannel = await _request(a, 'create_channel', {
        'community_id': communityId,
        'channel_type': 'text',
        'name': 'Проверка прав',
      });
      final restrictedId = newChannel['channel_id'] as String;
      final aclKey = (communityId: communityId, channelId: restrictedId);
      final aAcl = a.read(communityChannelAccessRepositoryProvider);
      final bAcl = b.read(communityChannelAccessRepositoryProvider);
      expect(await aAcl.supported(), isTrue);
      await aAcl.set(
        aclKey,
        read: CommunityChannelReadLevel.admin,
        write: CommunityChannelWriteLevel.inherit,
      );
      expect(
        (await bLayout.load(communityId)).channels
            .map((entry) => entry.channelId),
        isNot(contains(restrictedId)),
      );
      await expectLater(
        b.read(chatRepositoryProvider).historyChannel(restrictedId),
        throwsA(isA<GrchatException>()),
      );
      await aAcl.set(
        aclKey,
        read: CommunityChannelReadLevel.inherit,
        write: CommunityChannelWriteLevel.readOnly,
      );
      expect((await bAcl.load(aclKey)).canWrite, isFalse);
      await expectLater(
        b
            .read(chatRepositoryProvider)
            .sendChannel(restrictedId, 'Недопустимый текст'),
        throwsA(isA<GrchatException>()),
      );
      await a
          .read(chatRepositoryProvider)
          .sendChannel(restrictedId, 'Публикация администратора');

      final invitations = await _request(a, 'community_invites', {
        'community_id': communityId,
      });
      final active = (invitations['invites'] as List<Object?>)
          .cast<Map<String, dynamic>>()
          .firstWhere((entry) => entry['code'] == invite['code']);
      await _request(a, 'community_invite_revoke', {
        'community_id': communityId,
        'invite_id': active['invite_id'],
      });
      final audit = await _request(a, 'community_audit', {
        'community_id': communityId,
      });
      final actions = (audit['events'] as List<Object?>)
          .cast<Map<String, dynamic>>()
          .map((entry) => entry['action']);
      expect(actions, contains('channel_acl_changed'));
      // ignore: avoid_print
      print(
        'ACCESS: hidden text channel excluded, readonly write rejected, active invitation revoked, audit event present',
      );

      await Future<void>.delayed(const Duration(seconds: 5));
      final ownerRoles = a.read(communityRoleRepositoryProvider);
      expect(await ownerRoles.supported(), isTrue);
      final role = (await ownerRoles.save(
        communityId,
        name: 'Читатели',
        color: '#496CD0',
      )).roles.single;
      final readerId = b.read(sessionProvider)!.userId;
      await aAcl.set(
        aclKey,
        read: CommunityChannelReadLevel.roles,
        write: CommunityChannelWriteLevel.readOnly,
        readRoleIds: {role.id},
      );
      await expectLater(
        b.read(chatRepositoryProvider).historyChannel(restrictedId),
        throwsA(isA<GrchatException>()),
      );
      await ownerRoles.assign(
        communityId,
        roleId: role.id,
        userId: readerId,
        assigned: true,
      );
      expect(
        (await b.read(chatRepositoryProvider).historyChannel(restrictedId))
            .single
            .text,
        'Публикация администратора',
      );
      expect((await bAcl.load(aclKey)).canWrite, isFalse);
      await ownerRoles.assign(
        communityId,
        roleId: role.id,
        userId: readerId,
        assigned: false,
      );
      await expectLater(
        b.read(chatRepositoryProvider).historyChannel(restrictedId),
        throwsA(isA<GrchatException>()),
      );
      await ownerRoles.delete(communityId, role.id);
      // ignore: avoid_print
      print(
        'ROLES: role assignment grants read, read-only remains enforced, revocation denies history again',
      );

      await Future<void>.delayed(const Duration(seconds: 6));
      final roleChanged = b
          .read(connectionProvider)
          .pushes
          .firstWhere(
            (push) =>
                push['type'] == 'channel_role_changed' &&
                push['channel_id'] == channelId,
          );
      await _request(a, 'channel_grant', {
        'channel_id': channelId,
        'nick': 'feed_b_$nonce',
        'role': 'editor',
      });
      expect(
        (await roleChanged.timeout(const Duration(seconds: 6)))['role'],
        'editor',
      );
      await b
          .read(chatRepositoryProvider)
          .sendChannel(channelId, 'Текст редактора $nonce');
      final editorPost = (await bPosts.searchPosts(
        channelId,
        'редактора $nonce',
      )).posts.single;
      await expectLater(
        bPosts.pin(channelId, editorPost.id),
        throwsA(isA<GrchatException>()),
      );
      await _request(a, 'channel_grant', {
        'channel_id': channelId,
        'nick': 'feed_b_$nonce',
        'role': 'moderator',
      });
      await expectLater(
        b
            .read(chatRepositoryProvider)
            .sendChannel(channelId, 'Запрещено для модератора'),
        throwsA(isA<GrchatException>()),
      );
      expect(
        (await bPosts.pin(channelId, editorPost.id)).pinnedPostId,
        editorPost.id,
      );

      final replyNotice = b
          .read(connectionProvider)
          .pushes
          .firstWhere(
            (push) =>
                push['type'] == 'post_comment_reply' &&
                push['channel_id'] == channelId,
          );
      final reply = await aPosts.sendComment(
        channelId,
        post.id,
        'Ответ автора',
        replyTo: comment.id,
      );
      final notification = await replyNotice.timeout(
        const Duration(seconds: 6),
      );
      expect(notification['comment_id'], reply.id);
      expect(notification.containsKey('text'), isFalse);

      final firstMembers = await _request(a, 'community_members', {
        'community_id': communityId,
        'limit': 1,
      });
      expect(firstMembers['has_more'], isTrue);
      final secondMembers = await _request(a, 'community_members', {
        'community_id': communityId,
        'limit': 1,
        'after_user_id': firstMembers['next_after_user_id'],
      });
      expect(secondMembers['has_more'], isFalse);
      final member = await a
          .read(communityRosterRepositoryProvider)
          .page(
            communityId,
            query: 'feed_b_$nonce',
            role: CommunityRosterRole.member,
          );
      expect(member.members.single.userId, readerId);
      // ignore: avoid_print
      print(
        'PUBLISHERS AND ROSTER: editor and moderator permissions, targeted reply push and cursor pagination verified',
      );
    },
    skip: _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<Map<String, dynamic>> _request(
  ProviderContainer container,
  String type,
  Map<String, Object?> fields,
) async {
  final session = container.read(sessionProvider)!;
  final response = await container
      .read(connectionProvider)
      .request(type, fields: {'session_token': session.token, ...fields});
  expect(
    response['type'],
    isNot('error'),
    reason: '$type: ${response['code']}',
  );
  return response;
}

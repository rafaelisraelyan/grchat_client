import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';

import '../tool/redesign_demo_data.dart';

void main() {
  late DemoConnection demo;
  late ChatRepository chat;
  late Session session;

  setUp(() {
    demo = DemoConnection();
    session = Session(
      userId: DemoConnection.selfId,
      nick: DemoConnection.selfName,
      token: 'local-demo',
    );
    chat = ChatRepository(demo, session);
  });
  tearDown(() => demo.dispose());

  test('Demo advertises the ordinary conversation commands', () async {
    final pong = await demo.request('ping');
    for (final flag in [
      'message_reply_v',
      'message_quote_v',
      'message_reaction_v',
      'message_forward_v',
      'message_pins_v',
      'read_state_v',
      'notifications_v',
    ]) {
      expect(pong[flag], 1, reason: flag);
    }
  });

  test('A03 selected quote round trips via push and history, edit and delete invalidate it', () async {
    await chat.sendDm('lena', 'Начало строки 🗺 конец');
    final original = (await chat.historyDm('lena')).last;
    final event = demo.pushes.first;
    await chat.messageAction(
      'message_send',
      origin: original.id,
      dmId: 'lena',
      text: 'Ответ',
      quote: 'строки 🗺',
      requestId: 'selected',
    );
    final incoming = Message.fromJson(await event);
    expect(incoming.action.selectedQuote, isTrue);
    expect(incoming.action.quoteText, 'строки 🗺');
    expect((await chat.historyDm('lena')).last.action.quoteText, 'строки 🗺');
    await chat.editMessage(original.id, 'Новое тело');
    final updated = (await chat.historyDm('lena')).last.action;
    expect(updated.selectedQuote, isFalse);
    expect(updated.quoteText, 'Новое тело');
    await chat.deleteMessage(original.id);
    expect((await chat.historyDm('lena')).last.action.unavailable, isTrue);
  });

  test('viewer context and forwards keep the demo attachment', () async {
    final files = FileApi(demo, session);
    final bytes = Uint8List.fromList([65, 66, 67]);
    await files.upload(
      channelId: null,
      dmId: 'lena',
      filename: 'map.txt',
      bytes: bytes,
      mime: 'text/plain',
    );
    final source = (await chat.historyDm('lena')).last;
    await chat.messageAction(
      'message_forward',
      channelId: 'main',
      requestId: 'demo-file',
      origin: source.id,
    );
    final copy = (await chat.historyChannel('main')).last;
    expect(copy.action.origin, isNull);
    final context = await chat.messageContext(copy.id, channelId: 'main');
    final file = context.last.attachments.single;
    expect(file.filename, 'map.txt');
    expect(file.fileId, isNot(source.attachments.single.fileId));
    expect(await files.download(file.fileId), bytes);
    final feed = await chat.messageContext('post1', channelId: 'journal');
    expect(feed.first.isPost, isTrue);
    expect(feed.first.channelId, 'journal');
  });

  test('reply follows edits and loses its quote after deletion', () async {
    await chat.sendDm('lena', 'Проверяем маршрут');
    final original = (await chat.historyDm('lena')).last;
    Future<Map<String, dynamic>> reply() => chat.messageAction(
      'message_send',
      dmId: 'lena',
      requestId: 'demo-reply',
      origin: original.id,
      text: 'Хорошо',
    );
    final push = demo.pushes.first;
    final sent = await reply();
    final event = await push;
    expect(event['type'], 'message_new');
    expect(event['message_id'], sent['message_id']);
    expect(await reply(), sent);
    final history = await chat.historyDm('lena');
    expect(history.where((m) => m.id == sent['message_id']), hasLength(1));
    final action = history.last.action;
    expect(action.replyTo, original.id);
    expect(action.quoteAuthor, DemoConnection.selfName);
    expect(action.quoteText, original.text);
    await chat.editMessage(original.id, '🗺' * 141);
    expect((await chat.historyDm('lena')).last.action.quoteText, '🗺' * 140);
    await chat.deleteMessage(original.id);
    final deleted = (await chat.historyDm('lena')).last.action;
    expect(deleted.replyTo, isNull);
    expect(deleted.quoteAuthor, isNull);
    expect(deleted.quoteText, isNull);
    expect(deleted.unavailable, isTrue);
  });

  test(
    'reaction changes and removal reach push, context and history',
    () async {
      Future<Map<String, dynamic>> react(String? value) => chat.messageAction(
        'message_react',
        requestId: 'demo-reaction-$value',
        channelId: 'main',
        origin: 'camp1',
        reaction: value,
      );
      final push = demo.pushes.first;
      final first = await react('fire');
      expect((await push)['type'], 'message_reaction_changed');
      expect(first['counts'], {'fire': 1});
      expect(first['my_reaction'], 'fire');
      await react('like');
      final context = await chat.messageContext('camp1', channelId: 'main');
      final updated = context.first.action;
      expect(updated.counts, {'like': 1});
      expect(updated.version, greaterThan(first['reaction_version'] as int));
      final removed = await react(null);
      expect(removed.containsKey('my_reaction'), isTrue);
      final action = (await chat.historyChannel('main')).first.action;
      expect(action.mine, isNull);
      expect(action.counts, isEmpty);
      expect(action.version, greaterThan(updated.version));
    },
  );

  test(
    'read markers are monotonic, per thread, and skip own messages',
    () async {
      final first = <String, String>{};
      final initial = await chat.readCounts(['d:lena', 'c:main'], first: first);
      expect(initial, {'d:lena': 2, 'c:main': 2});
      expect(first, {'d:lena': 'dm1', 'c:main': 'camp1'});
      expect(await chat.readCounts(['d:lena'], mark: 'dm1', first: first), {
        'd:lena': 1,
      });
      expect(first['d:lena'], 'dm3');
      await chat.readCounts(['d:lena'], mark: 'dm3');
      await chat.readCounts(['d:lena'], mark: 'dm1');
      await chat.sendDm('lena', 'Принято');
      expect(await chat.readCounts(['d:lena', 'c:main']), {
        'd:lena': 0,
        'c:main': 2,
      });
    },
  );

  test('pin order, current content, unpin and delete stay in sync', () async {
    Future<List<Message>> pins({String? id, bool pinned = true}) async {
      final result = await chat.ordinaryPins(
        key: 'c:main',
        messageId: id,
        pinned: pinned,
      );
      expect(result['channel_id'], 'main');
      expect(result['can_pin'], isTrue);
      return (result['pins'] as List)
          .cast<Map<String, dynamic>>()
          .map(Message.fromJson)
          .toList();
    }

    final push = demo.pushes.first;
    await pins(id: 'camp1');
    expect((await push)['type'], 'message_pins_changed');
    await pins(id: 'camp3');
    expect((await pins(id: 'camp3')).map((m) => m.id), ['camp3', 'camp1']);
    expect((await chat.ordinaryPins(key: 'd:lena'))['pins'], isEmpty);
    await pins(id: 'camp1', pinned: false);
    await chat.editMessage('camp3', 'Новый план');
    expect((await pins()).single.text, 'Новый план');
    await chat.deleteMessage('camp3');
    expect(await pins(), isEmpty);
  });

  test('forward keeps a copy and only the permitted author profile', () async {
    final auth = AuthRepository(demo);
    session = await auth.login(login: 'demo', password: 'atlas');
    chat = ChatRepository(demo, session);
    await auth.accountRequest('account_set', {
      'display_name': 'Мира',
      'avatar': '',
      'allow_social': true,
      'share_activity': false,
      'show_presence': true,
      'forward_visibility': 'everyone',
    });
    await chat.messageAction(
      'message_forward',
      dmId: 'lena',
      requestId: 'demo-forward',
      origin: 'camp3',
    );
    final copy = (await chat.historyDm('lena')).last;
    expect(copy.action.forwarded, isTrue);
    final origin = copy.action.origin!;
    expect(origin.author, DemoConnection.selfName);
    expect(origin.authorId, DemoConnection.selfId);
    final profile = await chat.forwardProfile('d:lena', copy.id);
    expect(profile?.author, DemoConnection.selfName);
    await expectLater(
      chat.forwardProfile('d:team', copy.id),
      throwsA(isA<GrchatException>()),
    );
    expect(
      (await chat.messageContext('camp3', channelId: 'main')).last.text,
      copy.text,
    );
    await chat.deleteMessage('camp3');
    final orphan = (await chat.historyDm('lena')).last;
    expect(orphan.text, copy.text);
    expect(orphan.action.forwarded, isTrue);
    expect(orphan.action.origin, isNull);
    await chat.messageAction(
      'message_forward',
      channelId: 'routes',
      requestId: 'demo-forward-group',
      origin: 'team1',
    );
    final group = (await chat.historyChannel('routes')).last.action.origin!;
    expect(
      group.authorId,
      (await chat.historyDm('team'))
          .firstWhere((m) => m.id == 'team1')
          .authorId,
    );
  });

  test('context, replies and read marks reject a different thread', () async {
    final missing = throwsA(isA<GrchatException>());
    await expectLater(chat.messageContext('dm1', dmId: 'team'), missing);
    await expectLater(chat.readCounts(['c:routes'], mark: 'camp1'), missing);
    await expectLater(
      chat.messageAction(
        'message_send',
        requestId: 'cross-thread',
        dmId: 'team',
        origin: 'dm1',
        text: 'Ответ',
      ),
      missing,
    );
    expect(await chat.historyDm('team'), hasLength(1));
  });

  test('notification import respects an explicit unmute and scope', () async {
    final keys = ['d:lena', 'g:field', 'c:journal'];
    expect(await chat.notifications(keys), isEmpty);
    await chat.notifications(['d:lena'], muted: true);
    await chat.notifications(['c:journal'], muted: false);
    await chat.notifications(['c:journal'], muted: true, importing: true);
    expect(await chat.notifications(keys), {
      'd:lena': true,
      'c:journal': false,
    });
    expect(await chat.notifications(['g:field']), isEmpty);
    final other = DemoConnection();
    addTearDown(other.dispose);
    final fresh = await other.request(
      'notification_list',
      fields: {'scopes': keys},
    );
    expect(fresh['preferences'], isEmpty);
  });
}

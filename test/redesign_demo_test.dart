import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/community_layout.dart';
import 'package:grchat_client/src/chat/post_repository.dart';

import '../tool/redesign_demo_data.dart';

void main() {
  late DemoConnection connection;
  late Session session;

  setUp(() {
    connection = DemoConnection();
    session = Session(
      userId: DemoConnection.selfId,
      nick: DemoConnection.selfName,
      token: 'local-demo',
    );
  });

  tearDown(() => connection.dispose());

  test(
    'demo uses repository search and edits the original conversation',
    () async {
      final chat = ChatRepository(connection, session);
      final server = await chat.findServer('field');
      expect(server.isMember, isTrue);
      final broadcast = await chat.findChannel('journal');
      expect(broadcast.hasAccess, isTrue);
      final peer = await chat.findUser('Лена');
      expect(peer.userId, 'lena');

      final dm = await chat.openDm(peer.nick);
      final pushedMessage = connection.pushes.first;
      await chat.sendDm(dm, 'Сверим маршрут');
      final message = (await chat.historyDm(dm)).last;
      expect((await pushedMessage)['message_id'], message.id);
      expect(message.text, 'Сверим маршрут');
      await chat.editMessage(message.id, 'Сверим маршрут утром');
      expect((await chat.historyDm(dm)).last.text, 'Сверим маршрут утром');
      await chat.deleteMessage(message.id);
      expect(
        (await chat.historyDm(dm)).any((entry) => entry.id == message.id),
        isFalse,
      );
    },
  );

  test(
    'demo persists a reaction, a reply, and a publication in the local session',
    () async {
      final posts = PostRepository(connection, session);
      expect(await posts.supportsPosts(), isTrue);
      final stats = await posts.react('journal', 'post1', PostReaction.fire);
      expect(stats.posts.single.myReaction, PostReaction.fire);
      final comment = await posts.sendComment(
        'journal',
        'post1',
        'Я принесу карту',
        replyTo: 'comment1',
      );
      expect(
        (await posts.comments('journal', 'post1')).comments.last.id,
        comment.id,
      );
      expect(comment.replyTo, 'comment1');

      final chat = ChatRepository(connection, session);
      await chat.sendChannel('journal', 'Изменили место встречи');
      final post = (await chat.historyChannel('journal')).last;
      expect(post.isPost, isTrue);
      expect(
        (await posts.getPost('journal', post.id)).text,
        'Изменили место встречи',
      );

      final layout = CommunityLayoutRepository(connection, session);
      expect(
        (await layout.load('field')).categories
            .map((category) => category.name),
        contains('Подготовка'),
      );
    },
  );
}

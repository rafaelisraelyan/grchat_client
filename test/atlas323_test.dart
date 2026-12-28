import 'package:flutter/material.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/search/search_address.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/chat/widgets/publication_tools.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Peer extends GrchatConnection {
  final sent = <Map<String, dynamic>>[];
  bool mismatch = false;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    sent.add({'type': type, ...fields});
    return {
      ...fields,
      'type': 'ownership_transferred',
      if (mismatch) 'user_id': 'other',
    };
  }
}

void main() {
  test('media uploads satisfy FileService MIME families', () {
    for (final family in {
      'image': 'png jpg jpeg gif webp bmp svg ico heic heif',
      'audio': 'mp3 wav ogg m4a flac',
      'video': 'mp4 mov avi mkv webm',
    }.entries) {
      for (final ext in family.value.split(' ')) {
        expect(
          attachmentMime('file.name.${ext.toUpperCase()}'),
          startsWith('${family.key}/'),
        );
      }
    }
    expect(attachmentMime('file.bin'), 'application/octet-stream');
  });
  test('launcher addresses preserve explicit types and accept @nick', () {
    for (final input in ['@Лена', ' user/Лена ', 'Лена']) {
      expect(launcherAddress(input), (
        type: SearchTargetType.user,
        query: 'Лена',
      ));
    }
    expect(launcherAddress('server/club'), (
      type: SearchTargetType.server,
      query: 'club',
    ));
    expect(launcherAddress('club', browse: true), (
      type: SearchTargetType.channel,
      query: 'club',
    ));
  });
  testWidgets('long consecutive runs only lay out visible chunks', (
    tester,
  ) async {
    final history = List.generate(
      5000,
      (i) => Message(
        id: 'm$i',
        authorId: 'self',
        authorNick: 'user',
        text: 'Строка $i',
        createdAt: '2026-12-01T10:00:00Z',
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: MessageList(messages: history, myId: 'self'),
          ),
        ),
      ),
    );
    final groups = tester
        .widgetList<MessageGroup>(
          find.byType(MessageGroup, skipOffstage: false),
        )
        .toList();
    expect(groups, isNotEmpty);
    expect(groups.expand((g) => g.messages).length, lessThan(100));
    expect(groups.first.messages.first.id, 'm0');
    expect(tester.takeException(), isNull);
  });
  final peer = _Peer();
  final repo = ChatRepository(
    peer,
    Session(userId: 'self', nick: 'user', token: 'test'),
  );
  setUp(() {
    peer.sent.clear();
    peer.mismatch = false;
  });
  test(
    'owner transfer requires one destination and a different user',
    () async {
      for (final request in [
        repo.transferOwnership(userId: 'self', communityId: 's'),
        repo.transferOwnership(userId: 'new'),
        repo.transferOwnership(userId: 'new', communityId: 's', channelId: 'c'),
      ]) {
        await expectLater(request, throwsArgumentError);
      }
      expect(peer.sent, isEmpty);
    },
  );
  test('owner verifies recipient in server acknowledgement', () async {
    await repo.transferOwnership(userId: 'new', communityId: 's');
    expect(peer.sent.single, containsPair('confirm', true));
    expect(peer.sent.single, isNot(contains('channel_id')));
    peer.mismatch = true;
    await expectLater(
      repo.transferOwnership(userId: 'new', channelId: 'c'),
      throwsStateError,
    );
  });
  test('unmodified captions preserve old wire format and placement', () async {
    await repo.editMessage('post', 'A');
    expect(peer.sent.single.containsKey('caption_side'), isFalse);
    await repo.editMessage('post', 'B', captionSide: CaptionSide.below);
    expect(peer.sent.last['caption_side'], 'below');
    for (final value in ['above', 'below', 'future', null]) {
      final json = {'message_id': 'p', 'kind': 'post', 'caption_side': value};
      final msg = Message.fromJson(json);
      expect(
        msg.withAction(msg.action).captionSide?.name,
        value == 'future' ? null : value,
      );
    }
    final post = ScheduledPost.fromJson({
      'schedule_id': 's',
      'author_id': 'a',
      'text': 'B',
      'publish_at': '2027-01-01T10:00:00Z',
      'status': 'pending',
      'attachment_count': 2,
      'caption_side': 'below',
    });
    expect(post.attachmentCount, 2);
    expect(post.captionSide, CaptionSide.below);
  });
  testWidgets('author can reposition captions on a narrow screen', (
    tester,
  ) async {
    CaptionSide? value;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 240,
            child: CaptionPositionField(null, (v) => value = v),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(CaptionPositionField));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сверху').last);
    await tester.pumpAndSettle();
    expect(value, CaptionSide.above);
    expect(tester.takeException(), isNull);
  });
}

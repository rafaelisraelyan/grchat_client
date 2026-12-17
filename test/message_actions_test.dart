import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Connection extends GrchatConnection {
  final requests = <({String type, Map<String, dynamic> fields})>[];
  int received = 0;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add((type: type, fields: fields));
    if (type == 'read_state' || type == 'read_mark') {
      return {
        'type': type == 'read_mark' ? 'read_marked' : 'read_state',
        'states': [
          {'dm_id': 'd', 'unread': type == 'read_mark' ? 0 : 3},
          {'channel_id': 'hidden', 'unread': 4},
        ],
      };
    }
    if (type == 'file_offer') {
      received = 0;
      return {'file_id': fields['filename']};
    }
    if (type == 'file_chunk') {
      received += base64Decode(fields['data']).length;
      return {'received_bytes': received};
    }
    if (type == 'file_get') {
      return {
        'type': 'file_begin',
        'transfer_id': fields['transfer_id'],
        'file_id': 'album',
        'size_bytes': 24577,
        'total_chunks': 2,
      };
    }
    if (type == 'file_read') {
      return {
        'type': 'file_data',
        'transfer_id': fields['transfer_id'],
        'file_id': 'album',
        'index': 0,
        'data': base64Encode(Uint8List(24576)),
        'end': false,
      };
    }
    return {'type': 'ok'};
  }
}

class _Account extends SessionState {
  @override
  Session build() => Session(userId: 'u', nick: 'Лена', token: 'fixture');
}

void main() {
  test('read synchronization requires a separate explicit mark', () async {
    final connection = _Connection();
    addTearDown(connection.dispose);
    final repo = ChatRepository(connection, _Account().build());
    expect(await repo.readCounts(['d:d']), {'d:d': 3});
    expect(connection.requests.single.type, 'read_state');
    expect(
      connection.requests.single.fields.containsKey('message_id'),
      isFalse,
    );
    expect(await repo.readCounts(['d:d'], mark: 'm'), {'d:d': 0});
    expect(connection.requests.last.type, 'read_mark');
    expect(connection.requests.last.fields['message_id'], 'm');
    expect(connection.requests.last.fields['dm_id'], 'd');
  });

  test('a newer counter snapshot keeps personal choice and removes deleted previews', () {
    final state = MessageActionState.fromJson({
      'quote': {'author_nick': 'Анна', 'text': 'исходник'},
      'reply_to_id': 'origin',
      'reaction_version': 3,
      'counts': {'like': 1},
      'my_reaction': 'like',
    });
    final updated = state.reactionChanged({
      'reaction_version': 4,
      'counts': {'like': 2},
    });
    expect(updated.mine, 'like');
    expect(updated.reactionChanged({'reaction_version': 2}).counts, {
      'like': 2,
    });
    final deleted = updated.originalChanged(null);
    expect(deleted.unavailable, isTrue);
    expect(deleted.quoteAuthor, isNull);
    expect(deleted.quoteText, isNull);
    expect(deleted.replyTo, isNull);
    expect(
      deleted.reactionChanged({
        'reaction_version': 5,
        'my_reaction': null,
      }).mine,
      isNull,
    );
  });
  test(
    'uploads cross source boundaries without creating an intermediate message',
    () async {
      final conn = _Connection();
      addTearDown(conn.dispose);
      final api = FileApi(conn, _Account().build());
      await api.uploadFiles(
        dmId: 'd',
        text: 'caption',
        active: () => true,
        files: [
          for (final name in ['a.txt', 'b.txt'])
            (
              name: name,
              length: 24580,
              mime: 'text/plain',
              digest: null,
              open: () => Stream<List<int>>.fromIterable([
                Uint8List(44),
                Uint8List(24536),
              ]),
            ),
        ],
      );
      expect(conn.requests.map((v) => v.type), [
        'file_offer',
        'file_chunk',
        'file_chunk',
        'file_offer',
        'file_chunk',
        'file_chunk',
        'file_commit_many',
      ]);
      expect(conn.requests.last.fields['file_ids'], ['a.txt', 'b.txt']);
      expect(conn.requests.last.fields['text'], 'caption');
    },
  );
  test('addressed download cancellation stops before the next chunk', () async {
    final conn = _Connection();
    addTearDown(conn.dispose);
    final api = FileApi(conn, _Account().build(), transfers: () => true);
    final cancellation = MediaTransferCancellation();
    await expectLater(
      api.receiveAddressed(
        'album',
        cancellation,
        onProgress: (_) => cancellation.cancel(),
      ),
      throwsA(isA<MediaTransferCancelled>()),
    );
    expect(conn.requests.map((r) => r.type), [
      'file_get',
      'file_read',
      'file_cancel',
    ]);
    expect(
      conn.requests.map((r) => r.fields['transfer_id']).toSet(),
      hasLength(1),
    );
  });
  testWidgets('Atlas reply action only appears after feature negotiation', (
    t,
  ) async {
    final item = Message.fromJson({
      'message_id': 'm',
      'text': 'Исходное сообщение',
      'author_nick': 'Анна',
      'author_id': 'u',
      'dm_id': 'd',
      'counts': {'fire': 3},
      'reaction_version': 1,
      'my_reaction': 'fire',
    });
    final c = ProviderContainer(
      overrides: [
        sessionProvider.overrideWith(_Account.new),
        messageFeaturesProvider.overrideWith(
          (_) async => {
            'message_reply_v',
            'message_reaction_v',
            'read_state_v',
          },
        ),
      ],
    );
    addTearDown(c.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: MessageList(messages: [item], myId: 'u'),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('🔥 3'), findsOneWidget);
    await t.tapAt(t.getCenter(find.text('Исходное сообщение')), buttons: 2);
    await t.pumpAndSettle();
    expect(find.text('Прочитать до этого сообщения'), findsOneWidget);
    await t.tap(find.text('Ответить'));
    await t.pumpAndSettle();
    expect(c.read(replyingMessageProvider)?.id, 'm');
  });
}

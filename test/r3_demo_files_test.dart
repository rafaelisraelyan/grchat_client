import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo_data.dart';

AttachmentSource _sample(String name, String mime, List<int> bytes) => (
  name: name,
  length: bytes.length,
  mime: mime,
  digest: sha256.convert(bytes),
  open: () => Stream<List<int>>.value(bytes),
);

void main() {
  late DemoConnection demo;
  late FileApi files;
  late Session session;
  late ChatRepository chat;
  late PostRepository posts;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    demo = DemoConnection();
    session = Session(
      userId: DemoConnection.selfId,
      nick: DemoConnection.selfName,
      token: 'local-demo',
    );
    files = FileApi(demo, session, recovery: () => true, transfers: () => true);
    chat = ChatRepository(demo, session);
    posts = PostRepository(demo, session);
  });
  tearDown(() => demo.dispose());

  test('A video note is excluded from ordinary gallery media and remembers its upload ID', () async {
    final bytes = [11, 12, 13];
    final offer = {
      'channel_id': 'materials',
      'filename': 'note.mp4',
      'mime': 'video/mp4',
      'size_bytes': bytes.length,
      'upload_id': 'demo-note',
      'media': {
        'v': 1,
        'kind': 'video_note',
        'duration_ms': 1000,
        'width': 256,
        'height': 256,
        'sha256': sha256.convert(bytes).toString(),
      },
    };
    final accepted = await demo.request('file_offer', fields: offer);
    final fileId = accepted['file_id'];
    await demo.request(
      'file_chunk',
      fields: {'file_id': fileId, 'data': base64Encode(bytes), 'index': 0},
    );
    final resumed = await demo.request('file_offer', fields: offer);
    expect(resumed['received_bytes'], bytes.length);
    await demo.request('file_commit', fields: {'file_id': fileId});
    expect(
      (await demo.request('file_offer', fields: offer))['committed'],
      isTrue,
    );
    final all = await files.attachmentsIndex(channelId: 'materials');
    expect(all.items.single.mediaKind, 'video_note');
    expect(
      (await files.attachmentsIndex(
        channelId: 'materials',
        kind: 'media',
      )).items,
      isEmpty,
    );
    final message = (await chat.historyChannel('materials')).single;
    expect(message.media?.sha256, sha256.convert(bytes).toString());
  });

  test('A reserved upload is bounded and abort releases its budget', () async {
    Future<Map<String, dynamic>> offer(int length) => demo.request(
      'file_offer',
      fields: {
        'dm_id': 'lena',
        'filename': 'f.bin',
        'mime': 'application/octet-stream',
        'size_bytes': length,
      },
    );
    const capacity = 64 * 1024 * 1024;
    expect((await offer(capacity + 1))['type'], 'error');
    final reserved = await offer(capacity);
    expect((await offer(1))['type'], 'error');
    await demo.request('file_abort', fields: {'file_id': reserved['file_id']});
    expect((await offer(1))['type'], 'file_accepted');
  });

  test(
    'Demo advertises the transfer, album, viewer and scheduling APIs',
    () async {
      final pong = await demo.request('ping');
      for (final feature in [
        'message_reply_v',
        'multi_attachment_v',
        'file_transfer_v',
        'file_recovery_v',
        'post_silent_v',
        'post_silent_files_v',
        'schedule_silent_v',
        'schedule_files_v',
      ]) {
        expect(pong[feature], 1, reason: feature);
      }
    },
  );

  test('A DM album has one owner, independent pages and identical addressed and legacy bytes', () async {
    final data = Uint8List.fromList(
      List.generate(4 * 24576 + 17, (i) => i % 199),
    );
    await files.uploadFiles(
      dmId: 'lena',
      text: 'Альбом',
      active: () => true,
      files: [
        _sample('Карта.png', 'image/png', data),
        _sample('Запись.mp4', 'video/mp4', [4, 5, 6]),
      ],
    );
    final message = (await chat.historyDm('lena')).last;
    expect(message.attachments, hasLength(2));
    final first = await files.attachmentsIndex(dmId: 'lena', limit: 1);
    expect(first.hasMore, isTrue);
    final image = first.items.single;
    final second = await files.attachmentsIndex(
      dmId: 'lena',
      limit: 1,
      beforeId: image.attachmentId,
    );
    final video = second.items.single;
    expect(second.hasMore, isFalse);
    expect(image.isImage, isTrue);
    expect(video.isVideo, isTrue);
    for (final item in [image, video]) {
      expect(item.messageId, message.id);
      expect(item.messageKind, 'text');
      expect(item.mediaKind, isNull);
      expect(item.authorNick, DemoConnection.selfName);
      expect(DateTime.tryParse(item.createdAt), isNotNull);
      final context = await chat.messageContext(item.messageId, dmId: 'lena');
      final owner = context.singleWhere((m) => m.id == item.messageId);
      expect(owner.dmId, 'lena');
      expect(
        owner.attachments.singleWhere((a) => a.fileId == item.fileId).sizeBytes,
        item.sizeBytes,
      );
    }
    expect((await files.attachmentsIndex(channelId: 'lena')).items, isEmpty);
    final progress = <double>[];
    final bytes = await files.receiveAddressed(
      image.fileId,
      MediaTransferCancellation(),
      onProgress: progress.add,
    );
    expect(progress, hasLength(2));
    expect(progress.last, 1);
    expect(bytes, data);
    expect(await FileApi(demo, session).download(image.fileId), data);
    expect(await files.download(video.fileId), [4, 5, 6]);
  });

  test('Read cancellation and deletion revoke cursors without affecting other reads', () async {
    await files.upload(
      channelId: 'main',
      dmId: null,
      filename: 'a.txt',
      bytes: Uint8List.fromList([7]),
      mime: 'text/plain',
    );
    final entry = (await files.attachmentsIndex(channelId: 'main'))
        .items
        .single;
    for (final id in ['a', 'b']) {
      final result = await demo.request(
        'file_get',
        fields: {'transfer_id': id, 'file_id': entry.fileId},
      );
      expect(result['transfer_id'], id);
    }
    await demo.request('file_cancel', fields: {'transfer_id': 'a'});
    Future<String> read(String id) async =>
        (await demo.request(
              'file_read',
              fields: {'transfer_id': id, 'index': 0},
            ))['type']
            as String;
    expect(await read('a'), 'error');
    expect(await files.download(entry.fileId), [7]);
    await chat.deleteMessage(entry.messageId);
    expect(await read('b'), 'error');
    expect((await files.attachmentsIndex(channelId: 'main')).items, isEmpty);
  });

  test(
    'Rejected partial commit retains staging and retry publishes once',
    () async {
      final before = (await chat.historyChannel('journal')).length;
      final ids = <String>[];
      for (var i = 0; i < 2; i++) {
        final offer = await demo.request(
          'file_offer',
          fields: {
            'channel_id': 'journal',
            'size_bytes': 1,
            'filename': '${i + 1}.png',
            'mime': 'image/png',
          },
        );
        ids.add(offer['file_id'] as String);
      }
      Future<Map<String, dynamic>> commit() => demo.request(
        'file_commit_many',
        fields: {'file_ids': ids, 'silent': true, 'text': 'Карты'},
      );
      for (final id in ids) {
        expect((await commit())['type'], 'error');
        expect((await chat.historyChannel('journal')).length, before);
        final chunk = await demo.request(
          'file_chunk',
          fields: {
            'file_id': id,
            'index': 0,
            'data': base64Encode([1]),
          },
        );
        expect(chunk['received_bytes'], 1);
      }
      final pushed = demo.pushes.firstWhere((m) => m['type'] == 'message_new');
      final sent = await commit();
      expect(sent['type'], 'message_sent');
      expect((await pushed)['silent'], isTrue);
      expect(await commit(), sent);
      expect((await chat.historyChannel('journal')).length, before + 1);
      final index = await files.attachmentsIndex(channelId: 'journal');
      expect(index.items.map((f) => f.fileId), ids);
      expect(index.items.every((f) => f.messageKind == 'post'), isTrue);
      final context = await chat.messageContext(
        index.items.first.messageId,
        channelId: 'journal',
      );
      expect(
        context.singleWhere((m) => m.id == sent['message_id']).attachments,
        hasLength(2),
      );
    },
  );

  testWidgets(
    'A scheduled silent album survives edits and only enters the index on publication',
    (tester) async {
      final date = DateTime.now().toUtc().add(const Duration(hours: 1));
      await files.uploadFiles(
        channelId: 'journal',
        text: 'План',
        silent: true,
        active: () => true,
        schedule: (id: 'schedule-a', date: date),
        files: [
          _sample('a.png', 'image/png', [7]),
          _sample('b.png', 'image/png', [8]),
        ],
      );
      expect(
        (await files.attachmentsIndex(channelId: 'journal')).items,
        isEmpty,
      );
      expect(await posts.listScheduledPosts('main'), isEmpty);
      final queued = (await posts.listScheduledPosts('journal')).single;
      expect(queued.pending, isTrue);
      expect(queued.silent, isTrue);
      await posts.schedulePost(
        'journal',
        'Новый план',
        date.add(const Duration(hours: 1)),
        scheduleId: queued.id,
        edit: true,
      );
      await tester.pump(const Duration(minutes: 90));
      expect(
        (await files.attachmentsIndex(channelId: 'journal')).items,
        isEmpty,
      );
      await tester.pump(const Duration(hours: 1));
      final published = (await posts.listScheduledPosts('journal')).single;
      expect(published.pending, isFalse);
      expect(published.silent, isTrue);
      final message = await posts.getPost('journal', published.postId!);
      expect(message.text, 'Новый план');
      expect(message.attachments, hasLength(2));
      expect(await files.download(message.attachments.last.fileId), [8]);
    },
  );

  test('Cancelling a queued file releases it before publication', () async {
    await files.uploadFiles(
      channelId: 'journal',
      text: 'Снимок',
      active: () => true,
      schedule: (
        id: 'schedule-b',
        date: DateTime.now().add(const Duration(hours: 3)),
      ),
      files: [
        _sample('a.png', 'image/png', [9]),
      ],
    );
    await posts.cancelScheduledPost('journal', 'schedule-b');
    expect(await posts.listScheduledPosts('journal'), isEmpty);
    expect((await files.attachmentsIndex(channelId: 'journal')).items, isEmpty);
  });
}

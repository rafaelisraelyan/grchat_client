import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/video_thumbnail.dart';
import 'package:grchat_client/src/chat/widgets/dm_info_panel.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/media/video_thumbnail.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _User extends SessionState {
  @override
  Session build() => Session(userId: 'u1', nick: 'Test', token: 'fixture');
}

class _Home extends HomeState {
  @override
  HomeData build() {
    final dm = DmThread(
      id: 'dm',
      isGroup: false,
      members: [
        DmMember(userId: 'u1', nick: 'Test'),
        DmMember(userId: 'u2', nick: 'Друг'),
      ],
    );
    return HomeData(
      scope: DmScope(dm, 'u1'),
      dms: [dm],
      messages: const [],
      members: const [],
      loading: false,
    );
  }
}

Map<String, dynamic> _video(String id, String? thumb) => {
  'attachment_id': id,
  'file_id': 'f$id',
  'message_id': 'm$id',
  'filename': '$id.mp4',
  'mime': 'video/mp4',
  'size_bytes': 128 * 1024 * 1024,
  'thumbnail_jpeg': thumb,
};

class _Wire extends GrchatConnection {
  _Wire(this.thumb);
  final String thumb;
  final events = StreamController<Map<String, dynamic>>.broadcast();
  final contexts = <String, Completer<Map<String, dynamic>>>{};
  final downloads = <String>[];
  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type == 'attachments_index') {
      return {
        'attachments': [
          _video('v1', thumb),
          {..._video('note', thumb), 'media_kind': 'video_note'},
          {
            ..._video('image', null),
            'mime': 'image/png',
            'filename': 'large.png',
          },
        ],
      };
    }
    if (type == 'message_context') {
      expect(fields['dm_id'], 'dm');
      final id = fields['message_id'] as String;
      final response = Completer<Map<String, dynamic>>();
      contexts[id] = response;
      return response.future;
    }
    if (type == 'file_get') downloads.add(fields['file_id'] as String);
    throw StateError('Unexpected $type');
  }
}

void main() {
  final jpeg = File('tool/redesign_media/route.jpg').readAsBytesSync();
  final wire = base64Encode(jpeg);
  test('ordinary previews share strict thumbnail bounds and never affect the original file', () {
    expect(Attachment.fromJson(_video('v1', wire)).thumbnail?.jpeg, jpeg);
    expect(
      AttachmentIndexEntry.fromJson(_video('v2', wire))
          .attachment
          .thumbnail
          ?.jpeg,
      jpeg,
    );
    for (final value in [null, '', '!!!!', 'A' * 11000]) {
      final file = Attachment.fromJson(_video('v1', value));
      expect(file.thumbnail, isNull);
      expect(file.sizeBytes, 128 * 1024 * 1024);
    }
    expect(
      Attachment.fromJson({..._video('bad', wire), 'mime': 'application/pdf'})
          .thumbnail,
      isNull,
    );
  });

  test(
    'one decoder, bounded backlog and recovery from unsupported files',
    () async {
      var running = 0, maximum = 0, jobs = 0;
      final start = Completer<void>();
      final queue = VideoThumbnailQueue((file) async {
        jobs++;
        running++;
        if (running > maximum) maximum = running;
        await start.future;
        running--;
        if (file.path == '2') throw const FormatException();
        return VideoNoteThumbnail.fromBytes(jpeg);
      });
      final results = [for (var i = 0; i < 8; i++) queue.extract(File('$i'))];
      start.complete();
      expect(await Future.wait(results), [
        wire,
        wire,
        null,
        wire,
        wire,
        null,
        null,
        null,
      ]);
      expect(maximum, 1);
      expect(jobs, 5);
      expect(await queue.extract(File('ok')), wire);
    },
  );

  Future<_Wire> pump(WidgetTester t) async {
    final conn = _Wire(wire);
    addTearDown(conn.events.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWith(_User.new),
          connectionProvider.overrideWithValue(conn),
          homeStateProvider.overrideWith(_Home.new),
          messageFeaturesProvider.overrideWith(
            (ref) async => {'message_reply_v', 'file_recovery_v'},
          ),
        ],
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: Center(
                    child: AttachmentView(
                      attachment: Attachment.fromJson(_video('chat', wire)),
                    ),
                  ),
                ),
                const DmInfoPanel(),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return conn;
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  testWidgets(
    'gallery shows a real video still without starting full transfers',
    (t) async {
      final conn = await pump(t);
      expect(key('index.thumbnail.fv1'), findsOneWidget);
      expect(key('chat.thumbnail.fchat'), findsOneWidget);
      expect(key('index.thumbnail.fnote'), findsNothing);
      expect(conn.downloads, isEmpty);
      expect(conn.contexts, isEmpty);
    },
  );

  testWidgets(
    'gallery opens outside history, ignores stale response, closes on revocation',
    (t) async {
      final conn = await pump(t);
      final target = key('index.open.fv1');
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      final offset = t.getTopLeft(target);
      await t.tap(target);
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      expect(key('viewer.frame'), findsOneWidget);
      // Photos precede the video section even when server timestamps tie.
      expect(find.text('2 из 2'), findsOneWidget);
      expect(conn.contexts.keys, ['mv1']);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pump();
      expect(conn.contexts.keys, ['mv1', 'mimage']);
      conn.contexts['mv1']!.complete({'messages': []});
      await t.pump();
      expect(find.text('1 из 2'), findsOneWidget);
      conn.events.add({
        'type': 'message_deleted',
        'message_id': 'mimage',
        'dm_id': 'dm',
      });
      await t.pumpAndSettle();
      conn.contexts['mimage']!.complete({'messages': []});
      await t.pumpAndSettle();
      expect(key('viewer.frame'), findsNothing);
      expect(key('index.open.fimage'), findsNothing);
      expect(target.hitTestable(), findsOneWidget);
      expect(conn.downloads, isEmpty);
      expect(offset.dx, t.getTopLeft(target).dx);
    },
  );

  testWidgets(
    'access check rejects a different message before opening or forwarding',
    (t) async {
      final conn = await pump(t);
      final target = key('index.open.fimage');
      final before = t.getTopLeft(target);
      await t.tap(target);
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      conn.contexts['mimage']!.complete({
        'messages': [
          {
            'message_id': 'mimage',
            'dm_id': 'elsewhere',
            'attachments': [_video('image', null)],
          },
        ],
      });
      await t.pumpAndSettle();
      expect(key('viewer.frame'), findsNothing);
      expect(find.byTooltip('Переслать'), findsNothing);
      expect(conn.downloads, isEmpty);
      expect(t.getTopLeft(target), before);
    },
  );
}

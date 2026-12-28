import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/forward_draft.dart';
import 'package:grchat_client/src/chat/forward_pins.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart';
import 'package:grchat_client/src/chat/widgets/forward_composer.dart';
import 'package:grchat_client/src/chat/widgets/saved_messages.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo.dart' show createDemoContainer;
import '../tool/redesign_demo_data.dart';

typedef _Json = Map<String, dynamic>;

class _RecordingConnection extends DemoConnection {
  final requests = <(String, _Json)>[];
  @override
  String get cacheEndpoint => 'forward-test.invalid:8443';
  bool failAfterWrite = false;
  bool denyProfile = false;
  String? rejectForward;
  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    requests.add((type, fields));
    if (type == 'message_forward' && rejectForward != null) {
      return {'type': 'error', 'code': rejectForward};
    }
    if (type == 'forward_profile' && denyProfile) {
      return {'type': 'error', 'code': 'NOT_FOUND'};
    }
    final result = await super.request(type, reqId: reqId, fields: fields);
    if (type == 'message_forward' && failAfterWrite) {
      failAfterWrite = false;
      throw TimeoutException('lost reply');
    }
    return result;
  }

  List<_Json> calls(String type) => [
    for (final entry in requests)
      if (entry.$1 == type) entry.$2,
  ];
}

class _RaceConnection extends _RecordingConnection {
  final channel = StreamController<_Json>.broadcast(sync: true);
  final sockets = StreamController<ConnStatus>.broadcast(sync: true);
  int generation = 1;
  final cursors = <_Json>[];
  bool revokeInHistory = false;
  bool namedHistory = false;
  bool revokeInPreview = false;
  @override
  int get socketGeneration => generation;
  @override
  Stream<_Json> get pushes => channel.stream;
  @override
  Stream<ConnStatus> get status => sockets.stream;

  void revoke() => channel.add({'type': 'forward_privacy_changed'});
  void reconnect() {
    generation++;
    sockets.add(ConnStatus.connected);
  }

  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    if (type == 'social_feed' && fields['filter'] == 'friends') {
      requests.add((type, fields));
      return {
        'type': 'social_feed_ok',
        'items': [
          for (final (id, nick, st) in [
            ('l', 'Лена', 'accepted'),
            ('a', 'Антон', 'accepted'),
            ('p', 'Не друг', 'pending'),
          ])
            {
              'id': id,
              'kind': 'friend',
              'nick': nick,
              'status': st,
              'created_at': '2026-01-01T10:00:00Z',
            },
        ],
      };
    }
    if (type == 'history' && (revokeInHistory || namedHistory)) {
      cursors.add(fields);
      final result = <String, dynamic>{
        'messages': [
          {
            'message_id': fields.containsKey('before_id') ? 'older' : 'latest',
            'dm_id': fields['dm_id'],
            'text': 'Доступный текст',
            'forwarded': true,
            'forward_origin': {'author_id': 'author', 'author_nick': 'Автор'},
          },
        ],
      };
      if (revokeInHistory) revoke();
      return result;
    }
    final result = await super.request(type, reqId: reqId, fields: fields);
    if (type == 'forward_preview' && revokeInPreview) revoke();
    return result;
  }

  void closeEvents() {
    unawaited(channel.close());
    unawaited(sockets.close());
  }
}

Finder _key(String id) => find.byKey(ValueKey(id));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('ordered copies, individual captions, comment and idempotent retry are separate from regular send', () async {
    final connection = _RecordingConnection();
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final repo = app.read(chatRepositoryProvider);
    final items = (await repo.historyDm('lena')).take(2).toList();
    expect(items, hasLength(2));
    final saved = await repo.openSaved();
    expect(saved.title('mira'), 'Избранное');
    expect(saved.isSaved, isTrue);
    expect((await repo.dmList()).any((d) => d.id == saved.id), isFalse);
    Future<void> send(String comment) => repo.forwardBatch(
      target: 'd:saved',
      messages: items,
      requestId: 'same',
      hideAuthor: true,
      removeCaption: true,
      comment: comment,
    );
    await send('Комментарий');
    await send('Комментарий');
    final copies = await repo.historyDm(saved.id);
    expect(copies, hasLength(3));
    expect(copies.take(2).map((m) => m.text), items.map((m) => m.text));
    expect(
      copies
          .take(2)
          .every((m) => m.action.origin == null && m.action.forwarded),
      isTrue,
    );
    expect(copies.last.text, 'Комментарий');
    expect(copies.last.action.forwarded, isFalse);
    await expectLater(send('Другое'), throwsA(isA<GrchatException>()));
    final fields = connection.calls('message_forward').first;
    expect(fields['source_message_ids'], items.map((e) => e.id));
    expect(fields['expected_edited_at'], [null, null]);
    expect(fields.containsKey('source_message_id'), isFalse);
    expect(fields['hide_author'], isTrue);
    expect(fields['remove_caption'], isTrue);
    expect(connection.calls('message_send'), isEmpty);
    expect(connection.calls('message_context'), isEmpty);
    expect(connection.calls('file_read'), isEmpty);
    expect(connection.calls('file_offer'), isEmpty);
  });

  test('invalid batch never reaches transport and old capabilities cannot silently upload a copy', () async {
    final connection = _RecordingConnection();
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final repo = app.read(chatRepositoryProvider);
    final source = await repo.historyDm('lena');
    final other = (await repo.historyDm('team')).first;
    for (final messages in <List<Message>>[
      [],
      [source.first, source.first],
      [source.first, other],
      List.filled(8, other),
    ]) {
      await expectLater(
        repo.previewForward('d:saved', messages),
        throwsArgumentError,
      );
    }
    expect(connection.calls('forward_preview'), isEmpty);
    expect(canForwardMessage(other, {'message_forward_v'}), isFalse);
    expect(canForwardMessage(other, {'forward_privacy_v'}), isTrue);
  });

  test('late history and pagination preserve visible text without restoring revoked attribution', () async {
    final connection = _RaceConnection();
    addTearDown(connection.closeEvents);
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final home = app.read(homeStateProvider.notifier);
    final saved = await app.read(chatRepositoryProvider).openSaved();
    connection.revokeInHistory = true;
    await home.selectDm(saved);
    expect(connection.cursors.single.containsKey('before_id'), isFalse);
    expect(app.read(homeStateProvider).messages.single.action.origin, isNull);
    expect(await home.loadOlder(), 1);
    expect(connection.cursors.last['before_id'], 'latest');
    final page = app.read(homeStateProvider).messages;
    expect(page.map((m) => m.id), ['older', 'latest']);
    expect(
      page.every(
        (m) =>
            m.action.origin == null &&
            m.action.forwarded &&
            m.text == 'Доступный текст',
      ),
      isTrue,
    );
  });

  test('offline clears visible names without an invalidation push', () async {
    final connection = _RaceConnection()..namedHistory = true;
    addTearDown(connection.closeEvents);
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final home = app.read(homeStateProvider.notifier);
    await home.selectDm(await app.read(chatRepositoryProvider).openSaved());
    Message current() => app.read(homeStateProvider).messages.single;
    expect(current().action.origin?.authorId, 'author');
    connection.sockets.add(ConnStatus.offline);
    expect(current().action.origin, isNull);
    expect(current().action.forwarded, isTrue);
    expect(current().text, 'Доступный текст');
    connection.reconnect();
    expect(current().action.origin, isNull);
  });

  test('a new generation revokes attribution in a prepared draft', () async {
    final connection = _RaceConnection();
    addTearDown(connection.closeEvents);
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final source = Message.fromJson({
      'message_id': 'copy',
      'dm_id': 'user',
      'text': 'Сохранить',
      'forwarded': true,
      'forward_origin': {'author_id': 'a', 'author_nick': 'Автор'},
    });
    final controller = app.read(forwardDraftsProvider.notifier);
    controller.begin(preparedForward('d:saved', [source], true));
    expect(app.read(forwardDraftsProvider)['d:saved']!.anonymous, isFalse);
    connection.reconnect();
    final pending = app.read(forwardDraftsProvider)['d:saved']!;
    expect(pending.messages.single.action.origin, isNull);
    expect(pending.anonymous, isTrue);
  });

  test(
    'forward pins follow a contact into a DM and clear at sign out',
    () async {
      final connection = _RaceConnection();
      addTearDown(connection.closeEvents);
      final app = await createDemoContainer(connection);
      addTearDown(app.dispose);
      final pins = app.read(forwardPinsProvider.notifier);
      pins.toggle('saved');
      pins.toggle('d:team');
      pins.toggle('contact:lena');
      expect(app.read(forwardPinsProvider), ['contact:lena', 'd:team']);
      pins.replaceContact('contact:lena', 'd:lena');
      expect(app.read(forwardPinsProvider), ['d:lena', 'd:team']);
      pins.toggle('d:team');
      expect(app.read(forwardPinsProvider), ['d:lena']);
      app.read(sessionProvider.notifier).set(null);
      expect(app.read(forwardPinsProvider), isEmpty);
    },
  );

  test('ambiguous commit freezes payload, retry uses same ID, account change clears drafts', () async {
    final connection = _RaceConnection();
    addTearDown(connection.closeEvents);
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final repo = app.read(chatRepositoryProvider);
    final source = (await repo.historyDm('lena')).first;
    await app.read(messageFeaturesProvider.future);
    final controller = app.read(forwardDraftsProvider.notifier);
    final home = app.read(homeStateProvider.notifier);
    await home.selectDm(await repo.openSaved());
    final draft = preparedForward('d:saved', [source], true);
    controller.begin(draft);
    controller.edit(draft, comment: 'Секрет комментария');
    connection.failAfterWrite = true;
    await Future.wait([controller.send('d:saved'), controller.send('d:saved')]);
    expect(connection.calls('message_forward'), hasLength(1));
    expect(app.read(forwardDraftsProvider)['d:saved']!.uncertain, isTrue);
    expect(
      (await repo.pendingMessages(dmId: 'saved')).single.id,
      draft.requestId,
    );
    connection.revoke();
    expect(app.read(forwardDraftsProvider)['d:saved']!.anonymous, isTrue);
    controller.edit(draft, comment: 'Изменено');
    expect(
      app.read(forwardDraftsProvider)['d:saved']!.comment,
      'Секрет комментария',
    );
    await controller.send('d:saved');
    expect(app.read(forwardDraftsProvider), isEmpty);
    expect(connection.calls('message_forward').map((r) => r['hide_author']), [
      false,
      false,
    ]);
    expect((await repo.historyDm('saved')).map((m) => m.text), [
      source.text,
      'Секрет комментария',
    ]);
    expect(
      connection.calls('message_forward').map((r) => r['request_id']).toSet(),
      {draft.requestId},
    );
    controller.begin(preparedForward('d:saved', [source], false));
    app.read(sessionProvider.notifier).set(null);
    expect(app.read(forwardDraftsProvider), isEmpty);
  });

  test('definitive quota and media rejection allow editing without leaving a pending send', () async {
    final connection = _RecordingConnection();
    final app = await createDemoContainer(connection);
    addTearDown(app.dispose);
    final repo = app.read(chatRepositoryProvider);
    final source = (await repo.historyDm('lena')).first;
    await app.read(messageFeaturesProvider.future);
    final controller = app.read(forwardDraftsProvider.notifier);
    await app.read(homeStateProvider.notifier).selectDm(await repo.openSaved());
    for (final code in ['BAD_MEDIA', 'QUOTA_EXCEEDED']) {
      final draft = preparedForward('d:saved', [source], true);
      connection.rejectForward = code;
      controller.begin(draft);
      await controller.send('d:saved');
      final failed = app.read(forwardDraftsProvider)['d:saved']!;
      expect(failed.error, isNotEmpty);
      expect(failed.locked, isFalse);
      expect(await repo.pendingMessages(dmId: 'saved'), isEmpty);
      controller.edit(draft, comment: 'Новое');
      expect(app.read(forwardDraftsProvider)['d:saved']!.comment, 'Новое');
      controller.cancel(draft);
    }
  });

  testWidgets(
    'double bookmark is one operation and a lost reply reuses the saved receipt',
    (t) async {
      final connection = _RecordingConnection();
      final app = await createDemoContainer(connection);
      final repo = app.read(chatRepositoryProvider);
      final home = app.read(homeStateProvider.notifier);
      await home.init();
      final thread = app
          .read(homeStateProvider)
          .dms
          .firstWhere((d) => d.id == 'lena');
      await home.selectDm(thread);
      await app.read(messageFeaturesProvider.future);
      final source = app.read(homeStateProvider).messages.first;
      late Future<void> Function() bookmark;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(
            theme: GrchatTheme.atlas.darkTheme,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  bookmark = () => saveMessage(context, ref, source);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      connection.failAfterWrite = true;
      final saves = Future.wait([bookmark(), bookmark()]);
      await t.pumpAndSettle();
      await saves;
      expect(connection.calls('saved_open'), hasLength(1));
      expect(connection.calls('message_forward'), hasLength(1));
      final pending = (await repo.pendingMessages(dmId: 'saved')).single;
      final retry = bookmark();
      await t.pumpAndSettle();
      await retry;
      expect((await repo.historyDm('saved')).single.text, source.text);
      expect(await repo.pendingMessages(dmId: 'saved'), isEmpty);
      expect(connection.calls('message_forward').map((r) => r['request_id']), [
        pending.id,
        pending.id,
      ]);
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
    timeout: const Timeout(Duration(seconds: 10)),
  );

  test('media categories, filename, caption, independent note and no credentials in draft summary', () {
    final m = Message.fromJson({
      'message_id': 'm',
      'text': 'Подпись',
      'attachments': [
        {
          'file_id': 'f',
          'filename': 'Файл.png',
          'mime': 'image/png',
          'size_bytes': 10,
        },
        {
          'file_id': 'b',
          'filename': 'трек.wav',
          'mime': 'audio/wav',
          'size_bytes': 16,
        },
      ],
      'source_message_id': 'private',
      'session_token': 'private',
    });
    final draft = preparedForward('d:mine', [
      m,
    ], false).copyWith(comment: 'Отдельно', removeCaption: true);
    expect(draft.hasCaption, isTrue);
    expect(draft.comment, 'Отдельно');
    expect(forwardSummary(m, removeCaption: true), 'Файл.png · трек.wav');
    expect(forwardSummary(m), contains('Подпись'));
    expect(
      utf8.decode(utf8.encode(forwardSummary(m))),
      isNot(contains('private')),
    );
    expect(savedMatches(m, SavedCategory.media, 'файл'), isTrue);
    expect(savedMatches(m, SavedCategory.audio, 'WAV'), isTrue);
    expect(savedMatches(m, SavedCategory.files, ''), isFalse);
    expect(savedMatches(m, SavedCategory.all, 'подПИСЬ'), isTrue);
  });

  testWidgets(
    'a real destination opens a draft, preview never sends, cancel restores text',
    (t) async {
      final connection = _RaceConnection();
      addTearDown(connection.closeEvents);
      final app = await createDemoContainer(connection);
      final home = app.read(homeStateProvider.notifier);
      await home.init();
      await home.selectDm(
        app.read(homeStateProvider).dms.firstWhere((d) => d.id == 'lena'),
      );
      await app.read(messageFeaturesProvider.future);
      final input = TextEditingController(text: 'Черновик получателя');
      addTearDown(input.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(
            theme: GrchatTheme.atlas.darkTheme,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final scope = ref.watch(homeStateProvider).scope!;
                  return Column(
                    children: [
                      TextButton(
                        onPressed: () => showForwardCopy(
                          context,
                          ref.read(homeStateProvider).messages.first,
                        ),
                        child: const Text('Выбрать'),
                      ),
                      ForwardComposerSlot(
                        scope: scope,
                        child: TextField(controller: input),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder control) async {
        await t.tap(control);
        await t.pumpAndSettle();
      }

      await tap(find.text('Выбрать'));
      expect(_key('dest.saved'), findsOneWidget);
      expect(find.text('Отправить'), findsNothing);
      await tap(_key('forward.pin.d:team'));
      expect(find.byTooltip('Открепить получателя'), findsOneWidget);
      await t.enterText(_key('forward.search'), 'Антон');
      await t.pumpAndSettle();
      await tap(_key('forward.pin.friend:a'));
      await t.enterText(_key('forward.search'), '');
      await t.pumpAndSettle();
      expect(find.byTooltip('Открепить получателя'), findsNWidgets(2));
      expect(
        t.getTopLeft(_key('dest.friend:a')).dy,
        lessThan(t.getTopLeft(_key('dest.d:team')).dy),
      );
      await tap(_key('forward.pin.friend:a'));
      expect(find.byTooltip('Открепить получателя'), findsOneWidget);
      expect(_key('forward.destination'), findsNothing);
      expect(connection.calls('forward_preview'), isEmpty);
      expect(
        t.getTopLeft(_key('dest.saved')).dy,
        lessThan(t.getTopLeft(_key('dest.d:team')).dy),
      );
      await tap(_key('dest.d:team'));
      expect(connection.calls('message_forward'), isEmpty);
      await tap(_key('forward.confirm'));
      expect(app.read(homeStateProvider).scope?.key, 'd:team');
      expect(_key('forward.send'), findsOneWidget);
      expect(connection.calls('forward_preview'), hasLength(1));
      await tap(_key('forward.preview'));
      expect(_key('forward.caption'), findsNothing);
      await tap(_key('forward.author'));
      await tap(_key('forward.apply'));
      expect(app.read(forwardDraftsProvider)['d:team']!.hideAuthor, isTrue);
      await t.enterText(_key('forward.comment'), 'Примечание');
      await tap(_key('forward.cancel'));
      expect(connection.calls('message_forward'), isEmpty);
      expect(find.text('Черновик получателя'), findsOneWidget);
      expect(app.read(forwardDraftsProvider), isEmpty);
      expect(
        find.byTooltip('Предпросмотр и настройки пересылки'),
        findsNothing,
      );
      connection.revokeInPreview = true;
      await tap(find.text('Выбрать'));
      await tap(_key('dest.saved'));
      await tap(_key('forward.confirm'));
      expect(app.read(forwardDraftsProvider), isEmpty);
      expect(connection.calls('message_forward'), isEmpty);
      expect(app.read(homeStateProvider).scope?.key, 'd:team');
      expect(connection.calls('forward_preview'), hasLength(2));
      if (_key('forward.search').evaluate().isNotEmpty) {
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }
      connection.revokeInPreview = false;
      await tap(find.text('Выбрать'));
      await t.enterText(_key('forward.search'), 'Не друг');
      await t.pumpAndSettle();
      expect(_key('dest.friend:p'), findsNothing);
      expect(find.text('Нет доступных получателей'), findsOneWidget);
      await t.enterText(_key('forward.search'), 'Лена');
      await t.pumpAndSettle();
      expect(_key('dest.d:lena'), findsOneWidget);
      expect(_key('dest.friend:l'), findsNothing);
      await t.enterText(_key('forward.search'), 'Антон');
      await t.pumpAndSettle();
      expect(connection.calls('social_feed'), isNotEmpty);
      await tap(_key('dest.friend:a'));
      expect(connection.calls('dm_open'), isEmpty);
      await tap(_key('forward.confirm'));
      expect(connection.calls('dm_open').single['nick'], 'Антон');
      expect(app.read(homeStateProvider).scope?.key, 'd:anton');
      expect(_key('forward.send'), findsOneWidget);
      expect(
        find.byTooltip('Предпросмотр и настройки пересылки'),
        findsOneWidget,
      );
      expect(connection.calls('message_forward'), isEmpty);
      await tap(_key('forward.cancel'));
      expect(find.text('Черновик получателя'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
      app.dispose();
    },
  );

  testWidgets(
    'author header only looks up the destination profile, anonymous label is inert',
    (t) async {
      final connection = _RaceConnection();
      addTearDown(connection.closeEvents);
      final app = await createDemoContainer(connection);
      addTearDown(app.dispose);
      final repo = app.read(chatRepositoryProvider);
      await app.read(messageFeaturesProvider.future);
      final source = (await repo.historyDm('lena')).first;
      await repo.forwardBatch(
        target: 'd:team',
        messages: [source],
        requestId: 'profile',
        hideAuthor: false,
        removeCaption: false,
        comment: '',
      );
      final copy = (await repo.historyDm('team')).last;
      expect(copy.action.origin?.authorId, source.authorId);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(
            theme: GrchatTheme.atlas.darkTheme,
            home: Scaffold(
              body: Column(
                children: [
                  ForwardLabel(copy),
                  ForwardLabel(copy.withAction(copy.action.hideOrigin())),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.text('Переслано'), findsOneWidget);
      expect(find.byType(InkWell), findsOneWidget);
      await t.tap(find.byType(InkWell));
      await t.pumpAndSettle();
      expect(find.text('Профиль автора'), findsOneWidget);
      final fields = connection.calls('forward_profile').single;
      expect(fields['message_id'], copy.id);
      expect(fields['dm_id'], 'team');
      expect(fields.containsKey('source_message_id'), isFalse);
      expect(connection.calls('message_context'), isEmpty);
      connection.revoke();
      await t.pumpAndSettle();
      expect(find.text('Профиль автора'), findsNothing);
      connection.denyProfile = true;
      await t.tap(_key('forward.profile.${copy.id}'));
      await t.pumpAndSettle();
      expect(find.text('Профиль автора'), findsNothing);
      expect(connection.calls('message_context'), isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 5));
    },
  );

  Future<void> withPicker(
    WidgetTester t, {
    bool many = false,
    bool publication = false,
    double scale = 1,
    required Future<void> Function(
      ProviderContainer app,
      _RaceConnection connection,
      Message message,
    )
    verify,
  }) async {
    final connection = _RaceConnection();
    final app = await createDemoContainer(connection);
    try {
      final home = app.read(homeStateProvider.notifier);
      await home.init();
      final data = app.read(homeStateProvider);
      if (publication) {
        await home.selectStandaloneChannel(
          data.myChannels.firstWhere((c) => c.id == 'journal'),
        );
      } else {
        await home.selectDm(data.dms.firstWhere((d) => d.id == 'lena'));
      }
      await app.read(messageFeaturesProvider.future);
      final source = app.read(homeStateProvider).messages.first;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(
            theme: GrchatTheme.atlas.darkTheme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final scope = ref.watch(homeStateProvider).scope;
                  if (scope != null && scope.key == 'd:saved') {
                    return ForwardComposerSlot(
                      scope: scope,
                      child: const TextField(),
                    );
                  }
                  return TextButton(
                    onPressed: () => many
                        ? selectForwardMessages(context, ref, source)
                        : showForwardCopy(context, source),
                    child: const Text('Выбрать'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Выбрать'));
      await t.pumpAndSettle();
      expect(find.textContaining(source.text), findsOneWidget);
      await verify(app, connection, source);
      expect(connection.calls('message_forward'), isEmpty);
    } finally {
      await t.pumpWidget(const SizedBox.shrink());
      app.dispose();
      connection.closeEvents();
    }
  }

  for (final many in [false, true]) {
    for (final event in [
      'scope',
      'message_deleted',
      'message_edited',
      'subscription_removed',
    ]) {
      testWidgets('picker many=$many discards stale content on $event', (
        t,
      ) async {
        await withPicker(
          t,
          many: many,
          publication: event == 'subscription_removed',
          verify: (app, connection, source) async {
            if (event == 'scope') {
              final team = app
                  .read(homeStateProvider)
                  .dms
                  .firstWhere((d) => d.id == 'team');
              await app.read(homeStateProvider.notifier).selectDm(team);
            } else {
              connection.channel.add({
                'type': event,
                'message_id': source.id,
                if (source.dmId != null) 'dm_id': source.dmId,
                if (source.channelId != null) 'channel_id': source.channelId,
                if (event == 'message_edited') 'text': 'Новая редакция',
              });
            }
            await t.pumpAndSettle();
            expect(find.textContaining(source.text), findsNothing);
            expect(_key('forward.search'), findsNothing);
            expect(find.text('Получатель'), findsNothing);
            expect(app.read(forwardDraftsProvider), isEmpty);
          },
        );
      });
    }
  }

  for (final width in [400.0, 560.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets(
        'picker keeps search and recipient with IME at $width x$scale',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = Size(width, 600);
          addTearDown(t.view.resetPhysicalSize);
          addTearDown(t.view.resetDevicePixelRatio);
          addTearDown(t.view.resetViewInsets);
          await withPicker(
            t,
            scale: scale,
            verify: (app, connection, source) async {
              final input = _key('forward.search');
              final saved = _key('dest.saved');
              final next = _key('forward.confirm');
              await t.enterText(input, 'избр');
              t.view.viewInsets = const FakeViewPadding(bottom: 280);
              await t.pumpAndSettle();
              expect(find.text('избр'), findsOneWidget);
              for (final target in [input, saved]) {
                expect(target.hitTestable(), findsOneWidget);
                expect(t.getSize(target).height, greaterThanOrEqualTo(44));
              }
              await t.tap(saved);
              await t.pumpAndSettle();
              final targetLabel = _key('forward.destination');
              expect(targetLabel.hitTestable(), findsOneWidget);
              expect(t.widget<Text>(targetLabel).data, 'Избранное');
              expect(next.hitTestable(), findsOneWidget);
              expect(t.getSize(next).height, greaterThanOrEqualTo(44));
              await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
              await t.tap(next);
              await t.pumpAndSettle();
              expect(app.read(forwardDraftsProvider)['d:saved'], isNotNull);
              expect(connection.calls('forward_preview'), hasLength(1));
              await t.tap(_key('forward.preview'));
              await t.pumpAndSettle();
              final author = _key('forward.author');
              final apply = _key('forward.apply');
              await t.ensureVisible(author);
              await t.pumpAndSettle();
              for (final target in [author, apply]) {
                expect(target.hitTestable(), findsOneWidget);
                expect(t.getSize(target).height, greaterThanOrEqualTo(44));
              }
              await t.tap(author);
              await t.pumpAndSettle();
              await t.tap(apply);
              await t.pumpAndSettle();
              expect(
                app.read(forwardDraftsProvider)['d:saved']!.hideAuthor,
                isTrue,
              );
            },
          );
        },
      );
    }
  }
}

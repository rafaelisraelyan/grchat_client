import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Connection extends GrchatConnection {
  final grants = <Map<String, dynamic>>[];
  bool supported = false;
  bool refuseNext = false;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type == 'ping') {
      return {'type': 'pong', if (supported) 'broadcast_roles_v': 1};
    }
    expect(type, 'channel_grant');
    grants.add(fields);
    if (refuseNext) {
      refuseNext = false;
      return {'type': 'error', 'code': 'NO_PERMISSION'};
    }
    return {'type': 'channel_granted'};
  }
}

Channel _channel(String role) =>
    Channel(id: 'channel', name: 'Публикации', type: 'text', role: role);

Widget _app(_Connection connection) => ProviderScope(
  overrides: [
    connectionProvider.overrideWithValue(connection),
    sessionProvider.overrideWith(_Account.new),
  ],
  child: MaterialApp(
    theme: grchatLight,
    home: Scaffold(
      body: Consumer(
        builder: (context, ref, _) => Column(
          children: [
            TextButton(
              onPressed: () => showChannelGrantDialog(context, ref, 'channel'),
              child: const Text('Прежнее приглашение'),
            ),
            TextButton(
              onPressed: () => showChannelGrantDialog(
                context,
                ref,
                'channel',
                allowedRoles: _channel('admin').grantableRoles(extended: true),
              ),
              child: const Text('Выдать роль администратором'),
            ),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  test('editor ownership, moderator actions and grants are distinct', () {
    final editor = _channel('editor');
    expect(editor.canPublish, isTrue);
    expect(editor.canEditPost(isOwn: true), isTrue);
    expect(editor.canDeletePost(isOwn: true), isTrue);
    expect(editor.canEditPost(isOwn: false), isFalse);
    expect(editor.canDeletePost(isOwn: false), isFalse);
    expect(editor.canModerate, isFalse);
    expect(editor.canManageRoles, isFalse);
    expect(editor.canManageSchedules, isTrue);
    expect(editor.canManageSchedule(isOwn: false), isFalse);
    expect(editor.grantableRoles(extended: true), isEmpty);

    final moderator = _channel('moderator');
    expect(moderator.canPublish, isFalse);
    expect(moderator.canEditPost(isOwn: true), isFalse);
    expect(moderator.canDeletePost(isOwn: false), isTrue);
    expect(moderator.canModerate, isTrue);
    expect(moderator.canManageRoles, isFalse);
    expect(moderator.canManageSchedules, isFalse);

    final owner = _channel('owner');
    final admin = _channel('admin');
    expect(owner.grantableRoles(extended: true), [
      'member',
      'editor',
      'moderator',
      'admin',
    ]);
    expect(admin.grantableRoles(extended: true), [
      'member',
      'editor',
      'moderator',
    ]);
    expect(owner.grantableRoles(extended: false), ['member', 'admin']);
    expect(admin.grantableRoles(extended: false), ['member']);
    expect(owner.canManageSchedule(isOwn: false), isTrue);
    expect(admin.canManageSchedule(isOwn: false), isTrue);
    expect(_channel('member').canDeletePost(isOwn: true), isFalse);
    expect(
      Channel(
        id: 'text',
        name: 'Текст',
        type: 'text',
        communityId: 'g',
        role: 'editor',
      ).canPublish,
      isFalse,
    );
  });

  test(
    'broadcast roles are negotiated through the explicit capability',
    () async {
      final connection = _Connection();
      addTearDown(connection.dispose);
      final container = ProviderContainer(
        overrides: [
          connectionProvider.overrideWithValue(connection),
          sessionProvider.overrideWith(_Account.new),
        ],
      );
      addTearDown(container.dispose);
      expect(
        await container.read(broadcastRolesSupportedProvider.future),
        isFalse,
      );
      connection.supported = true;
      container.invalidate(broadcastRolesSupportedProvider);
      expect(
        await container.read(broadcastRolesSupportedProvider.future),
        isTrue,
      );
    },
  );

  testWidgets(
    'grant selector is scoped to allowed roles and can retry a rejection',
    (tester) async {
      final connection = _Connection()..refuseNext = true;
      addTearDown(connection.dispose);
      tester.view.physicalSize = const Size(320, 570);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(connection));
      await tester.tap(find.text('Выдать роль администратором'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), ' Lev ');
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      expect(find.text('Админ'), findsNothing);
      expect(find.text('Редактор'), findsOneWidget);
      await tester.tap(find.text('Модератор'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
      expect(find.text('Нет прав для назначения этой роли'), findsOneWidget);
      expect(find.text('Модератор'), findsOneWidget);
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
      expect(connection.grants.map((grant) => grant['role']), [
        'moderator',
        'moderator',
      ]);
      expect(connection.grants.last['nick'], 'Lev');
      expect(connection.grants.last['channel_id'], 'channel');

      await tester.tap(find.text('Прежнее приглашение'));
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButtonFormField<String>), findsNothing);
      await tester.enterText(find.byType(TextField), 'Kot');
      await tester.pump();
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
      expect(connection.grants.last['role'], 'member');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('moderator can remove a post without an edit menu entry', (
    tester,
  ) async {
    final role = _channel('moderator');
    final message = Message(
      id: 'post',
      channelId: 'channel',
      authorId: 'editor',
      authorNick: 'Автор',
      text: 'Текст публикации',
      createdAt: '2026-12-09T12:00:00Z',
      kind: 'post',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          messageFeaturesProvider.overrideWith((ref) async => const <String>{}),
        ],
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: PostCard(
              message: message,
              canModerate: role.canModerate,
              canEdit: role.canEditPost(isOwn: false),
              canDelete: role.canDeletePost(isOwn: false),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(find.byType(PostCard)));
    await tester.pumpAndSettle();
    await tester.tap(findActionHint('Действия'));
    await tester.pumpAndSettle();
    expect(find.text('Удалить'), findsOneWidget);
    expect(find.text('Редактировать'), findsNothing);
    expect(find.text('Копировать текст'), findsOneWidget);
    await mouse.removePointer();
  });
}

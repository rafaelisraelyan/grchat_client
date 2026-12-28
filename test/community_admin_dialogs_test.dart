import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/community_admin.dart';
import 'package:grchat_client/src/chat/widgets/community_admin_dialogs.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

const _community = 'community';
const _date = '2026-12-09T12:00:00Z';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Connection extends GrchatConnection {
  final calls = <({String type, Map<String, dynamic> fields})>[];
  late FutureOr<Map<String, dynamic>> Function(String, Map<String, dynamic>)
  reply;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    calls.add((type: type, fields: fields));
    return reply(type, fields);
  }
}

Map<String, dynamic> _invite(String id, String status, {String? code}) => {
  'invite_id': id,
  'status': status,
  'creator_id': 'owner',
  'channel_id': 'lounge',
  'uses': 2,
  'max_uses': 3,
  'created_at': _date,
  'code': ?code,
};

Widget _app(_Connection connection) => ProviderScope(
  overrides: [
    connectionProvider.overrideWithValue(connection),
    sessionProvider.overrideWith(_Account.new),
  ],
  child: MaterialApp(
    theme: grchatLight,
    home: Scaffold(
      body: Builder(
        builder: (context) => Column(
          children: [
            TextButton(
              onPressed: () => showCommunityInvitations(
                context,
                communityId: _community,
                memberNickById: const {'owner': 'Модератор'},
                channelNameById: const {'lounge': 'Гостиная'},
              ),
              child: const Text('Показать приглашения'),
            ),
            TextButton(
              onPressed: () => showCommunityAuditLog(
                context,
                communityId: _community,
                memberNickById: const {'owner': 'Модератор'},
                channelNameById: const {'lounge': 'Гостиная'},
              ),
              child: const Text('Показать журнал'),
            ),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  late _Connection connection;

  setUp(() => connection = _Connection());
  tearDown(() => connection.dispose());

  test('admin support is negotiated separately from category layout', () async {
    final repo = CommunityAdminRepository(
      connection,
      Session(userId: 'owner', nick: 'Я', token: 'test'),
    );
    connection.reply = (_, _) => {'type': 'pong', 'community_layout_v': 1};
    expect(await repo.supported(), isFalse);
    connection.reply = (_, _) => {'type': 'pong', 'community_admin_v': 1};
    expect(await repo.supported(), isTrue);
  });

  testWidgets(
    'invitation codes copy on demand, revoke needs confirmation, pages use cursor',
    (tester) async {
      final copied = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var hasMembership = true;
      connection.reply = (type, fields) => switch (type) {
        'list_my_communities' => {
          'communities': [
            if (hasMembership)
              {'community_id': _community, 'name': 'Тема', 'role': 'owner'},
          ],
        },
        'community_invite_revoke' => {'type': 'community_invite_revoked'},
        'community_invites' => {
          'community_id': _community,
          'has_more': fields['before_id'] == null,
          'invites': fields['before_id'] == null
              ? [
                  _invite('first', 'active', code: 'active-test-code'),
                  _invite('second', 'expired', code: 'expired-test-code'),
                ]
              : [_invite('third', 'exhausted')],
        },
        _ => throw StateError('Unexpected operation $type'),
      };
      await tester.pumpWidget(_app(connection));
      await tester.tap(find.text('Показать приглашения'));
      await tester.pumpAndSettle();
      expect(find.text('Активно'), findsOneWidget);
      expect(find.text('Истёк срок'), findsOneWidget);
      expect(find.text('Создал Модератор'), findsNWidgets(2));
      expect(find.text('Канал Гостиная'), findsNWidgets(2));
      expect(find.text('active-test-code'), findsNothing);
      expect(find.text('expired-test-code'), findsNothing);
      expect(copied, isEmpty);

      await tester.tap(findActionHint('Скопировать код'));
      await tester.pumpAndSettle();
      expect(copied, ['active-test-code']);
      hasMembership = false;
      await tester.tap(findActionHint('Скопировать код'));
      await tester.pumpAndSettle();
      expect(copied, ['active-test-code']);
      expect(find.text('Доступ к приглашениям закрыт'), findsOneWidget);
      hasMembership = true;
      await tester.tap(findActionHint('Отозвать приглашение'));
      await tester.pumpAndSettle();
      expect(
        connection.calls.where(
          (call) => call.type == 'community_invite_revoke',
        ),
        isEmpty,
      );
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      await tester.tap(findActionHint('Отозвать приглашение'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Отозвать'));
      await tester.pumpAndSettle();
      expect(
        connection.calls
            .singleWhere((call) => call.type == 'community_invite_revoke')
            .fields['invite_id'],
        'first',
      );
      expect(find.text('Отозвано'), findsOneWidget);
      expect(findActionHint('Скопировать код'), findsNothing);

      final more = find.text('Показать более ранние');
      await tester.tap(more);
      await tester.pumpAndSettle();
      final pagination = connection.calls
          .where((call) => call.type == 'community_invites')
          .last;
      expect(pagination.fields['before_id'], 'second');
      expect(pagination.fields['limit'], 30);
      await tester.scrollUntilVisible(find.text('Лимит исчерпан'), 80);
      await tester.pumpAndSettle();
      expect(find.text('Лимит исчерпан'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('audit shows labels and identifiers without invitation secrets', (
    tester,
  ) async {
    connection.reply = (type, fields) {
      expect(type, 'community_audit');
      final older = fields['before_id'] != null;
      return {
        'community_id': _community,
        'has_more': !older,
        'events': [
          {
            'event_id': older ? 'older' : 'latest',
            'action': older ? 'channel_moved' : 'invite_revoked',
            'created_at': _date,
            'actor_id': older ? 'unknown-actor-id' : 'owner',
            'target_id': older ? 'lounge' : 'invite-record-id',
            'related_id': older ? 'unavailable-category-id' : 'lounge',
            'code': 'must-not-render',
          },
        ],
      };
    };
    await tester.pumpWidget(_app(connection));
    await tester.tap(find.text('Показать журнал'));
    await tester.pumpAndSettle();
    expect(find.text('Приглашение отозвано'), findsOneWidget);
    expect(
      find.text('Модератор отозвал приглашение для #Гостиная.'),
      findsOneWidget,
    );
    expect(find.textContaining('invite-record-id'), findsNothing);
    final disclosure = find.text('Технические подробности').first;
    await tester.tap(disclosure);
    await tester.pumpAndSettle();
    expect(find.text('Объект invite-record-id'), findsOneWidget);
    expect(find.text('must-not-render'), findsNothing);
    await tester.tap(disclosure);
    await tester.pumpAndSettle();
    final more = find.text('Показать более ранние');
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(connection.calls.last.fields['before_id'], 'latest');
    expect(find.text('Канал перемещён'), findsOneWidget);
    expect(
      find.text(
        'Участник переместил #Гостиная в категорию с недоступным названием.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('unknown-actor-id'), findsNothing);
  });

  testWidgets('audit denial has a localized empty state without data', (
    tester,
  ) async {
    connection.reply = (_, _) => {'type': 'error', 'code': 'NO_PERMISSION'};
    await tester.pumpWidget(_app(connection));
    await tester.tap(find.text('Показать журнал'));
    await tester.pumpAndSettle();
    expect(find.text('Недостаточно прав для этого действия'), findsOneWidget);
    expect(find.text('Показать более ранние'), findsNothing);
  });
}

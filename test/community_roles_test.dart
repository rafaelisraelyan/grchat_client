import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/community_channel_access.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/community_channel_access_dialog.dart';
import 'package:grchat_client/src/chat/widgets/community_role_dialog.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

const _community = 'community-id';
const _role = 'server-role-id';
const _user = 'member-id';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Connection extends GrchatConnection {
  final calls = <({String type, Map<String, dynamic> fields})>[];
  final events = StreamController<Map<String, dynamic>>.broadcast();
  final roles = <String, Map<String, dynamic>>{};
  bool supportsRoles = true;
  bool failRoleSave = false;
  bool failAclSave = false;
  var readLevel = 'inherit';
  var writeLevel = 'inherit';
  List<String> readRoleIds = [];

  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;

  void addRole(
    String id,
    String name, {
    String? color,
    List<String> members = const [],
  }) {
    roles[id] = {
      'role_id': id,
      'name': name,
      'color': color,
      'member_ids': members,
    };
  }

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    calls.add((type: type, fields: fields));
    switch (type) {
      case 'ping':
        return {
          'type': 'pong',
          'community_channel_acl_v': 1,
          if (supportsRoles) 'community_roles_v': 1,
        };
      case 'community_roles':
        return _roleSnapshot();
      case 'community_role_save':
        if (failRoleSave) {
          failRoleSave = false;
          return {'type': 'error', 'code': 'BAD_NAME'};
        }
        final id = fields['role_id'] as String? ?? _role;
        addRole(
          id,
          fields['name'] as String,
          color: fields['color'] as String?,
          members: roles[id]?['member_ids'] as List<String>? ?? const [],
        );
        return _roleSnapshot();
      case 'community_role_assign':
        final entry = roles[fields['role_id']]!;
        final ids = (entry['member_ids'] as List<String>).toSet();
        final userId = fields['user_id'] as String;
        if (fields['assigned'] == true) {
          ids.add(userId);
        } else {
          ids.remove(userId);
        }
        entry['member_ids'] = ids.toList();
        return _roleSnapshot();
      case 'community_role_delete':
        roles.remove(fields['role_id']);
        return _roleSnapshot();
      case 'community_members':
        return {
          'members': [
            {'user_id': _user, 'nick': 'Kot', 'role': 'member'},
          ],
        };
      case 'community_channel_acl_set':
        if (failAclSave) {
          failAclSave = false;
          return {'type': 'error', 'code': 'BAD_REQUEST'};
        }
        readLevel = fields['read_level'] as String;
        writeLevel = fields['write_level'] as String;
        readRoleIds = fields['read_role_ids'] as List<String>? ?? [];
        return _aclSnapshot();
      case 'community_channel_acl':
        return _aclSnapshot();
      default:
        throw StateError('Unexpected operation $type');
    }
  }

  Map<String, dynamic> _roleSnapshot() => {
    'type': 'community_roles',
    'community_id': _community,
    'can_manage': true,
    'roles': roles.values.toList(),
  };

  Map<String, dynamic> _aclSnapshot() => {
    'type': 'community_channel_acl',
    'community_id': _community,
    'channel_id': 'text',
    'read_level': readLevel,
    'write_level': writeLevel,
    'read_role_ids': readRoleIds,
    'can_manage': true,
    'can_write': true,
  };

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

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
              onPressed: () =>
                  showCommunityRoles(context, communityId: _community),
              child: const Text('Открыть роли'),
            ),
            TextButton(
              onPressed: () => showCommunityChannelAccess(
                context,
                communityId: _community,
                channel: Channel(id: 'text', name: 'Беседа', type: 'text'),
              ),
              child: const Text('Открыть права канала'),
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

  testWidgets(
    'role creation recovers from rejection and edit, assign, strip and delete use stable IDs',
    (tester) async {
      tester.view.physicalSize = const Size(320, 570);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      connection.failRoleSave = true;
      await tester.pumpWidget(_app(connection));
      await tester.tap(find.text('Открыть роли'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Создать роль'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Редакторы');
      await tester.enterText(find.byType(TextField).last, '#a1b2c3');
      await tester.pump();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(
        find.text('Название должно содержать от 1 до 40 символов'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        'Редакторы',
      );
      expect(
        connection.calls.where((call) => call.type == 'community_roles').length,
        2,
      );
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Редакторы'), findsOneWidget);
      expect(connection.roles[_role]?['color'], '#A1B2C3');

      Future<void> roleAction(String name, String action) async {
        await tester.tap(findActionHint('Действия роли $name'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }

      await roleAction('Редакторы', 'Изменить');
      await tester.enterText(find.byType(TextField).first, 'Авторы');
      await tester.enterText(find.byType(TextField).last, '');
      await tester.pump();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Авторы'), findsOneWidget);
      final update = connection.calls
          .where((call) => call.type == 'community_role_save')
          .last;
      expect(update.fields['role_id'], _role);
      expect(update.fields.containsKey('color'), isTrue);
      expect(update.fields['color'], isNull);

      await roleAction('Авторы', 'Управлять участниками');
      await tester.enterText(find.byType(TextField), 'kOt');
      await tester.pump();
      await tester.tap(find.text('Назначить роль'));
      await tester.pumpAndSettle();
      final assigned = connection.calls
          .where((call) => call.type == 'community_role_assign')
          .last;
      expect(assigned.fields['user_id'], _user);
      expect(assigned.fields['role_id'], _role);
      expect(assigned.fields['assigned'], isTrue);
      expect(assigned.fields.containsKey('nick'), isFalse);
      await tester.tap(find.text('Снять роль'));
      await tester.pumpAndSettle();
      expect(connection.calls.last.fields['assigned'], isFalse);
      expect(find.text('Назначить роль'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();

      await roleAction('Авторы', 'Удалить роль');
      await tester.tap(find.widgetWithText(FilledButton, 'Удалить'));
      await tester.pumpAndSettle();
      expect(connection.roles, isEmpty);
      expect(find.text('Пользовательских ролей пока нет'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ACL sends selected role IDs and keeps selection after server rejection',
    (tester) async {
      connection.addRole('role-2', 'Редакторы');
      connection.addRole('role-1', 'Модерация');
      connection.failAclSave = true;
      await tester.pumpWidget(_app(connection));
      await tester.tap(find.text('Открыть права канала'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byType(DropdownButtonFormField<CommunityChannelReadLevel>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Участники выбранных ролей').last);
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Без выбранных ролей канал видят только владелец и администраторы.',
        ),
        findsOneWidget,
      );
      final editors = find.widgetWithText(CheckboxListTile, 'Редакторы');
      final moderators = find.widgetWithText(CheckboxListTile, 'Модерация');
      await tester.tap(editors);
      await tester.pump();
      await tester.tap(moderators);
      await tester.pump();
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Сервер отклонил выбранные права'), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(editors).value, isTrue);
      expect(tester.widget<CheckboxListTile>(moderators).value, isTrue);
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();

      final requests = connection.calls.where(
        (call) => call.type == 'community_channel_acl_set',
      );
      expect(requests, hasLength(2));
      expect(requests.last.fields['read_level'], 'roles');
      expect(requests.last.fields['read_role_ids'], ['role-1', 'role-2']);
      expect(connection.readRoleIds, ['role-1', 'role-2']);
      expect(find.text('Права доступа #Беседа'), findsNothing);
    },
  );

  testWidgets('older ACL servers keep legacy modes without loading roles', (
    tester,
  ) async {
    connection.supportsRoles = false;
    await tester.pumpWidget(_app(connection));
    await tester.tap(find.text('Открыть права канала'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byType(DropdownButtonFormField<CommunityChannelReadLevel>),
    );
    await tester.pumpAndSettle();
    expect(find.text('Участники выбранных ролей'), findsNothing);
    await tester.tap(find.text('Администраторы').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    final set = connection.calls.singleWhere(
      (call) => call.type == 'community_channel_acl_set',
    );
    expect(set.fields['read_level'], 'admin');
    expect(set.fields.containsKey('read_role_ids'), isFalse);
    expect(
      connection.calls.where((call) => call.type == 'community_roles'),
      isEmpty,
    );
  });
}

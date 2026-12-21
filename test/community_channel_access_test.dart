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
import 'package:grchat_client/src/transport/grchat_connection.dart';

const _key = (communityId: 'community', channelId: 'text');

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Connection extends GrchatConnection {
  final calls = <({String type, Map<String, dynamic> fields})>[];
  final events = StreamController<Map<String, dynamic>>.broadcast();
  var read = 'inherit';
  var write = 'inherit';
  var canWrite = true;
  var canManage = true;

  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    calls.add((type: type, fields: fields));
    if (type == 'community_channel_acl_set') {
      read = fields['read_level'] as String;
      write = fields['write_level'] as String;
    }
    return {
      'type': 'community_channel_acl',
      'community_id': _key.communityId,
      'channel_id': _key.channelId,
      'read_level': read,
      'write_level': write,
      'can_manage': canManage,
      'can_write': canWrite,
    };
  }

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
              onPressed: () => showCommunityChannelAccess(
                context,
                communityId: _key.communityId,
                channel: Channel(
                  id: _key.channelId,
                  name: 'Беседа',
                  type: 'text',
                ),
              ),
              child: const Text('Открыть текстовые права'),
            ),
            TextButton(
              onPressed: () => showCommunityChannelAccess(
                context,
                communityId: _key.communityId,
                channel: Channel(id: 'voice', name: 'Голос', type: 'voice'),
              ),
              child: const Text('Открыть голосовые права'),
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

  testWidgets('owner saves both text ACL levels and voice never opens editor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 570);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(connection));
    await tester.tap(find.text('Открыть голосовые права'));
    await tester.pumpAndSettle();
    expect(connection.calls, isEmpty);
    await tester.tap(find.text('Открыть текстовые права'));
    await tester.pumpAndSettle();
    expect(find.text('Права доступа #Беседа'), findsOneWidget);
    await tester.tap(
      find.byType(DropdownButtonFormField<CommunityChannelReadLevel>),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Модераторы и администраторы').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byType(DropdownButtonFormField<CommunityChannelWriteLevel>),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Только администраторы').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    final request = connection.calls.singleWhere(
      (call) => call.type == 'community_channel_acl_set',
    );
    expect(request.fields['channel_id'], _key.channelId);
    expect(request.fields['community_id'], _key.communityId);
    expect(request.fields['read_level'], 'mod');
    expect(request.fields['write_level'], 'readonly');
    expect(find.text('Права доступа #Беседа'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('viewer sees readonly policy with no mutation controls', (
    tester,
  ) async {
    connection.canWrite = false;
    connection.canManage = false;
    connection.write = 'readonly';
    await tester.pumpWidget(_app(connection));
    await tester.tap(find.text('Открыть текстовые права'));
    await tester.pumpAndSettle();
    expect(find.text('Ваш доступ ограничен чтением'), findsOneWidget);
    expect(find.text('Только администраторы'), findsOneWidget);
    expect(find.text('Сохранить'), findsNothing);
    expect(connection.calls.map((call) => call.type), [
      'community_channel_acl',
    ]);
  });

  test('ACL event refetches policy and publishes changed canWrite', () async {
    final container = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        sessionProvider.overrideWith(_Account.new),
      ],
    );
    addTearDown(container.dispose);
    final provider = communityChannelAccessProvider(_key);
    final subscription = container.listen(provider, (_, _) {});
    addTearDown(subscription.close);
    final before = await container.read(provider.future);
    expect(before.canWrite, isTrue);
    connection.canWrite = false;
    connection.write = 'readonly';
    connection.events.add({
      'type': 'community_channel_acl_changed',
      'community_id': _key.communityId,
    });
    await Future<void>.delayed(Duration.zero);
    final after = await container.read(provider.future);
    expect(after.canWrite, isFalse);
    expect(after.writeLevel, CommunityChannelWriteLevel.readOnly);
    expect(connection.calls.map((call) => call.type), [
      'community_channel_acl',
      'community_channel_acl',
    ]);
  });
}

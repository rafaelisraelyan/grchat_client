import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/community_admin.dart';
import 'package:grchat_client/src/chat/community_channel_access.dart';
import 'package:grchat_client/src/chat/community_layout.dart';
import 'package:grchat_client/src/chat/community_roles.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/community_settings_dialog.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Home extends HomeState {
  _Home(this.data);

  final HomeData data;

  @override
  HomeData build() => data;

  void revokeMembership() =>
      state = state.copyWith(communities: [], clearScope: true);
}

class _Connection extends GrchatConnection {
  final calls = <({String type, Map<String, dynamic> fields})>[];
  final category = <String>['Рабочие'];

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    calls.add((type: type, fields: fields));
    switch (type) {
      case 'community_roles':
        return {
          'can_manage': true,
          'roles': [
            {
              'role_id': 'editors',
              'name': 'Редакторы',
              'member_ids': <String>[],
            },
          ],
        };
      case 'community_invites':
        return {
          'invites': [
            {
              'invite_id': 'invite',
              'status': 'expired',
              'created_at': '2026-12-09T12:00:00Z',
            },
          ],
          'has_more': false,
        };
      case 'community_audit':
        return {
          'events': [
            {
              'event_id': 'event',
              'action': 'channel_moved',
              'actor_id': 'owner',
              'target_id': 'text',
              'related_id': 'cat-0',
              'created_at': '2026-12-09T12:00:00Z',
            },
          ],
          'has_more': false,
        };
      case 'community_members':
        return {
          'members': [
            {'user_id': 'person', 'nick': 'Участник цели', 'role': 'member'},
          ],
          'has_more': false,
        };
      case 'community_category_save':
        category.add(fields['name'] as String);
        return _layout();
      case 'community_layout':
        return _layout();
      case 'community_channel_acl':
        return {
          'channel_id': 'text',
          'read_level': 'inherit',
          'write_level': 'inherit',
          'can_manage': true,
          'can_write': true,
        };
      default:
        throw StateError('Unexpected operation $type');
    }
  }

  Map<String, dynamic> _layout() => {
    'can_manage': true,
    'categories': [
      for (final (index, name) in category.indexed)
        {'category_id': 'cat-$index', 'name': name, 'position': index},
    ],
    'channels': [
      {'channel_id': 'text', 'category_id': 'cat-0', 'position': 0},
      {'channel_id': 'voice', 'category_id': 'cat-0', 'position': 1},
    ],
  };
}

Community _community({String id = 'target', String role = 'owner'}) =>
    Community(
      id: id,
      name: id == 'target' ? 'Проверяемое сообщество' : 'Другое сообщество',
      role: role,
      alias: 'hub',
      isPrivate: true,
      channels: [
        Channel(id: 'text', name: 'Текст', type: 'text', communityId: id),
        Channel(id: 'voice', name: 'Студия', type: 'voice', communityId: id),
      ],
    );

Widget _app(
  _Connection connection,
  Community community, {
  Community? active,
  bool supported = true,
  WidgetBuilder? membersBuilder,
  FutureOr<void> Function(BuildContext)? createInvite,
  FutureOr<void> Function(BuildContext, Channel)? voice,
}) {
  final scope = active == null
      ? null
      : ChannelScope(active, active.channels.first);
  return ProviderScope(
    overrides: [
      connectionProvider.overrideWithValue(connection),
      sessionProvider.overrideWith(_Account.new),
      homeStateProvider.overrideWith(
        () => _Home(HomeData(communities: [community, ?active], scope: scope)),
      ),
      communityAdminSupportedProvider.overrideWithValue(AsyncData(supported)),
      communityRolesSupportedProvider.overrideWithValue(AsyncData(supported)),
      communityLayoutSupportedProvider.overrideWithValue(AsyncData(supported)),
      communityChannelAclSupportedProvider.overrideWithValue(
        AsyncData(supported),
      ),
    ],
    child: MaterialApp(
      theme: grchatLight,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCommunitySettings(
              context,
              community: community,
              membersBuilder: membersBuilder,
              onCreateInvite: createInvite,
              onEditVoiceAccess: voice,
            ),
            child: const Text('Открыть настройки'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _open(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  late _Connection connection;
  setUp(() => connection = _Connection());
  tearDown(() => connection.dispose());

  testWidgets('general copies the real address with desktop navigation', (
    tester,
  ) async {
    final clipboard = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(_app(connection, _community(role: 'member')));
    await _open(tester, 'Открыть настройки');
    expect(find.text('Внешний вид'), findsNothing);
    expect(find.text('Уведомления'), findsNothing);
    expect(find.text('Роли'), findsNothing);
    final nav = find.byKey(
      const PageStorageKey('community-settings-navigation'),
    );
    expect(nav, findsNothing);
    expect(find.text('О сообществе'), findsOneWidget);
    expect(findActionHint('Назад к сообществу'), findsOneWidget);
    expect(find.text('Приватное сообщество'), findsOneWidget);
    expect(find.text('server/hub'), findsOneWidget);
    await tester.tap(findActionHint('Копировать адрес'));
    await tester.pumpAndSettle();
    expect(clipboard, ['server/hub']);
  });

  testWidgets(
    'roles, invitations and audit share a workspace on a narrow window',
    (tester) async {
      tester.view.physicalSize = const Size(320, 570);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(connection, _community()));
      await _open(tester, 'Открыть настройки');
      final nav = find.byKey(
        const PageStorageKey('community-settings-navigation'),
      );
      expect(
        tester.widget<SingleChildScrollView>(nav).scrollDirection,
        Axis.horizontal,
      );
      final workspace = tester.element(find.text('Настройки сообщества'));
      await _open(tester, 'Роли');
      expect(find.text('Редакторы'), findsOneWidget);
      expect(
        tester.element(find.text('Настройки сообщества')),
        same(workspace),
      );
      await _open(tester, 'Приглашения');
      expect(find.text('Истёк срок'), findsOneWidget);
      expect(
        tester.element(find.text('Настройки сообщества')),
        same(workspace),
      );
      await _open(tester, 'Журнал действий');
      expect(find.text('Канал перемещён'), findsOneWidget);
      expect(
        find.text('Я переместил #Текст в категорию «Рабочие».'),
        findsOneWidget,
      );
      expect(find.textContaining('cat-0'), findsNothing);
      expect(
        tester.element(find.text('Настройки сообщества')),
        same(workspace),
      );
      expect(
        connection.calls
            .where((call) => call.fields['community_id'] == 'target')
            .map((call) => call.type),
        containsAll([
          'community_roles',
          'community_invites',
          'community_audit',
          'community_layout',
        ]),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Настройки сообщества'), findsNothing);
      expect(find.text('Открыть настройки'), findsOneWidget);
    },
  );

  testWidgets(
    'legacy invitation entry invokes the existing creation callback',
    (tester) async {
      var delegated = 0;
      await tester.pumpWidget(
        _app(
          connection,
          _community(role: 'mod'),
          active: _community(role: 'mod'),
          supported: false,
          createInvite: (_) => delegated++,
        ),
      );
      await _open(tester, 'Открыть настройки');
      expect(find.text('Журнал действий'), findsNothing);
      expect(find.text('Приглашения'), findsNothing);
      await _open(tester, 'Создать приглашение');
      expect(delegated, 1);
    },
  );

  testWidgets('invite creation refreshes the already open list', (
    tester,
  ) async {
    var delegated = 0;
    final community = _community();
    await tester.pumpWidget(
      _app(
        connection,
        community,
        active: community,
        createInvite: (_) => delegated++,
      ),
    );
    await _open(tester, 'Открыть настройки');
    await _open(tester, 'Приглашения');
    final workspace = tester.element(find.text('Настройки сообщества'));
    await _open(tester, 'Создать приглашение');
    expect(delegated, 1);
    expect(tester.element(find.text('Настройки сообщества')), same(workspace));
    expect(connection.calls.map((call) => call.type), [
      'community_invites',
      'community_invites',
    ]);
  });

  testWidgets('revoked membership removes the invitation panel', (
    tester,
  ) async {
    final community = _community();
    await tester.pumpWidget(_app(connection, community, active: community));
    final container = ProviderScope.containerOf(
      tester.element(find.text('Открыть настройки')),
    );
    await _open(tester, 'Открыть настройки');
    await _open(tester, 'Приглашения');
    expect(
      connection.calls.where((entry) => entry.type == 'community_invites'),
      hasLength(1),
    );

    final home = container.read(homeStateProvider.notifier) as _Home;
    home.revokeMembership();
    await tester.pumpAndSettle();
    expect(find.text('Сообщество больше недоступно'), findsOneWidget);
    expect(find.text('Приглашения'), findsNothing);
    expect(find.text('Журнал действий'), findsNothing);
    expect(find.text('Создать приглашение'), findsNothing);
  });

  testWidgets('members use the active panel only for the same community', (
    tester,
  ) async {
    final current = _community();
    await tester.pumpWidget(
      _app(
        connection,
        current,
        active: _community(id: 'other'),
        membersBuilder: (_) => const Text('Чужая панель'),
      ),
    );
    await _open(tester, 'Открыть настройки');
    await _open(tester, 'Участники');
    expect(find.text('Чужая панель'), findsNothing);
    expect(find.text('Участник цели'), findsOneWidget);
    expect(connection.calls.single.fields['community_id'], 'target');

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      _app(
        connection,
        current,
        active: current,
        membersBuilder: (_) => const Text('Панель модерации'),
      ),
    );
    await _open(tester, 'Открыть настройки');
    await _open(tester, 'Участники');
    expect(find.text('Панель модерации'), findsOneWidget);
    expect(connection.calls, hasLength(1));
  });

  testWidgets(
    'channels section executes category changes and opens access controls',
    (tester) async {
      String? voiceId;
      await tester.pumpWidget(
        _app(
          connection,
          _community(),
          voice: (_, channel) => voiceId = channel.id,
        ),
      );
      await _open(tester, 'Открыть настройки');
      await _open(tester, 'Каналы');
      expect(find.text('Рабочие'), findsOneWidget);
      await tester.tap(findActionHint('Права голосового канала'));
      await tester.pumpAndSettle();
      expect(voiceId, 'voice');
      await tester.tap(findActionHint('Создать категорию'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Материалы');
      await tester.pump();
      await _open(tester, 'Сохранить');
      expect(find.text('Материалы'), findsOneWidget);
      expect(connection.calls.last.type, 'community_category_save');
      await tester.tap(findActionHint('Действия канала Текст'));
      await tester.pumpAndSettle();
      await _open(tester, 'Права доступа');
      expect(find.text('Права доступа #Текст'), findsOneWidget);
      expect(connection.calls.last.type, 'community_channel_acl');
    },
  );
}

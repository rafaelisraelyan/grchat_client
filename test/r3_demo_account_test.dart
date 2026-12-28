import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/isolated_startup.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/pending_operations.dart';
import 'package:grchat_client/src/chat/post_repository.dart';
import 'package:grchat_client/src/settings/account_panel.dart';
import 'package:grchat_client/src/settings/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo.dart' show createDemoContainer;
import '../tool/redesign_demo_data.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('normal Standard has no isolated connection or initial session', () {
    final app = ProviderContainer();
    addTearDown(app.dispose);
    expect(isolatedStartupConnection(), isNull);
    expect(app.read(connectionProvider), isNot(isA<DemoConnection>()));
    expect(app.read(sessionProvider), isNull);
    expect(
      app.read(pendingOperationsProvider),
      same(const PendingOperations.profile()),
    );
  });

  test(
    'Demo keeps operation recovery on the synthetic preferences provider',
    () async {
      final app = await createDemoContainer(DemoConnection());
      addTearDown(app.dispose);
      expect(
        app.read(pendingOperationsProvider),
        same(const PendingOperations.preferences()),
      );
      expect(
        await app.read(chatRepositoryProvider).pendingMessages(dmId: 'lena'),
        isEmpty,
      );
    },
  );

  test(
    'welcome, logout, reconnect and a new session keep account state',
    () async {
      final data = DemoConnection();
      final app = await createDemoContainer(data, welcome: true);
      addTearDown(app.dispose);
      final auth = app.read(authRepositoryProvider);
      expect(app.read(sessionProvider), isNull);
      final pong = await data.request('ping');
      expect(pong['account_v'], 1);
      expect(pong['account_profile_v'], 2);
      expect(pong['secure_dm_v'], isNull);
      await expectLater(
        auth.login(login: 'demo', password: 'wrong'),
        throwsA(isA<GrchatException>()),
      );
      final first = await auth.login(login: 'demo', password: 'atlas');
      await auth.accountRequest('account_set', {
        'display_name': 'Мира Л.',
        'avatar': 'moon',
        'allow_social': false,
        'share_activity': true,
        'show_presence': false,
      });
      await auth.logout();
      await data.dispose();
      await data.connect('127.0.0.1', 8443);
      final next = await auth.login(login: 'demo', password: 'atlas');
      expect(next.sessionId, isNot(first.sessionId));
      expect(
        (await data.request(
          'list_my_communities',
          fields: {'session_token': first.token},
        ))['code'],
        'NOT_AUTHENTICATED',
      );
      expect((await auth.accountRequest('account_get'))['avatar'], 'moon');
      final changed = data.pushes.firstWhere(
        (event) => event['type'] == 'sessions_changed',
      );
      final page = await auth.accountRequest('session_list', {'limit': 1});
      final rest = await auth.accountRequest('session_list', {
        'cursor': page['next_cursor'],
      });
      await auth.accountRequest('session_revoke', {
        'session_id': rest['sessions'].single['session_id'],
      });
      await changed;
      expect(
        (await auth.accountRequest(
          'session_list',
        ))['sessions'].single['current'],
        true,
      );
      await auth.accountRequest('session_revoke', {
        'session_id': next.sessionId,
      });
      expect(await auth.ensureSession(), isFalse);
    },
  );

  test(
    'multiple post pins follow the real repository and delete contract',
    () async {
      final data = DemoConnection();
      final app = await createDemoContainer(data);
      addTearDown(app.dispose);
      final posts = PostRepository(data, app.read(sessionProvider)!);
      expect((await posts.setPin('journal', 'post2', add: true)).pinIds, [
        'post2',
        'post1',
      ]);
      expect((await posts.setPin('journal', 'post1', add: false)).pinIds, [
        'post2',
      ]);
      await data.request('message_delete', fields: {'message_id': 'post2'});
      expect((await posts.setPin('journal', 'post1', add: true)).pinIds, [
        'post1',
      ]);
    },
  );

  test(
    'blocking affects an open 1:1, including a staged upload, but not a group',
    () async {
      final data = DemoConnection();
      final app = await createDemoContainer(data);
      addTearDown(app.dispose);
      final auth = app.read(authRepositoryProvider);
      const offer = {
        'dm_id': 'lena',
        'filename': 'test.txt',
        'size_bytes': 1,
        'mime': 'text/plain',
      };
      final id = (await data.request('file_offer', fields: offer))['file_id'];
      await data.request(
        'file_chunk',
        fields: {'file_id': id, 'data': 'QQ==', 'index': 0},
      );
      await auth.accountRequest('account_block', {
        'nick': 'Лена',
        'blocked': true,
      });
      for (final (type, fields) in <(String, Map<String, dynamic>)>[
        ('file_offer', offer),
        ('file_commit', {'file_id': id}),
        ('message_send', {'dm_id': 'lena', 'text': 'нет'}),
        ('message_forward', {'dm_id': 'sasha', 'source_message_id': 'dm1'}),
        (
          'message_react',
          {'dm_id': 'lena', 'message_id': 'dm1', 'reaction': 'heart'},
        ),
        ('message_pin', {'dm_id': 'lena', 'message_id': 'dm1', 'pinned': true}),
      ]) {
        expect(
          (await data.request(type, fields: fields))['code'],
          'NO_PERMISSION',
          reason: type,
        );
      }
      expect(
        (await data.request('history', fields: {'dm_id': 'lena'}))['messages'],
        isNotEmpty,
      );
      expect(
        (await data.request(
          'message_send',
          fields: {'dm_id': 'team', 'text': 'группа'},
        ))['type'],
        'message_sent',
      );
      await auth.accountRequest('account_block', {
        'nick': 'Лена',
        'blocked': false,
      });
      expect(
        (await data.request(
          'message_send',
          fields: {'dm_id': 'lena', 'text': 'да'},
        ))['type'],
        'message_sent',
      );
    },
  );

  test(
    'a room member sees pins without being allowed to change them',
    () async {
      final data = DemoConnection();
      addTearDown(data.dispose);
      final pins = await data.request(
        'message_pins',
        fields: {'channel_id': 'lab-chat'},
      );
      expect(pins['can_pin'], isFalse);
      expect(
        (await data.request(
          'message_pin',
          fields: {
            'channel_id': 'lab-chat',
            'message_id': 'lab1',
            'pinned': true,
          },
        ))['code'],
        'NO_PERMISSION',
      );
    },
  );

  testWidgets(
    'default Demo opens the shared settings panel and persists edits across tabs',
    (t) async {
      t.view.physicalSize = const Size(1280, 920);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final data = DemoConnection();
      final app = await createDemoContainer(data);
      addTearDown(app.dispose);
      final auth = app.read(authRepositoryProvider);
      expect(auth.session, same(app.read(sessionProvider)));
      expect(auth.session!.profileV2, isTrue);
      Finder key(String value) => find.byKey(ValueKey(value));
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        // Recompute global coordinates after moving the settings viewport.
        await t.pumpAndSettle();
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await t.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: MaterialApp(theme: grchatDark, home: const SettingsScreen()),
        ),
      );
      await t.pumpAndSettle();
      await tap(find.text('Аккаунт'));
      expect(find.byType(AccountPanel), findsOneWidget);
      expect(find.text('Мой аккаунт'), findsOneWidget);
      await t.enterText(key('profile.name'), 'Мира Т.');
      await t.pumpAndSettle();
      await tap(key('account.tab.privacy'));
      await tap(key('privacy.allow_social'));
      expect(key('privacy.forward.sample'), findsOneWidget);
      await tap(key('privacy.forward.friends'));
      await tap(key('privacy.save'));
      expect(
        (await auth.accountRequest('account_get'))['forward_visibility'],
        'friends',
      );
      expect(
        (await auth.accountRequest('account_get'))['display_name'],
        'Мира',
      );
      await tap(key('account.tab.profile'));
      await tap(key('profile.save'));
      await tap(key('account.tab.devices'));
      expect(find.text('Устройства и безопасность'), findsOneWidget);
      expect(find.text('Активные сеансы'), findsOneWidget);
      expect(find.text('Этот сеанс'), findsOneWidget);
      await tap(find.byTooltip('Завершить сеанс'));
      await tap(key('session.refresh'));
      expect(find.byTooltip('Завершить сеанс'), findsNothing);
      final profile = await auth.accountRequest('account_get');
      expect(profile['allow_social'], false);
      expect(profile['forward_visibility'], 'friends');
      expect(profile['display_name'], 'Мира Т.');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}

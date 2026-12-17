import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/settings/account_panel.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Connection extends GrchatConnection {
  final verbs = <String>[];
  final payloads = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    verbs.add(type);
    payloads.add(fields);
    return switch (type) {
      'register' when fields['captcha_answer'] == null => {
        'type': 'error',
        'code': 'CAPTCHA_REQUIRED',
        'captcha_id': 'question-1',
        'captcha_png': 'png',
      },
      'register' => {'type': 'register_ok', 'verify_required': true},
      'login' => {
        'type': 'login_ok',
        'nick': 'example',
        'user_id': '1',
        'session_token': 'synthetic',
        'session_id': '0123456789',
        'account_v': 1,
      },
      'list_my_communities' => {'type': 'error', 'code': 'NOT_AUTHENTICATED'},
      'account_get' => {
        'type': 'account_get_ok',
        'display_name': 'Длинное отображаемое имя',
        'avatar': 'sun',
        'show_presence': true,
        'allow_social': false,
        'share_activity': false,
        'blocked': ['example_friend'],
      },
      'session_list' => {
        'type': 'session_list_ok',
        'sessions': [
          {
            'session_id': '0123456789',
            'current': true,
            'created_at': '2026-01-01T10:00:00Z',
          },
          {
            'session_id': '9876543210',
            'current': false,
            'created_at': '2026-01-01T10:01:00Z',
          },
        ],
      },
      _ => {'type': '${type}_ok'},
    };
  }
}

void main() {
  for (final (label, theme) in [
    for (final t in GrchatTheme.values)
      if (t != GrchatTheme.system)
        (t.label, t == GrchatTheme.light ? grchatLight : t.darkTheme),
    (
      'custom',
      buildCustomTheme(
        CustomTheme(
          name: 'Проверка',
          base: ThemeBase.neutral,
          accent: Colors.white,
          depth: 100,
        ),
      ),
    ),
  ]) {
    testWidgets(
      'R2 account drafts and separate saves survive resize in $label',
      (t) async {
        final wire = _Connection();
        final api = AuthRepository(wire);
        await api.login(login: 'example', password: 'synthetic');
        await t.binding.setSurfaceSize(const Size(336, 660));
        addTearDown(() => t.binding.setSurfaceSize(null));
        await t.pumpWidget(
          ProviderScope(
            overrides: [authRepositoryProvider.overrideWithValue(api)],
            child: MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.5)),
                child: child!,
              ),
              home: const Scaffold(
                body: SingleChildScrollView(child: AccountPanel()),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Finder key(String name) => find.byKey(ValueKey(name));
        Future<void> tap(String name) async {
          final target = key(name);
          await t.ensureVisible(target);
          await t.pumpAndSettle();
          await t.tap(target);
          await t.pumpAndSettle();
        }

        await t.enterText(key('profile.name'), 'Локальное имя');
        await t.pumpAndSettle();
        await tap('account.tab.privacy');
        await tap('privacy.allow_social');
        await tap('privacy.save');
        expect(wire.verbs.last, 'account_set');
        expect(wire.payloads.last['allow_social'], isTrue);
        expect(wire.payloads.last['display_name'], 'Длинное отображаемое имя');
        await tap('account.tab.devices');
        await t.binding.setSurfaceSize(const Size(960, 720));
        await t.pumpAndSettle();
        expect(find.text('Этот сеанс'), findsOneWidget);
        await tap('account.tab.profile');
        expect(
          t.widget<TextField>(key('profile.name')).controller!.text,
          'Локальное имя',
        );
        await tap('profile.save');
        expect(wire.payloads.last['display_name'], 'Локальное имя');
        expect(wire.payloads.last['show_presence'], isTrue);
        expect(t.takeException(), isNull);
      },
    );
  }
  test('server challenge is attached to one operation only', () async {
    final connection = _Connection();
    final api = AuthRepository(connection);
    final ok = await api.register(
      nick: 'example',
      email: 'a@example.invalid',
      password: 'synthetic',
      displayName: 'Имя',
      prompt: (png, retry) async {
        expect(png, 'png');
        expect(retry, isFalse);
        return 'abc123';
      },
    );
    expect(ok, isTrue);
    expect(connection.verbs, ['register', 'register']);
    expect(connection.payloads.last['captcha_id'], 'question-1');
    expect(connection.payloads.last['captcha_answer'], 'abc123');
    expect(connection.payloads.last['display_name'], 'Имя');
    await api.forgot(email: 'a@example.invalid');
    expect(connection.payloads.last.keys, ['email']);
  });

  test('remote logout never silently logs the device back in', () async {
    final connection = _Connection();
    final api = AuthRepository(connection);
    await api.login(login: 'example', password: 'synthetic');
    expect(await api.ensureSession(), isFalse);
    expect(api.session, isNull);
    expect(connection.verbs, ['login', 'list_my_communities']);
  });

  for (final theme in [grchatLight, grchatDark]) {
    testWidgets('Account controls work at compact width ${theme.brightness}', (
      tester,
    ) async {
      final connection = _Connection();
      final api = AuthRepository(connection);
      await api.login(login: 'example', password: 'synthetic');
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [authRepositoryProvider.overrideWithValue(api)],
          child: MaterialApp(
            theme: theme,
            home: const Scaffold(
              body: SingleChildScrollView(child: AccountPanel()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Луна'), findsNothing);
      await tester.tap(find.text('Приватность'));
      await tester.pumpAndSettle();
      expect(find.text('example_friend'), findsOneWidget);
      await tester.tap(find.text('Профиль'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Изменить фото'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Луна'));
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('profile.save'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(connection.verbs.last, 'account_set');
      expect(connection.payloads.last['avatar'], 'moon');
      await tester.ensureVisible(find.text('Устройства и безопасность'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Устройства и безопасность'));
      await tester.pumpAndSettle();
      expect(find.text('Этот сеанс'), findsOneWidget);
      expect(find.byTooltip('Завершить сеанс'), findsOneWidget);
      final end = find.byTooltip('Завершить сеанс');
      await tester.ensureVisible(end);
      await tester.pumpAndSettle();
      await tester.tap(end);
      await tester.pumpAndSettle();
      expect(connection.verbs.sublist(connection.verbs.length - 2), [
        'session_revoke',
        'session_list',
      ]);
      expect(
        connection.payloads[connection.payloads.length - 2]['session_id'],
        '9876543210',
      );
      expect(tester.takeException(), isNull);
    });
  }
}

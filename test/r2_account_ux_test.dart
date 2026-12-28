import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/auth/auth_screen.dart';
import 'package:grchat_client/src/settings/account_panel.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AccountWire extends GrchatConnection {
  final saved = <Map<String, dynamic>>[];
  final registrations = <Map<String, dynamic>>[];
  final changes = StreamController<Map<String, dynamic>>.broadcast();
  var name = 'Имя из профиля';
  var activity = false;
  @override
  bool get isOpen => true;
  @override
  Stream<Map<String, dynamic>> get pushes => changes.stream;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    switch (type) {
      case 'register':
        registrations.add(fields);
        return {
          'type': 'register_ok',
          'verify_required': true,
          'delivery': 'queued',
        };
      case 'account_get':
        return {
          'type': 'account_get_ok',
          'display_name': name,
          'avatar': '',
          'show_presence': true,
          'allow_social': false,
          'share_activity': activity,
          'blocked': <String>[],
        };
      case 'account_set':
        saved.add(fields);
        name = fields['display_name'] as String;
        activity = fields['share_activity'] as bool;
        return {'type': 'account_set_ok'};
      case 'session_list':
        return {
          'type': 'session_list_ok',
          'sessions': [
            {
              'session_id': 'current',
              'current': true,
              'created_at': '2026-01-01T10:00:00Z',
            },
          ],
        };
      default:
        throw StateError('Unexpected operation $type');
    }
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));
Finder _field(String hint) => find.byWidgetPredicate(
  (w) =>
      w is TextField &&
      (w.decoration?.hintText == hint || w.decoration?.labelText == hint),
);
Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<_AccountWire> _start(
  WidgetTester t,
  ThemeData theme,
  ThemeMode mode, {
  bool login = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  t.binding.platformDispatcher.platformBrightnessTestValue = Brightness.light;
  addTearDown(t.binding.platformDispatcher.clearPlatformBrightnessTestValue);
  await t.binding.setSurfaceSize(const Size(1120, 760));
  addTearDown(() => t.binding.setSurfaceSize(null));
  final wire = _AccountWire();
  addTearDown(wire.changes.close);
  final api = AuthRepository(wire);
  if (!login) {
    api.session = Session(
      userId: 'user',
      nick: 'Test_Profile_12345678901',
      token: 'fixture',
      sessionId: 'current',
      profileV2: true,
    );
  }
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(api),
        connectionProvider.overrideWithValue(wire),
      ],
      child: MaterialApp(
        theme: theme,
        darkTheme: grchatDark,
        themeMode: mode,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: TextScaler.linear(1.5),
          ),
          child: child!,
        ),
        home: login
            ? const AuthScreen()
            : const Scaffold(
                body: SingleChildScrollView(child: AccountPanel()),
              ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return wire;
}

void main() {
  for (final (label, theme, mode) in [
    for (final preset in GrchatTheme.values)
      if (preset != GrchatTheme.system)
        (
          preset.label,
          preset == GrchatTheme.light ? grchatLight : preset.darkTheme,
          ThemeMode.light,
        ),
    ('System→Light', grchatLight, ThemeMode.system),
    (
      'Custom',
      buildCustomTheme(
        CustomTheme(
          name: 'Проверка',
          base: ThemeBase.neutral,
          accent: Colors.white,
          depth: 100,
        ),
      ),
      ThemeMode.light,
    ),
  ]) {
    testWidgets(
      'R2 $label 150% · avatar Escape, Tab, separate drafts, remote update and resize',
      (t) async {
        final wire = await _start(t, theme, mode);
        expect(find.byTooltip('Луна'), findsNothing);
        final name = _key('profile.name');
        await t.enterText(
          name,
          'Проверка очень длинного имени в компактном окне',
        );
        await t.pumpAndSettle();
        await _tap(t, _key('account.avatar.edit'));
        expect(find.byTooltip('Луна'), findsOneWidget);
        expect(find.text('Загрузить фото'), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<AlertDialog>(),
          isNotNull,
        );
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(wire.saved, isEmpty);
        await t.binding.setSurfaceSize(const Size(344, 660));
        await t.pumpAndSettle();
        await _tap(t, _key('account.tab.privacy'));
        await _tap(t, _key('privacy.share_activity'));
        await _tap(t, _key('account.tab.devices'));
        wire.name = 'Обновлено на другом устройстве';
        wire.changes.add({'type': 'account_changed'});
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));
        await t.pumpAndSettle();
        await t.binding.setSurfaceSize(const Size(960, 720));
        await t.pumpAndSettle();
        await _tap(t, _key('account.tab.privacy'));
        await _tap(t, _key('privacy.save'));
        expect(
          wire.saved.single['display_name'],
          'Обновлено на другом устройстве',
        );
        expect(wire.saved.single['share_activity'], isTrue);
        await _tap(t, _key('account.tab.profile'));
        expect(
          t.widget<TextField>(name).controller!.text,
          'Проверка очень длинного имени в компактном окне',
        );
        await _tap(t, _key('profile.save'));
        expect(
          wire.saved.last['display_name'],
          'Проверка очень длинного имени в компактном окне',
        );
        expect(wire.saved.last['share_activity'], isTrue);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
    testWidgets(
      'R2 $label 150% · registration, real Tab traversal and queued confirmation',
      (t) async {
        final wire = await _start(t, theme, mode, login: true);
        await _tap(t, find.text('Нет аккаунта? Зарегистрироваться'));
        expect(_field('Сервер'), findsNothing);
        expect(_field('Порт'), findsNothing);
        await t.enterText(_field('ник'), 'Example_R2');
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
        final display = _field('имя (необязательно)');
        final editable = find.descendant(
          of: display,
          matching: find.byType(EditableText),
        );
        expect(t.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
        await t.enterText(display, 'Пример регистрации');
        await t.binding.setSurfaceSize(const Size(344, 740));
        await t.pumpAndSettle();
        await t.enterText(_field('почта'), 'profile@example.invalid');
        await t.enterText(_field('пароль (мин. 8)'), 'fixture-only');
        await _tap(t, _key('registration.submit'));
        expect(wire.registrations.single['nick'], 'Example_R2');
        expect(wire.registrations.single['display_name'], 'Пример регистрации');
        expect(_field('Код подтверждения'), findsOneWidget);
        expect(find.textContaining('Срок действия кода'), findsOneWidget);
        final countdown = find.textContaining('Повторная отправка через');
        await t.scrollUntilVisible(
          countdown,
          140,
          scrollable: find
              .descendant(
                of: find.byKey(AuthScreen.formKey),
                matching: find.byType(Scrollable),
              )
              .first,
          maxScrolls: 8,
        );
        await t.pumpAndSettle();
        expect(countdown.hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

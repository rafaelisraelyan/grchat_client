import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_screen.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Connection extends GrchatConnection {
  final requests = <({String type, Map<String, dynamic> fields})>[];
  FutureOr<Map<String, dynamic>> Function(String)? reply;

  @override
  bool get isOpen => true;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add((type: type, fields: Map.of(fields)));
    return await (reply?.call(type) ?? {'type': 'ok'});
  }
}

Future<_Connection> _pumpAuth(
  WidgetTester tester, {
  ThemeData? theme,
  ThemeMode? mode,
  double textScale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.binding.setSurfaceSize(const Size(600, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final connection = _Connection();
  addTearDown(connection.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [connectionProvider.overrideWithValue(connection)],
      child: MaterialApp(
        theme: theme ?? grchatLight,
        darkTheme: grchatDark,
        themeMode: mode,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: const AuthScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return connection;
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      (widget.decoration?.labelText == label ||
          widget.decoration?.hintText == label),
);

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'R2 login keeps the development endpoint behind explicit settings',
    (t) async {
      final connection = await _pumpAuth(t);
      expect(_field('Сервер'), findsNothing);
      expect(_field('Порт'), findsNothing);
      await t.enterText(_field('пароль'), 'test-only');
      final toggle = find.byKey(const ValueKey('auth.connection'));
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(_field('Сервер'), findsOneWidget);
      await t.enterText(_field('Порт'), '90000');
      expect(t.widget<TextField>(_field('пароль')).controller!.text, isEmpty);
      await _tap(t, 'Войти');
      expect(connection.requests, isEmpty);
      expect(find.textContaining('проверь адрес'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('AUTH-01 forgot starts at code request without sign-in secret', (
    tester,
  ) async {
    final connection = await _pumpAuth(tester);
    await tester.enterText(_field('ник или почта'), 'demo@example.invalid');
    await tester.enterText(_field('пароль'), 'existing-pass');
    await _tap(tester, 'Забыл пароль');

    expect(_field('новый пароль'), findsNothing);
    expect(
      tester.widget<TextField>(_field('почта')).controller!.text,
      'demo@example.invalid',
    );
    expect(connection.requests, isEmpty);
    await _tap(tester, 'Получить код');
    expect(connection.requests.single.type, 'password_forgot');
    expect(connection.requests.single.fields, {
      'email': 'demo@example.invalid',
    });
    final replacement = tester.widget<TextField>(_field('новый пароль'));
    expect(replacement.controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'AUTH-01 direct code, cancel and retry preserve only the inputs for the current form',
    (tester) async {
      final connection = await _pumpAuth(tester);
      connection.reply = (type) => connection.requests.length == 1
          ? {'type': 'error', 'code': 'BAD_CODE'}
          : {'type': 'ok'};
      await tester.enterText(_field('ник или почта'), 'demo-nick');
      await tester.enterText(_field('пароль'), 'existing-pass');
      await _tap(tester, 'Забыл пароль');
      expect(
        tester.widget<TextField>(_field('почта')).controller!.text,
        isEmpty,
      );
      await _tap(tester, 'Назад ко входу');
      expect(
        tester.widget<TextField>(_field('ник или почта')).controller!.text,
        'demo-nick',
      );
      expect(
        tester.widget<TextField>(_field('пароль')).controller!.text,
        isEmpty,
      );
      expect(connection.requests, isEmpty);

      await _tap(tester, 'Забыл пароль');
      await tester.enterText(_field('почта'), 'other@example.invalid');
      await _tap(tester, 'У меня уже есть код');
      expect(connection.requests, isEmpty);
      expect(
        tester.widget<TextField>(_field('почта')).controller!.text,
        'other@example.invalid',
      );
      await tester.enterText(_field('Код восстановления'), '012345');
      await tester.enterText(_field('новый пароль'), 'replacement-pass');
      await _tap(tester, 'Сбросить пароль');
      expect(connection.requests.single.type, 'password_reset');
      expect(connection.requests.single.fields, {
        'email': 'other@example.invalid',
        'code': '012345',
        'new_password': 'replacement-pass',
      });
      expect(find.text('Неверный код'), findsOneWidget);
      expect(
        tester.widget<TextField>(_field('новый пароль')).controller!.text,
        'replacement-pass',
      );
      await tester.enterText(_field('Код восстановления'), '012346');
      await _tap(tester, 'Сбросить пароль');
      expect(connection.requests.map((request) => request.type), [
        'password_reset',
        'password_reset',
      ]);
      expect(connection.requests.last.fields['code'], '012346');
      expect(find.text('С возвращением'), findsOneWidget);
      expect(
        tester.widget<TextField>(_field('пароль')).controller!.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'AUTH-01 failed requests leave retry available and successful resend clears the expired code',
    (tester) async {
      final connection = await _pumpAuth(tester);
      final pending = Completer<Map<String, dynamic>>();
      connection.reply = (_) =>
          connection.requests.length == 1 ? pending.future : {'type': 'ok'};
      await _tap(tester, 'Забыл пароль');
      await tester.enterText(_field('почта'), 'demo@example.invalid');
      await tester.tap(find.text('Получить код'));
      await tester.tap(find.text('Получить код'));
      await tester.pumpAndSettle();
      expect(connection.requests, hasLength(1));
      pending.complete({'type': 'error', 'code': 'BAD_EMAIL'});
      await tester.pumpAndSettle();
      expect(find.text('Проверь почту'), findsOneWidget);
      expect(find.text('Восстановление пароля'), findsOneWidget);
      await _tap(tester, 'Получить код');

      final code = _field('Код восстановления');
      await tester.enterText(code, '112233');
      await tester.enterText(_field('новый пароль'), 'replacement-pass');
      expect(find.text('Отправить код ещё раз'), findsNothing);
      await tester.pump(const Duration(seconds: 61));
      await _tap(tester, 'Отправить код ещё раз');
      expect(connection.requests.map((request) => request.type), [
        'password_forgot',
        'password_forgot',
        'password_forgot',
      ]);
      expect(tester.widget<TextField>(code).controller!.text, isEmpty);
      expect(
        tester.widget<TextField>(_field('новый пароль')).controller!.text,
        'replacement-pass',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('A11Y-01 filling or correcting a code never submits it', (
    tester,
  ) async {
    final connection = await _pumpAuth(tester);
    final semantics = tester.ensureSemantics();
    await _tap(tester, 'Есть код из письма');
    await tester.enterText(_field('почта'), 'demo@example.invalid');
    final code = _field('Код подтверждения');
    expect(code, findsOneWidget);
    expect(find.bySemanticsLabel('Код подтверждения'), findsOneWidget);
    semantics.dispose();
    final editor = find.descendant(
      of: code,
      matching: find.byType(EditableText),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.widget<EditableText>(editor).focusNode.hasFocus, isFalse);

    await tester.enterText(code, '12 34-56');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(code).controller!.text, '123456');
    await tester.enterText(code, '12345');
    await _tap(tester, 'Подтвердить');
    expect(find.text('Введи шесть цифр из письма.'), findsOneWidget);
    await tester.enterText(code, '123406');
    await tester.pumpAndSettle();
    expect(connection.requests, isEmpty);
    await _tap(tester, 'Подтвердить');
    expect(connection.requests.single.type, 'verify_email');
    expect(connection.requests.single.fields, {
      'email': 'demo@example.invalid',
      'code': '123406',
    });
  });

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
      'custom bright accent',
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
      'VIS-03 verification help and countdown are readable in $label',
      (tester) async {
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(
          tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
        );
        final connection = await _pumpAuth(
          tester,
          theme: theme,
          mode: mode,
          textScale: 1.5,
        );
        await _tap(tester, 'Есть код из письма');
        await tester.enterText(_field('почта'), 'demo@example.invalid');
        await _tap(tester, 'Отправить код ещё раз');
        expect(connection.requests.single.type, 'resend_code');

        final colors = theme.extension<GrchatColors>()!;
        for (final copy in ['Срок действия', 'Повторная отправка через']) {
          final label = tester.widget<Text>(find.textContaining(copy));
          expect(label.style!.color, colors.textMuted);
          final foreground = label.style!.color!.computeLuminance();
          final background = colors.bgApp.computeLuminance();
          final ratio =
              (math.max(foreground, background) + .05) /
              (math.min(foreground, background) + .05);
          expect(ratio, greaterThanOrEqualTo(4.5));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

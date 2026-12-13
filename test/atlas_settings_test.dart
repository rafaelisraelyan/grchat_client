import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/settings/settings_screen.dart';
import 'package:grchat_client/src/settings/theme_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'find_action_hint.dart';

Finder _section(String name) => find.byKey(ValueKey('settings-nav-$name'));

Future<void> _settings(
  WidgetTester tester, {
  required double width,
  required double height,
  double textScale = 1,
  Widget home = const SettingsScreen(),
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: grchatDark,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, String section) async {
  final link = _section(section);
  await tester.ensureVisible(link);
  await tester.tap(link);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('SET-01 wide settings keep diagnostics out of device controls', (
    tester,
  ) async {
    await _settings(tester, width: 1280, height: 720);
    expect(find.byType(ThemePicker), findsOneWidget);
    expect(_section('audioVideo'), findsOneWidget);
    await _open(tester, 'audioVideo');

    expect(find.text('Камера'), findsOneWidget);
    expect(find.text('Микрофон'), findsOneWidget);
    expect(find.text('Обрыв 2 с'), findsNothing);
    expect(find.text('Лог трея и тостов'), findsNothing);

    if (kDebugMode) {
      await _open(tester, 'diagnostics');
      expect(find.text('Обрыв 2 с'), findsOneWidget);
      expect(find.text('Камера'), findsNothing);
    }

    await _open(tester, 'appearance');
    expect(find.byType(ThemePicker), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-editor-open')), findsOneWidget);
  });

  testWidgets('SET-01 compact Escape restores section and launch focus', (
    tester,
  ) async {
    final origin = FocusNode();
    addTearDown(origin.dispose);
    await _settings(
      tester,
      width: 560,
      height: 640,
      textScale: 1.5,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            focusNode: origin,
            autofocus: true,
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(builder: (_) => const SettingsScreen()),
            ),
            child: const Text('Открыть настройки'),
          ),
        ),
      ),
    );
    expect(origin.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(ThemePicker), findsNothing);
    await _open(tester, 'appearance');
    expect(find.byType(ThemePicker), findsOneWidget);
    expect(_section('appearance'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_section('appearance'), findsOneWidget);
    expect(
      tester.widget<ListTile>(_section('appearance')).focusNode!.hasFocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(origin.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SET-01 keeps selected device controls mounted through resize', (
    tester,
  ) async {
    await _settings(tester, width: 900, height: 700, textScale: 1.5);
    await _open(tester, 'audioVideo');
    final camera = tester.element(find.text('Камера'));

    for (final (width, height) in [
      (680.0, 410.0),
      (1024.0, 680.0),
      (560.0, 560.0),
    ]) {
      tester.view.physicalSize = Size(width, height);
      await tester.pumpAndSettle();
      expect(tester.element(find.text('Камера')), same(camera));
      expect(find.text('Микрофон'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    await tester.tap(findActionHint('Назад к разделам'));
    await tester.pumpAndSettle();
    expect(_section('audioVideo'), findsOneWidget);
  });

  testWidgets('SET-01 camera warning can start at compact device settings', (
    tester,
  ) async {
    await _settings(
      tester,
      width: 560,
      height: 600,
      home: const SettingsScreen.audioVideo(),
    );
    expect(find.text('Камера'), findsOneWidget);
    expect(find.byType(ThemePicker), findsNothing);
    expect(_section('audioVideo'), findsNothing);
    await tester.tap(findActionHint('Назад к разделам'));
    await tester.pumpAndSettle();
    expect(_section('audioVideo').hitTestable(), findsOneWidget);
  });
}

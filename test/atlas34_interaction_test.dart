import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/chat/workspace_folders.dart';
import 'package:grchat_client/src/settings/settings_screen.dart';
import 'package:grchat_client/src/app/appearance.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';

class _FakeSession extends SessionState {
  @override
  Session? build() => Session(userId: 'u1', nick: 'Rafael', token: 't');
}

class _FakeHome extends HomeState {
  @override
  HomeData build() {
    final thread = DmThread(
      id: 'd1',
      isGroup: false,
      members: [
        DmMember(userId: 'u1', nick: 'Rafael'),
        DmMember(userId: 'u2', nick: 'Second'),
      ],
    );
    return HomeData(
      communities: const [],
      dms: [thread],
      scope: DmScope(thread, 'u1'),
      messages: [
        Message(
          id: 'm1',
          dmId: 'd1',
          authorId: 'u1',
          authorNick: 'Rafael',
          text: 'Моё сообщение\nНовая строка',
          createdAt: '2026-09-02T12:41:00Z',
        ),
      ],
      members: const [],
      loading: false,
    );
  }
}

Future<ProviderContainer> mount(WidgetTester t, Widget body) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    overrides: [
      sessionProvider.overrideWith(_FakeSession.new),
      homeStateProvider.overrideWith(_FakeHome.new),
      appearancePreferencesProvider.overrideWithValue(prefs),
    ],
  );
  addTearDown(c.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(theme: grchatDark, home: body),
    ),
  );
  await t.pumpAndSettle();
  return c;
}

void main() {
  testWidgets('inline folder cancel, save, reopen, resize and Escape', (
    t,
  ) async {
    final c = await mount(t, const SettingsScreen.folders());
    Finder key(String k) => find.byKey(ValueKey(k));
    Future<void> tap(Finder f) async {
      await t.pumpAndSettle();
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(key('folders.new'));
    expect(find.byType(Dialog), findsNothing);
    await t.enterText(key('folder.name'), 'Первая');
    await tap(find.text('Отмена'));
    expect(c.read(workspaceFoldersProvider).items, isEmpty);
    await tap(key('folders.new'));
    await t.enterText(key('folder.name'), 'Вторая');
    await tap(key('folder.save'));
    final folder = c.read(workspaceFoldersProvider).items.single;
    await tap(find.text('Вторая'));
    await t.enterText(key('folder.name'), 'Третья');
    await t.binding.setSurfaceSize(const Size(560, 600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpAndSettle();
    expect(find.text('Третья'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(c.read(workspaceFoldersProvider).items.single, folder);
    expect(key('folders.new'), findsOneWidget);
  });
  testWidgets('mouse selection Ctrl+C and full multi-line context copy', (
    t,
  ) async {
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      if (call.method == 'Clipboard.getData') return {'text': copied};
      if (call.method == 'Clipboard.hasStrings') {
        return {'value': copied != null};
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await mount(
      t,
      Consumer(
        builder: (_, ref, _) => Scaffold(
          body: MessageList(
            messages: ref.watch(homeStateProvider).messages,
            myId: 'u1',
          ),
        ),
      ),
    );
    final line = find.byType(SelectableText);
    final start = t.getTopLeft(line) + const Offset(1, 8);
    final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: start);
    await mouse.down(start);
    await mouse.moveBy(const Offset(57, 0));
    await mouse.up();
    await t.pumpAndSettle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    expect(copied, isNotEmpty);
    expect(copied, startsWith('Мо'));
    expect(copied, isNot(contains('строка')));
    await t.tapAt(start, buttons: 2);
    await t.pumpAndSettle();
    await t.tap(find.text('Копировать текст'));
    await t.pumpAndSettle();
    expect(copied, 'Моё сообщение\nНовая строка');
    await mouse.removePointer();
  });
}

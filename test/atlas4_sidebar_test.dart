import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/adaptive_workspace.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/home_screen.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/sidebar_preferences.dart';
import 'package:grchat_client/src/chat/widgets/atlas_navigation_item.dart';
import 'package:grchat_client/src/chat/widgets/atlas_unread_badge.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/community_rail.dart';
import 'package:grchat_client/src/chat/widgets/context_sidebar.dart';
import 'package:grchat_client/src/chat/widgets/sidebar_avatar.dart';
import 'package:grchat_client/src/chat/widgets/sidebar_resize_handle.dart';
import 'package:grchat_client/src/chat/widgets/unread_navigator.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'find_action_hint.dart';

Session _user(String id) => Session(userId: id, nick: id, token: 'fixture');

class _Session extends SessionState {
  @override
  Session? build() => _user('owner');
}

class _Inbox extends HomeState {
  static DmThread dm(String name) => DmThread(
    id: name,
    isGroup: false,
    members: [DmMember(userId: name, nick: name)],
  );

  @override
  HomeData build() => HomeData(
    dms: [dm('Анна'), dm('Борис')],
    scope: DmScope(dm('Анна'), 'owner'),
    unread: const {'d:Борис': 178},
    loading: false,
    hasMore: false,
  );

  @override
  Future<void> init() async {}

  int selections = 0;
  @override
  Future<void> selectDm(DmThread thread) async {
    selections++;
    state = state.copyWith(scope: DmScope(thread, 'owner'));
  }
}

Future<_Inbox> _mount(WidgetTester t, double width, {double scale = 1}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 600);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final connection = GrchatConnection();
  addTearDown(connection.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        sessionProvider.overrideWith(_Session.new),
        homeStateProvider.overrideWith(_Inbox.new),
        discoveryCapabilitiesProvider.overrideWith(
          (_) async => (social: false, search: false),
        ),
      ],
      child: MaterialApp(theme: grchatDark, home: const HomeScreen()),
    ),
  );
  await t.pumpAndSettle();
  return ProviderScope.containerOf(t.element(find.byType(HomeScreen)))
          .read(homeStateProvider.notifier)
      as _Inbox;
}

Finder _group(String name) => find.byKey(ValueKey('atlas.section.$name'));
Finder _row(String name) => find.byKey(ValueKey('dm.row.$name'));
final _field = find
    .descendant(of: find.byType(ChatView), matching: find.byType(TextField))
    .first;
final _handle = find.byType(SidebarResizeHandle);

void main() {
  testWidgets('a menu opened over a different chat cannot trigger an action', (
    t,
  ) async {
    final inbox = await _mount(t, 400);
    final more = find.byKey(const ValueKey('chat.more'));
    await t.tap(more);
    await t.pumpAndSettle();
    expect(find.text('Поиск'), findsOneWidget);
    await inbox.selectDm(_Inbox.dm('Борис'));
    await t.pumpAndSettle();
    await t.tap(find.text('Поиск'));
    await t.pumpAndSettle();
    expect(find.text('Поиск и переход'), findsNothing);
    expect(more.hitTestable(), findsOneWidget);
    await t.tap(more);
    await t.pumpAndSettle();
    await t.tap(find.text('Поиск'));
    await t.pumpAndSettle();
    expect(find.text('Поиск и переход'), findsOneWidget);
  });

  testWidgets('a narrow conversation has one header, calls and a menu', (
    t,
  ) async {
    await _mount(t, 400);
    final back = find.byKey(const ValueKey('chat.back'));
    final more = find.byKey(const ValueKey('chat.more'));
    final header = find.byKey(const ValueKey('chat.header'));
    for (final (width, scale) in [(400.0, 1.0), (320.0, 2.0), (680.0, 1.0)]) {
      t.view.physicalSize = Size(width, 600);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      await t.pumpAndSettle();
      expect(find.text('GRChat'), findsNothing);
      expect(t.getTopLeft(header).dy, lessThan(2));
      if (scale == 1) expect(t.getSize(header).height, lessThanOrEqualTo(64));
      for (final target in [
        back,
        more,
        findActionHint('Профиль'),
        findActionHint('Позвонить'),
        findActionHint('Видеозвонок'),
      ]) {
        expect(target.hitTestable(), findsOneWidget);
        expect(t.getSize(target).shortestSide, greaterThanOrEqualTo(44));
      }
      await t.tap(more);
      await t.pumpAndSettle();
      expect(find.text('Начать общение'), findsOneWidget);
      expect(find.text('Настройки приложения'), findsOneWidget);
      if (width < 500) {
        expect(find.text('Поиск'), findsOneWidget);
        await t.tap(find.text('Поиск'));
      } else {
        expect(find.text('Поиск'), findsNothing);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        await t.tap(findActionHint('Поиск'));
      }
      await t.pumpAndSettle();
      expect(find.text('Поиск и переход'), findsOneWidget);
      expect(header, findsNothing);
      await t.tap(findActionHint('Назад к переписке'));
      await t.pumpAndSettle();
      expect(header, findsOneWidget);
      expect(t.takeException(), isNull);
    }
  });

  testWidgets(
    'editor, focus, selection and composing text survive a narrow window',
    (t) async {
      await _mount(t, 1440);
      await t.enterText(_field, 'Встретимся у причала');
      final element = t.element(_field);
      final edit = t.widget<TextField>(_field);
      final controller = edit.controller!;
      const select = TextSelection(baseOffset: 2, extentOffset: 7);
      const composing = TextRange(start: 1, end: 9);
      controller.value = controller.value.copyWith(
        selection: select,
        composing: composing,
      );
      final value = controller.value;
      for (final (width, scale) in [
        (400.0, 1.0),
        (400.0, 2.0),
        (320.0, 2.0),
        (680.0, 1.0),
        (1440.0, 1.0),
      ]) {
        t.view.physicalSize = Size(width, 600);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        await t.pumpAndSettle();
        expect(t.element(_field), same(element));
        expect(t.widget<TextField>(_field).controller, same(controller));
        expect(edit.focusNode!.hasFocus, isTrue);
        expect(controller.value, value);
        if (scale == 2) {
          expect(t.getSize(_field).width, greaterThan(width - 80));
          final attach = findActionHint('Прикрепить файл');
          expect(
            t.getTopLeft(attach).dy,
            greaterThanOrEqualTo(t.getBottomLeft(_field).dy),
          );
          expect(attach.hitTestable(), findsOneWidget);
          expect(findActionHint('Отправить').hitTestable(), findsOneWidget);
        }
        expect(t.takeException(), isNull);
      }
    },
  );

  test(
    'unread labels cap only the visible count and never repeat the plus',
    () {
      for (final (count, label, partial) in [
        (1, '1', '1+'),
        (99, '99', '99+'),
        (100, '100', '100+'),
        (303, '303', '303+'),
        (998, '998', '998+'),
        (999, '999', '999+'),
        (1000, '999+', '999+'),
        (931380, '999+', '999+'),
      ]) {
        expect(AtlasUnreadBadge.label(count), label);
        expect(AtlasUnreadBadge.label(count, partial: true), partial);
      }
    },
  );

  testWidgets('a list row reads the exact number beyond its visual limit', (
    t,
  ) async {
    for (final count in [999, 1000, 931380]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListTile(
              title: const Text('Комната'),
              trailing: AtlasUnreadBadge.trailing(count),
              onTap: () {},
            ),
          ),
        ),
      );
      expect(find.text(count > 999 ? '999+' : '$count'), findsOneWidget);
      final label = t.getSemantics(find.byType(ListTile)).label;
      expect(label, contains('Непрочитанных $count'));
      expect(label, isNot(contains('999+')));
    }
  });

  testWidgets('a full chat row and the history navigator share the 999 limit', (
    t,
  ) async {
    for (final count in [0, 103, 999, 1000, 931380]) {
      await t.pumpWidget(
        ProviderScope(
          overrides: [homeStateProvider.overrideWith(_Inbox.new)],
          child: MaterialApp(
            theme: grchatDark,
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: Column(
                  children: [
                    SizedBox(
                      width: 220,
                      child: DmRow(
                        thread: _Inbox.dm('Борис'),
                        myId: 'owner',
                        selected: false,
                        unread: count,
                        onTap: () {},
                      ),
                    ),
                    UnreadNavigator(
                      count: count,
                      firstUnread: true,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      if (count == 0) {
        expect(find.text('0'), findsNothing);
      } else {
        expect(find.text(count > 999 ? '999+' : '$count'), findsNWidgets(2));
        final announcement = t.getSemantics(find.byType(UnreadNavigator)).label;
        expect(announcement, contains('$count'));
      }
      expect(t.takeException(), isNull);
    }
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('one narrow social header and one way back at $scale', (
      t,
    ) async {
      final inbox = await _mount(t, 400, scale: scale);
      await t.enterText(_field, 'Маршрут к причалу');
      final editor = t.widget<TextField>(_field).controller!;
      Future<void> open() async {
        await t.tap(findActionHint('Открыть навигацию'));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('Ваше пространство'));
        await t.pumpAndSettle();
        final header = find.byKey(const ValueKey('social.header'));
        expect(header, findsOneWidget);
        expect(t.getTopLeft(header).dy, lessThan(12));
        expect(t.getSize(header).height, lessThanOrEqualTo(96));
        final back = find.byKey(const ValueKey('social.back'));
        expect(back.hitTestable(), findsOneWidget);
        expect(t.getSize(back).shortestSide, greaterThanOrEqualTo(44));
        expect(findActionHint('Открыть навигацию'), findsNothing);
        expect(find.text('GRChat'), findsNothing);
        expect(find.byTooltip('Настройки приложения'), findsNothing);
        expect(
          find.byKey(const ValueKey('social.more')).hitTestable(),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      }

      await open();
      final more = find.byKey(const ValueKey('social.more'));
      await t.tap(more);
      await t.pumpAndSettle();
      expect(find.text('Начать общение'), findsOneWidget);
      expect(find.text('Настройки приложения'), findsOneWidget);
      expect(find.text('Войти по приглашению'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      if (find.byTooltip('Поиск').evaluate().isNotEmpty) {
        await t.tap(find.byTooltip('Поиск'));
      } else {
        await t.tap(more);
        await t.pumpAndSettle();
        await t.tap(find.text('Поиск'));
      }
      await t.pumpAndSettle();
      expect(find.text('Поиск и переход'), findsOneWidget);
      expect(find.text('GRChat'), findsNothing);
      expect(find.byKey(const ValueKey('social.header')), findsNothing);
      await t.tap(findActionHint('Вернуться в пространство'));
      await t.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'Workspace shortcuts',
      );
      await t.tap(find.byKey(const ValueKey('social.back')));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_field).controller, same(editor));
      await open();
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_field).controller, same(editor));
      await open();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_field).controller, same(editor));
      expect(editor.text, 'Маршрут к причалу');
      expect(inbox.selections, 0);
      expect(t.takeException(), isNull);
    });
  }

  test('atlas4 separate list and room widths leave a readable pane', () {
    AdaptiveWorkspaceLayout at(
      double width, {
      bool rooms = false,
      double scale = 1,
      bool hide = true,
    }) => AdaptiveWorkspaceLayout.resolve(
      width: width,
      textScale: scale,
      publication: false,
      detailsRequested: false,
      rooms: rooms,
      preference: (width: 480.0, compact: hide),
    );
    expect(at(900).avatarsOnly, isFalse);
    expect(at(900).sidebar, 320);
    expect(at(1440).sidebar, SidebarGeometry.collapsed);
    expect(at(1440, rooms: true).sidebar, 480);
    expect(at(1440).avatarsOnly, isTrue);
    for (final width in [768.0, 900.0, 1024.0, 1211.0, 1440.0, 1920.0]) {
      for (final scale in [1.0, 1.25, 1.5, 2.0]) {
        final l = at(width, scale: scale, hide: false);
        expect(
          width - l.sidebar - l.railExtent - 2 * (l.inset + l.gap),
          greaterThanOrEqualTo(l.readingMinimum),
        );
        if (l.hasSidebar) {
          expect(l.sidebar, greaterThanOrEqualTo(SidebarGeometry.minimum));
        }
      }
    }
  });
  test('atlas4 hysteresis does not flicker or fold a room tree', () {
    const pref = (width: 316.0, compact: false);
    SidebarSize drag(SidebarSize p, double w, {bool rooms = false}) =>
        SidebarGeometry.drag(p, w, budget: 330, rooms: rooms);
    final compact = drag(pref, 176);
    expect(compact, (width: 316.0, compact: true));
    expect(drag(compact, 214), compact);
    expect(drag(compact, 225).compact, isFalse);
    expect(drag(pref, 203).compact, isFalse);
    expect(drag(pref, 80, rooms: true), (width: 240.0, compact: false));
    expect(drag(pref, double.nan), pref);
    expect(drag(pref, 800).width, 330.0);
  });
  test(
    'atlas4 saved width and collapse survive restart and account changes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await SharedPreferences.getInstance();
      ProviderContainer open(String name) {
        final c = ProviderContainer(
          overrides: [appearancePreferencesProvider.overrideWithValue(storage)],
        );
        c.read(sessionProvider.notifier).set(_user(name));
        addTearDown(c.dispose);
        return c;
      }

      const saved = (width: 404.0, compact: true);
      final a = open('a');
      final writer = a.read(sidebarPreferencesProvider.notifier);
      writer.save((width: 280.0, compact: false));
      await writer.save(saved);
      expect(open('a').read(sidebarPreferencesProvider), saved);
      expect(
        open('b').read(sidebarPreferencesProvider),
        SidebarGeometry.defaults,
      );
      a.read(sessionProvider.notifier).set(_user('b'));
      expect(a.read(sidebarPreferencesProvider), SidebarGeometry.defaults);
      a.read(sessionProvider.notifier).set(_user('a'));
      expect(a.read(sidebarPreferencesProvider), saved);
      final key = storage.getKeys().singleWhere(
        (k) => k.startsWith('workspace.sidebar.'),
      );
      await storage.setString(key, '{"width":1e999,"compact":"true"}');
      expect(
        open('a').read(sidebarPreferencesProvider),
        SidebarGeometry.defaults,
      );
      await storage.setString(key, '[');
      expect(
        open('a').read(sidebarPreferencesProvider),
        SidebarGeometry.defaults,
      );
    },
  );
  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets(
      'collapsed badges follow the avatar and share its tap at $scale',
      (t) async {
        final avatarKey = const ValueKey('fixture.avatar');
        var hits = 0;
        for (final theme in [grchatDark, grchatLight]) {
          Rect? first;
          for (final n in [
            0,
            1,
            9,
            12,
            99,
            303,
            998,
            999,
            1000,
            7939,
            931380,
            0,
          ]) {
            await t.pumpWidget(
              MaterialApp(
                theme: theme,
                home: Material(
                  child: MediaQuery(
                    data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                    child: Center(
                      child: SizedBox(
                        width: SidebarGeometry.collapsed - 12,
                        child: SidebarAvatar(
                          name: 'Чат',
                          avatar: SizedBox.square(
                            key: avatarKey,
                            dimension: 44,
                          ),
                          selected: n.isOdd,
                          unread: n,
                          muted: n.isEven,
                          onTap: () => hits++,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await t.pumpAndSettle();
            final tile = find.byType(SidebarAvatar);
            final row = t.getRect(tile);
            final face = t.getRect(find.byKey(avatarKey));
            expect(face, first ??= face);
            final badge = find.byType(AtlasUnreadBadge);
            expect(find.text('Чат'), findsNothing);
            expect(t.getSemantics(tile).label, 'Чат');
            if (n == 0) {
              expect(badge, findsNothing);
              expect(t.getSemantics(tile).value, isEmpty);
            } else {
              expect(badge, findsOneWidget);
              final mark = t.getRect(badge);
              expect(t.getSemantics(tile).value, 'Непрочитанных $n');
              expect(find.text(n > 999 ? '999+' : '$n'), findsOneWidget);
              expect(mark.overlaps(face), isTrue);
              expect(mark.top, greaterThan(face.center.dy));
              expect(mark.center.dx, greaterThan(face.center.dx));
              expect(mark.right, greaterThan(face.right));
              expect(mark.bottom, greaterThan(face.bottom));
              expect(row.contains(mark.bottomRight), isTrue);
              expect(row.contains(mark.topLeft), isTrue);
              final old = hits;
              await t.tapAt(mark.center);
              await t.pumpAndSettle();
              expect(hits, old + 1);
            }
            expect(t.takeException(), isNull);
          }
        }
      },
    );
    testWidgets('atlas4 unread geometry and semantics at $scale', (t) async {
      Rect? icon, label;
      for (final count in [
        0,
        1,
        9,
        10,
        99,
        100,
        303,
        998,
        999,
        1000,
        7939,
        931380,
        0,
      ]) {
        await t.pumpWidget(
          MaterialApp(
            theme: grchatDark,
            home: Material(
              child: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Center(
                  child: SizedBox(
                    width:
                        AdaptiveWorkspaceLayout.scaledRailWidth(false, scale) -
                        12,
                    height:
                        AtlasNavigationItem.extent(
                          TextScaler.linear(scale),
                          horizontal: false,
                        ) -
                        5,
                    child: AtlasNavigationItem(
                      label: 'Серверы',
                      icon: Icons.dns_outlined,
                      count: count,
                      selected: count.isOdd,
                      onTap: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final ir = t.getRect(find.byIcon(Icons.dns_outlined));
        final lr = t.getRect(find.text('Серверы'));
        expect(ir, icon ??= ir);
        expect(lr, label ??= lr);
        expect(ir.center.dx, closeTo(lr.center.dx, 0.01));
        if (count > 0) {
          final badge = find.byType(AtlasUnreadBadge);
          expect(
            find.descendant(
              of: badge,
              matching: find.text(count > 999 ? '999+' : '$count'),
            ),
            findsOneWidget,
          );
          final mark = t.getRect(badge);
          final tile = t.getRect(find.byType(AtlasNavigationItem));
          expect(mark.overlaps(ir), isTrue);
          expect(mark.top, greaterThan(ir.center.dy));
          expect(mark.bottom, lessThanOrEqualTo(lr.top + 0.1));
          expect(mark.center.dx, greaterThan(ir.center.dx));
          expect(tile.contains(mark.bottomRight), isTrue);
          expect(tile.contains(mark.topLeft), isTrue);
          if (scale == 1 && count < 10) {
            expect(mark.center.dx - ir.center.dx, closeTo(13, 0.1));
            expect(mark.center.dy - ir.center.dy, closeTo(11, 0.1));
          }
          expect(
            t.getSemantics(find.byType(AtlasNavigationItem)).value,
            contains('$count'),
          );
        } else {
          expect(find.byType(AtlasUnreadBadge), findsNothing);
          expect(
            t.getSemantics(find.byType(AtlasNavigationItem)).value,
            isEmpty,
          );
        }
        expect(t.takeException(), isNull);
      }
    });
  }
  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('atlas4 all five tablet actions stay visible at $scale', (
      t,
    ) async {
      final inbox = await _mount(t, 900, scale: scale);
      for (final tab in ['all', 'personal', 'servers', 'channels', 'create']) {
        final tile = _group(tab);
        expect(tile.hitTestable(), findsOneWidget, reason: tab);
        final title = find
            .descendant(of: tile, matching: find.byType(Text))
            .last;
        // The unit-test font replaces every character with a square. The
        // Windows walkthrough checks actual glyph overflow on all five tabs.
        final expected = tab == 'create'
            ? 'Начать общение'
            : t.widget<Text>(title).data!;
        expect(t.getSemantics(tile).label, expected, reason: tab);
        expect(
          t.getRect(tile).contains(t.getCenter(title)),
          isTrue,
          reason: tab,
        );
        expect(t.getSize(tile).shortestSide, greaterThanOrEqualTo(48));
      }
      await t.tap(_group('all'));
      await t.pumpAndSettle();
      final create = _group('create');
      final contents = find
          .descendant(of: create, matching: find.byType(Column))
          .last;
      Focus.of(t.element(contents)).requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('launch.dm')), findsOneWidget);
      expect(find.text('Начать общение'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('Начать общение'), findsNothing);
      expect(inbox.selections, 0);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets(
    'atlas4 one navigation, direct section switch, same chat retains its editor',
    (t) async {
      final inbox = await _mount(t, 1440);
      await t.enterText(_field, 'Текст перед переключением');
      final controller = t.widget<TextField>(_field).controller;
      for (final width in [900.0, 768.0, 900.0, 1280.0]) {
        t.view.physicalSize = Size(width, 600);
        await t.pumpAndSettle();
        expect(find.byType(CommunityRail), findsOneWidget);
        expect(find.byType(Drawer), findsNothing);
        expect(find.text('Разделы'), findsNothing);
        if (width < 1024) {
          expect(
            t.getBottomLeft(find.byType(CommunityRail)).dy,
            closeTo(t.getTopLeft(find.byType(UserPanel)).dy, 1),
          );
        }
        for (final tab in ['all', 'servers', 'channels', 'personal']) {
          await t.tap(_group(tab));
          await t.pumpAndSettle();
          expect(find.byType(ContextSidebar), findsOneWidget);
          expect(t.widget<TextField>(_field).controller, same(controller));
          expect(controller!.text, 'Текст перед переключением');
        }
      }
      t.view.physicalSize = const Size(400, 600);
      await t.pumpAndSettle();
      expect(find.byType(CommunityRail), findsNothing);
      await t.tap(findActionHint('Открыть навигацию'));
      await t.pumpAndSettle();
      expect(find.byType(CommunityRail), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(ChatView), findsNothing);
      expect(
        t.getBottomLeft(find.byType(UserPanel)).dy,
        closeTo(t.getTopLeft(find.byType(CommunityRail)).dy, 1),
      );
      await t.tap(_row('Анна'));
      await t.pumpAndSettle();
      expect(inbox.selections, 0);
      expect(t.widget<TextField>(_field).controller, same(controller));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await t.tap(_row('Борис'));
      await t.pumpAndSettle();
      expect(inbox.selections, 1);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'atlas4 drag only relayouts, avatar hover and double tap restore',
    (t) async {
      final inbox = await _mount(t, 1440);
      final chat = t.element(find.byType(ChatView));
      final width = t.getSize(find.byType(ContextSidebar)).width;
      expect(t.getSize(_handle).width, 8);
      await t.drag(_handle, const Offset(-265, 0));
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(ContextSidebar)).width,
        SidebarGeometry.collapsed,
      );
      expect(find.byType(SidebarAvatar), findsNWidgets(2));
      expect(
        find.descendant(of: _row('Борис'), matching: find.text('Борис')),
        findsNothing,
      );
      expect(
        find.descendant(of: _row('Борис'), matching: find.text('178')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(CommunityRail),
          matching: find.text('178'),
        ),
        findsWidgets,
      );
      expect(t.element(find.byType(ChatView)), same(chat));
      expect(inbox.selections, 0);
      final pointer = await t.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      await pointer.moveTo(t.getCenter(_row('Борис')));
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      const hint = ValueKey('sidebar.avatar.name');
      final label = find.byKey(hint);
      expect(
        find.descendant(
          of: label,
          matching: find.text('Борис'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
      expect(
        t.getTopLeft(label).dx,
        greaterThan(t.getTopRight(_row('Борис')).dx),
      );
      expect(t.getCenter(label).dy, closeTo(t.getCenter(_row('Борис')).dy, 1));
      await pointer.removePointer();
      await t.pumpAndSettle();
      expect(label, findsNothing);
      await t.tap(_row('Борис'));
      await t.pumpAndSettle();
      expect(inbox.selections, 1);
      await t.tap(_handle);
      await t.pump(const Duration(milliseconds: 80));
      await t.tap(_handle);
      await t.pumpAndSettle();
      expect(t.getSize(find.byType(ContextSidebar)).width, width);
      expect(find.byType(SidebarAvatar), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'atlas4 keyboard discloses a name and Escape consumes only the hint',
    (t) async {
      final inbox = await _mount(t, 1440);
      final initial = t.getSize(find.byType(ContextSidebar)).width;
      final target = find.descendant(
        of: _handle,
        matching: find.byType(GestureDetector),
      );
      Focus.of(t.element(target)).requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(
        t.getSemantics(_handle).increasedValue,
        initial.round().toString(),
      );
      final avatar = find
          .descendant(
            of: _row('Борис'),
            matching: find.byType(AnimatedContainer),
          )
          .first;
      final node = Focus.of(t.element(avatar));
      node.requestFocus();
      await t.pumpAndSettle();
      final hint = find.byKey(const ValueKey('sidebar.avatar.name'));
      expect(hint, findsOneWidget);
      expect(
        t.getSemantics(find.byType(SidebarAvatar).last).label,
        contains('Борис'),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(hint, findsNothing);
      expect(inbox.selections, 0);
      expect(node.hasFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(inbox.selections, 1);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'mouse drag keeps the live editor and Escape cancels only the drag',
    (t) async {
      await _mount(t, 1440, scale: 2);
      final sidebar = find.byType(ContextSidebar);
      final width = t.getSize(sidebar).width;
      await t.showKeyboard(_field);
      const value = TextEditingValue(
        text: 'Встретимся у причала',
        selection: TextSelection(baseOffset: 2, extentOffset: 7),
        composing: TextRange(start: 1, end: 9),
      );
      t.testTextInput.updateEditingValue(value);
      await t.pumpAndSettle();
      final editor = t.element(_field);
      final input = t.widget<TextField>(_field);

      void checkEditor() {
        expect(t.element(_field), same(editor));
        expect(input.focusNode!.hasPrimaryFocus, isTrue);
        expect(t.testTextInput.hasAnyClients, isTrue);
        expect(input.controller!.value, value);
        expect(t.takeException(), isNull);
      }

      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      Future<void> start() async {
        await mouse.down(t.getCenter(_handle));
        await t.pump();
        checkEditor();
        await mouse.moveBy(const Offset(-270, 0));
        await t.pumpAndSettle();
        expect(t.getSize(sidebar).width, SidebarGeometry.collapsed);
        checkEditor();
      }

      await start();
      expect(await t.sendKeyEvent(LogicalKeyboardKey.escape), isTrue);
      await t.pumpAndSettle();
      expect(t.getSize(sidebar).width, width);
      checkEditor();
      await mouse.moveBy(const Offset(15, 0));
      await mouse.up();
      await t.pumpAndSettle();
      expect(t.getSize(sidebar).width, width);
      checkEditor();

      await start();
      await mouse.cancel();
      await t.pumpAndSettle();
      expect(t.getSize(sidebar).width, width);
      checkEditor();

      await start();
      t.view.physicalSize = const Size(320, 600);
      await t.pumpAndSettle();
      expect(_handle, findsNothing);
      checkEditor();
      await mouse.up();
      t.view.physicalSize = const Size(1440, 600);
      await t.pumpAndSettle();
      expect(t.getSize(sidebar).width, width);
      checkEditor();

      await start();
      await mouse.up();
      await t.pumpAndSettle();
      expect(t.getSize(sidebar).width, SidebarGeometry.collapsed);
      checkEditor();
    },
  );

  testWidgets('Escape in a narrow chat stays with an active IME', (t) async {
    await _mount(t, 320, scale: 2);
    await t.showKeyboard(_field);
    const value = TextEditingValue(
      text: 'Встреча',
      selection: TextSelection.collapsed(offset: 7),
      composing: TextRange(start: 0, end: 7),
    );
    t.testTextInput.updateEditingValue(value);
    await t.pumpAndSettle();
    final input = t.widget<TextField>(_field);
    final handled = await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('chat.editor')).hitTestable(),
      findsOneWidget,
    );
    expect(input.focusNode!.hasPrimaryFocus, isTrue);
    expect(input.controller!.value, value);
    expect(handled, isFalse);
    t.testTextInput.updateEditingValue(
      value.copyWith(composing: TextRange.empty),
    );
    await t.pump();
    expect(await t.sendKeyEvent(LogicalKeyboardKey.escape), isTrue);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat.editor')), findsNothing);
    expect(_row('Борис').hitTestable(), findsOneWidget);
  });

  testWidgets('Enter belongs to the IME until composition is committed', (
    t,
  ) async {
    await _mount(t, 400, scale: 2);
    await t.showKeyboard(_field);
    const value = TextEditingValue(
      text: 'Встреча',
      selection: TextSelection.collapsed(offset: 7),
      composing: TextRange(start: 0, end: 7),
    );
    t.testTextInput.updateEditingValue(value);
    await t.pumpAndSettle();
    final input = t.widget<TextField>(_field);
    final handled = await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(input.focusNode!.hasPrimaryFocus, isTrue);
    expect(input.controller!.value, value);
    expect(handled, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('atlas4 interrupted drag never replaces the last saved width', (
    t,
  ) async {
    await _mount(t, 1440);
    final initial = t.getSize(find.byType(ContextSidebar)).width;
    await t.enterText(_field, 'Не потерять');
    final drag = await t.startGesture(t.getCenter(_handle));
    await drag.moveBy(const Offset(-270, 0));
    await t.pumpAndSettle();
    expect(
      t.getSize(find.byType(ContextSidebar)).width,
      SidebarGeometry.collapsed,
    );
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await drag.up();
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(ContextSidebar)).width, initial);
    expect(t.widget<TextField>(_field).controller?.text, 'Не потерять');
    final second = await t.startGesture(t.getCenter(_handle));
    await second.moveBy(const Offset(-270, 0));
    await t.pumpAndSettle();
    t.view.physicalSize = const Size(900, 600);
    await t.pumpAndSettle();
    await second.cancel();
    t.view.physicalSize = const Size(1440, 600);
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(ContextSidebar)).width, initial);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'atlas4 keyboard resizing, rollback after cancellation and large text',
    (t) async {
      await _mount(t, 1440, scale: 2);
      final initial = t.getSize(find.byType(ContextSidebar)).width;
      final target = find.descendant(
        of: _handle,
        matching: find.byType(GestureDetector),
      );
      Focus.of(t.element(target)).requestFocus();
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(ContextSidebar)).width,
        initial + SidebarGeometry.step,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(ContextSidebar)).width,
        SidebarGeometry.collapsed,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(ContextSidebar)).width,
        initial + SidebarGeometry.step,
      );
      final drag = await t.startGesture(t.getCenter(_handle));
      await drag.moveBy(const Offset(-270, 0));
      await t.pumpAndSettle();
      await drag.cancel();
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(ContextSidebar)).width,
        initial + SidebarGeometry.step,
      );
      expect(t.takeException(), isNull);
    },
  );
}

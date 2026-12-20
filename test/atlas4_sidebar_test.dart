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
import 'package:grchat_client/src/chat/home_screen.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/sidebar_preferences.dart';
import 'package:grchat_client/src/chat/widgets/atlas_navigation_item.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/community_rail.dart';
import 'package:grchat_client/src/chat/widgets/context_sidebar.dart';
import 'package:grchat_client/src/chat/widgets/sidebar_avatar.dart';
import 'package:grchat_client/src/chat/widgets/sidebar_resize_handle.dart';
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
    testWidgets('atlas4 unread geometry and semantics at $scale', (t) async {
      Rect? icon, label;
      for (final count in [0, 1, 9, 99, 152]) {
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
          final mark = t.getRect(find.text(count > 99 ? '99+' : '$count'));
          expect(mark.top, greaterThanOrEqualTo(ir.bottom - 0.1));
          expect(mark.bottom, lessThanOrEqualTo(lr.top + 0.1));
          expect(mark.center.dx, greaterThan(ir.center.dx));
          expect(
            t.getSemantics(find.byType(AtlasNavigationItem)).value,
            contains('$count'),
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
        find.descendant(of: _row('Борис'), matching: find.text('99+')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(CommunityRail),
          matching: find.text('99+'),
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

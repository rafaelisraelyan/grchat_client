import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'package:grchat_client/src/secure/secure_navigation.dart';
import 'package:grchat_client/src/secure/secure_dm.dart'
    show experimentalMlsBuild;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;

import 'package:grchat_client/src/chat/widgets/dialogs.dart'
    show showNewDmDialog;
import 'package:grchat_client/src/chat/widgets/dm_info_panel.dart';

class _Profile extends HomeState {
  @override
  HomeData build() {
    final dm = DmThread(
      id: 'd1',
      isGroup: false,
      members: [DmMember(userId: 'user', nick: 'Анна')],
    );
    return HomeData(
      scope: DmScope(dm, _mine),
      dms: [dm],
      loading: false,
      hasMore: false,
    );
  }
}

class _Stub extends GrchatConnection {
  final requests = <String>[];
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add(type);
    return {
      'type': 'secure_inbox',
      'items': [
        {'dm_id': 'd1', 'own': false, 'peer': true, 'sealed': false},
        {'dm_id': 'd2', 'own': true, 'peer': true, 'sealed': true},
      ],
    };
  }
}

const _mine = 'me';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: _mine, nick: 'Я', token: 'fixture');
}

class _History extends HomeState {
  Completer<List<Message>>? olderPage;
  int loads = 0;

  @override
  HomeData build() => const HomeData(loading: false, hasMore: false);

  void select(String id, List<Message> messages) {
    state = HomeData(
      scope: DmScope(DmThread(id: id, isGroup: true, members: []), _mine),
      messages: messages,
      loading: false,
      hasMore: false,
    );
  }

  void unread(String id) {
    final key = state.scope!.key;
    firstUnread[key] = id;
    state = state.copyWith(unread: {key: 5});
  }

  void append(Message message) =>
      state = state.copyWith(messages: [...state.messages, message]);

  void setPaging(Completer<List<Message>> page) {
    olderPage = page;
    state = state.copyWith(hasMore: true);
  }

  @override
  Future<int> loadOlder() async {
    final page = olderPage;
    if (page == null) return 0;
    olderPage = null;
    loads++;
    state = state.copyWith(loadingOlder: true);
    final selected = state.scope;
    final messages = await page.future;
    if (selected != state.scope) return 0;
    state = state.copyWith(
      messages: [...messages, ...state.messages],
      hasMore: olderPage != null,
      loadingOlder: false,
    );
    return messages.length;
  }
}

Message _message(int sequence, {String? author, String? body}) => Message(
  id: 'm-$sequence',
  dmId: 'history',
  authorId: author ?? 'person-${sequence % 2}',
  authorNick: author == _mine ? 'Я' : 'Собеседник',
  text:
      body ??
      'Сообщение $sequence — Когда длинная строка меняет высоту, история должна оставаться рядом с тем же сообщением. '
          'Следующая строка проверяет ширину рабочей области.',
  createdAt: DateTime.utc(
    2026,
    12,
    11,
    9,
  ).add(Duration(minutes: sequence * 6)).toIso8601String(),
);

List<Message> _recent() => List.generate(36, (index) => _message(index));

Future<_History> _open(
  WidgetTester tester, {
  bool legacy = false,
  bool forward = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1024, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final connection = GrchatConnection();
  addTearDown(connection.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        sessionProvider.overrideWith(_Account.new),
        homeStateProvider.overrideWith(_History.new),
        messageFeaturesProvider.overrideWith(
          (_) async => {
            'message_reply_v',
            if (!legacy) 'message_quote_v',
            if (forward) 'forward_privacy_v',
          },
        ),
      ],
      child: MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: ChatView(onToggleMembers: () {}, onInvite: () {}),
        ),
      ),
    ),
  );
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ChatView)),
  );
  final history = container.read(homeStateProvider.notifier) as _History;
  history.select('history', _recent());
  await tester.pumpAndSettle();
  return history;
}

Finder _list() => find.descendant(
  of: find.byType(MessageList),
  matching: find.byType(CustomScrollView),
);

ScrollPosition _position(WidgetTester tester) =>
    tester.widget<CustomScrollView>(_list()).controller!.position;

({String id, double offset}) _visibleMessage(
  WidgetTester tester,
  Iterable<Message> messages,
) {
  final viewport = tester.getRect(_list());
  for (final message in messages) {
    final finder = find.byKey(ValueKey(message.id));
    if (finder.evaluate().isEmpty) continue;
    final row = tester.getRect(finder);
    if (row.bottom > viewport.top + 1 && row.top < viewport.bottom) {
      return (id: message.id, offset: row.top - viewport.top);
    }
  }
  throw StateError('Expected a visible message');
}

void _expectPosition(
  WidgetTester tester,
  ({String id, double offset}) original,
) {
  final row = find.byKey(ValueKey(original.id));
  expect(row, findsOneWidget);
  expect(
    tester.getTopLeft(row).dy - tester.getTopLeft(_list()).dy,
    closeTo(original.offset, 1.0),
  );
}

void main() {
  test('A03 live edits preserve only valid fragments and deletion clears the reply', () {
    final app = ProviderContainer.test(
      overrides: [
        homeStateProvider.overrideWith(_History.new),
        sessionProvider.overrideWith(_Account.new),
      ],
    );
    final home = app.read(homeStateProvider.notifier) as _History;
    final source = _message(1, body: 'через мост');
    home.select('history', [source]);
    final reply = app.read(replyingMessageProvider.notifier);
    reply.begin(source, quote: 'мост');
    home.select('history', [_message(1, body: 'через новый мост')]);
    expect(app.read(replyingMessageProvider)?.message.text, 'через новый мост');
    expect(app.read(replyingMessageProvider)?.quote, 'мост');
    home.select('history', [_message(1, body: 'по дороге')]);
    expect(app.read(replyingMessageProvider), isNull);
    reply.begin(_message(1, body: 'по дороге'));
    home.select('history', []);
    expect(app.read(replyingMessageProvider), isNull);
  });
  for (final enabled in [true, false]) {
    testWidgets(
      'QA B01 open new DM dialog and profile visibility, build=$experimentalMlsBuild server=$enabled',
      (t) async {
        final c = _Stub();
        addTearDown(c.dispose);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              connectionProvider.overrideWithValue(c),
              sessionProvider.overrideWith(_Account.new),
              homeStateProvider.overrideWith(_Profile.new),
              messageFeaturesProvider.overrideWith(
                (_) async => {if (enabled) 'secure_dm_v'},
              ),
            ],
            child: MaterialApp(
              theme: grchatDark,
              home: Scaffold(
                body: Row(
                  children: [
                    const DmInfoPanel(),
                    Consumer(
                      builder: (context, ref, _) {
                        ref.watch(messageFeaturesProvider);
                        return TextButton(
                          onPressed: () => showNewDmDialog(context, ref),
                          child: const Text('Личка'),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final present = enabled && experimentalMlsBuild;
        final create = find.text('Создать секретный чат');
        expect(find.text('Анна'), findsAtLeastNWidgets(1));
        expect(create, present ? findsOneWidget : findsNothing);
        final scope = ProviderScope.containerOf(
          t.element(find.byType(DmInfoPanel)),
        );
        if (present) {
          await t.tap(create);
          await t.pumpAndSettle();
          expect(scope.read(secureDestinationProvider), 'd1');
          scope.read(secureDestinationProvider.notifier).clear();
        }
        await t.tap(find.text('Личка'));
        await t.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        expect(
          find.descendant(of: dialog, matching: create),
          present ? findsOneWidget : findsNothing,
        );
        await t.tap(find.text('Отмена'));
        await t.pumpAndSettle();
        expect(scope.read(secureDestinationProvider), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('QA A01 no unread returns to latest without remote append', (
    t,
  ) async {
    await _open(t);
    final position = _position(t);
    final before = t.getRect(_list());
    position.jumpTo(position.maxScrollExtent * .35);
    await t.pumpAndSettle();
    expect(position.extentAfter, greaterThan(100));
    await t.tap(find.byKey(const ValueKey('history.navigator')));
    await t.pumpAndSettle();
    expect(position.extentAfter, lessThan(1));
    expect(t.getRect(_list()), before);
    expect(find.byType(Dialog), findsNothing);
  });
  testWidgets('QA A02 A03 right click has reply and forward but no quote', (
    t,
  ) async {
    await _open(t, forward: true);
    final target = find.byType(SelectableText).last;
    final start = t.getTopLeft(target) + const Offset(5, 9);
    await t.tapAt(
      start,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await t.pumpAndSettle();
    expect(find.text('Ответить'), findsOneWidget);
    expect(find.text('Переслать'), findsOneWidget);
    expect(find.text('Цитировать'), findsNothing);
    await t.tap(find.text('Ответить'));
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
  });
  testWidgets('legacy server does not expose unprotected forwarding', (
    t,
  ) async {
    await _open(t, legacy: true);
    await t.tapAt(
      t.getTopLeft(find.byType(SelectableText).last) + const Offset(5, 9),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await t.pumpAndSettle();
    expect(find.text('Ответить'), findsOneWidget);
    expect(find.text('Переслать'), findsNothing);
    expect(find.text('Выбрать несколько'), findsNothing);
  });

  testWidgets(
    'QA A03 collapsed selection, scroll and switch discard old action',
    (t) async {
      final history = await _open(t);
      final line = find.byType(SelectableText).last;
      final start = t.getTopLeft(line) + const Offset(1, 8);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: start);
      await mouse.down(start);
      await mouse.up();
      await t.pumpAndSettle();
      final quote = find.byKey(const ValueKey('selection.quote'));
      expect(quote, findsNothing);
      await t.pump(const Duration(seconds: 1));
      await mouse.down(start);
      await mouse.moveBy(const Offset(85, 0));
      await mouse.up();
      await t.pumpAndSettle();
      expect(quote, findsOneWidget);
      _position(t).jumpTo(_position(t).pixels - 100);
      await t.pumpAndSettle();
      expect(quote, findsNothing);
      history.select('next', [_message(10)]);
      await t.pumpAndSettle();
      expect(quote, findsNothing);
      await mouse.removePointer();
    },
  );
  testWidgets(
    'QA A03 legacy reply-only capability must not offer a selected quote',
    (t) async {
      await _open(t, legacy: true);
      final start =
          t.getTopLeft(find.byType(SelectableText).last) + const Offset(1, 8);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: start);
      await mouse.down(start);
      await mouse.moveBy(const Offset(85, 0));
      await mouse.up();
      await t.pumpAndSettle();
      await mouse.removePointer();
      expect(find.byKey(const ValueKey('selection.quote')), findsNothing);
    },
  );
  for (final flags in <Set<String>>[
    {},
    {'secure_dm_v'},
    {'secure_dm_v', 'secure_inbox_v'},
  ]) {
    testWidgets(
      'QA B01 build=$experimentalMlsBuild flags=$flags entry and inbox',
      (t) async {
        final c = _Stub();
        addTearDown(c.dispose);
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              connectionProvider.overrideWithValue(c),
              sessionProvider.overrideWith(_Account.new),
              messageFeaturesProvider.overrideWith((_) async => flags),
            ],
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  final allowed = secureAvailable(ref);
                  final data = ref.watch(secureInboxProvider).asData?.value;
                  return Text(
                    '$allowed/${data?["d1"]?.name}/${data?["d2"]?.name}',
                  );
                },
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final visible = experimentalMlsBuild && flags.contains('secure_dm_v');
        final inbox = visible && flags.contains('secure_inbox_v');
        expect(c.requests, inbox ? ['secure_inbox'] : isEmpty);
        expect(
          find.text('$visible/${inbox ? "incoming/closed" : "null/null"}'),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('QA B01 pending destination resets on chat switch', (t) async {
    final history = await _open(t, legacy: true);
    final scope = ProviderScope.containerOf(t.element(find.byType(ChatView)));
    scope.read(secureDestinationProvider.notifier).open('history');
    expect(scope.read(secureDestinationProvider), 'history');
    history.select('other', [_message(1)]);
    await t.pumpAndSettle();
    expect(scope.read(secureDestinationProvider), isNull);
  });
  testWidgets(
    'A01 seeks the first unread row, keeps geometry and waits for read evidence',
    (tester) async {
      final history = await _open(tester);
      final viewport = tester.getRect(_list());
      final page = Completer<List<Message>>();
      history.setPaging(page);
      history.unread('m--4');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('history.navigator')));
      await tester.pump();
      expect(history.loads, 1);
      page.complete(List.generate(24, (index) => _message(index - 24)));
      await tester.pumpAndSettle();
      expect(tester.getRect(_list()), viewport);
      expect(find.byType(Dialog), findsNothing);
      final row = find.byKey(const ValueKey('m--4'));
      expect(viewport.contains(tester.getCenter(row)), isTrue);
      expect(find.text('5'), findsOneWidget);
      final highlight = find
          .ancestor(of: row, matching: find.byType(AnimatedContainer))
          .first;
      double opacity() =>
          (tester.widget<AnimatedContainer>(highlight).decoration!
                  as BoxDecoration)
              .color!
              .a;
      expect(opacity(), greaterThan(0));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(opacity(), 0);
    },
  );

  testWidgets(
    'A01 loads 28 older pages of mixed heights and reaches the target in place',
    (tester) async {
      final history = await _open(tester);
      final viewport = tester.getRect(_list());
      const target = 'm--1377';
      const count = 28;
      const size = 50;
      final pages = List.generate(count, (_) => Completer<List<Message>>());
      history.setPaging(pages.first);
      history.unread(target);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('history.navigator')));
      for (var i = 0; i < count; i++) {
        await tester.pump();
        expect(history.loads, i + 1);
        if (i + 1 < count) history.setPaging(pages[i + 1]);
        pages[i].complete(
          List.generate(size, (j) {
            final index = j - size * (i + 1);
            return _message(index, body: 'Строка $index ' * (1 + j % 19));
          }),
        );
      }
      await tester.pumpAndSettle();
      expect(history.loads, count);
      expect(tester.getRect(_list()), viewport);
      expect(find.byType(Dialog), findsNothing);
      final item = find.byKey(const ValueKey(target));
      expect(item, findsOneWidget);
      expect(viewport.contains(tester.getCenter(item)), isTrue);
      expect(find.text('Не удалось перейти к сообщению.'), findsNothing);
    },
  );

  testWidgets('A01 ignores completion after switching conversations', (
    tester,
  ) async {
    final history = await _open(tester);
    final page = Completer<List<Message>>();
    history.setPaging(page);
    history.unread('m--4');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('history.navigator')));
    await tester.pump();
    history.select('other', _recent());
    await tester.pumpAndSettle();
    final offset = _position(tester).pixels;
    page.complete([_message(-4)]);
    await tester.pumpAndSettle();
    expect(_position(tester).pixels, offset);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets(
    'A02 mouse double-click on blank row space replies, not on a word',
    (tester) async {
      final history = await _open(tester);
      final item = Message.fromJson({
        'message_id': 'short',
        'text': 'Короче',
        'author_id': 'u',
        'author_nick': 'Анна',
        'dm_id': 'history',
      });
      history.select('history', [item]);
      await tester.pumpAndSettle();
      final box = tester.getRect(find.byType(SelectableText));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: box.center);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('actions.reply')), findsOneWidget);
      expect(find.byKey(const ValueKey('actions.forward')), findsNothing);
      Future<void> doubleClick(Offset p) async {
        await mouse.down(p);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 100));
        await mouse.down(p);
        await mouse.up();
        await tester.pumpAndSettle();
      }

      await doubleClick(box.centerLeft + const Offset(5, 0));
      expect(find.text('Ответ · Анна'), findsNothing);
      expect(find.text('Цитировать'), findsOneWidget);
      await doubleClick(box.centerRight - const Offset(24, 0));
      expect(find.text('Ответ · Анна'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await mouse.removePointer();
    },
  );

  testWidgets('A03 quote follows the selection, cancel retains typed draft', (
    tester,
  ) async {
    await _open(tester);
    final field = find.byType(TextField);
    await tester.enterText(field, 'черновик');
    final line = find.byType(SelectableText).last;
    final start = tester.getTopLeft(line) + const Offset(1, 8);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: start);
    await mouse.down(start);
    await mouse.moveBy(const Offset(85, 0));
    await mouse.up();
    await tester.pumpAndSettle();
    final quote = find.byKey(const ValueKey('selection.quote'));
    expect(quote, findsOneWidget);
    expect((tester.getCenter(quote) - start).distance, lessThan(150));
    await tester.tap(quote);
    await tester.pumpAndSettle();
    expect(find.text('Цитата · Собеседник'), findsOneWidget);
    final c = ProviderScope.containerOf(tester.element(find.byType(ChatView)));
    final draft = c.read(replyingMessageProvider)!;
    expect(draft.quote, isNotEmpty);
    expect(draft.message.text, startsWith(draft.quote!));
    expect(draft.quote, isNot(draft.message.text));
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(c.read(replyingMessageProvider), isNull);
    expect(tester.widget<TextField>(field).controller!.text, 'черновик');
    await mouse.removePointer();
  });

  testWidgets('A03 tapping a delivered quote restores original in place', (
    tester,
  ) async {
    final history = await _open(tester);
    history.append(
      _message(36).withAction(
        const MessageActionState(
          replyTo: 'm-2',
          quoteText: 'Сообщение',
          quoteAuthor: 'Собеседник',
          selectedQuote: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.format_quote_rounded));
    await tester.pumpAndSettle();
    expect(
      tester
          .getRect(_list())
          .contains(tester.getCenter(find.byKey(const ValueKey('m-2')))),
      isTrue,
    );
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('DM-01 stays on the visible message for remote appends', (
    tester,
  ) async {
    final history = await _open(tester);
    final position = _position(tester);
    expect(position.extentAfter, lessThan(1));
    position.jumpTo(position.maxScrollExtent * 0.4);
    await tester.pumpAndSettle();
    final anchor = _visibleMessage(tester, _recent());

    history.append(_message(36));
    history.append(_message(37));
    await tester.pumpAndSettle();
    _expectPosition(tester, anchor);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('history.navigator')),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('history.navigator')),
        matching: find.text('2'),
      ),
    );
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThan(1));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('history.navigator')),
        matching: find.text('2'),
      ),
      findsNothing,
    );
  });

  testWidgets('DM-01 follows near the end and follows own messages', (
    tester,
  ) async {
    final history = await _open(tester);
    final position = _position(tester);
    position.jumpTo(position.maxScrollExtent - 30);
    await tester.pumpAndSettle();
    history.append(_message(36));
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThan(1));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('history.navigator')),
        matching: find.text('1'),
      ),
      findsNothing,
    );

    position.jumpTo(position.maxScrollExtent * 0.4);
    await tester.pumpAndSettle();
    history.append(_message(37, author: _mine));
    history.append(_message(38));
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThan(1));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('history.navigator')),
        matching: find.text('1'),
      ),
      findsNothing,
    );
  });

  testWidgets('DM-01 fast resizes retain the reading anchor', (tester) async {
    await _open(tester);
    final position = _position(tester);
    position.jumpTo(position.maxScrollExtent * .42);
    await tester.pumpAndSettle();
    final anchor = _visibleMessage(tester, _recent());
    for (final width in [900.0, 720.0, 560.0, 480.0, 400.0]) {
      tester.view.physicalSize = Size(width, 600);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    _expectPosition(tester, anchor);
    tester.view.physicalSize = const Size(1024, 800);
    await tester.pumpAndSettle();
    _expectPosition(tester, anchor);
  });

  testWidgets('DM-01 width and height changes retain the reading anchor', (
    tester,
  ) async {
    await _open(tester);
    final position = _position(tester);
    position.jumpTo(position.maxScrollExtent * 0.4);
    await tester.pumpAndSettle();
    final anchor = _visibleMessage(tester, _recent());

    tester.view.physicalSize = const Size(560, 600);
    await tester.pumpAndSettle();
    _expectPosition(tester, anchor);
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    _expectPosition(tester, anchor);
  });

  testWidgets(
    'DM-01 prepend preserves the anchor when a remote append arrives',
    (tester) async {
      final history = await _open(tester);
      final position = _position(tester);
      final page = Completer<List<Message>>();
      history.setPaging(page);
      position.jumpTo(150);
      await tester.pumpAndSettle();
      expect(history.loads, 1);
      final anchor = _visibleMessage(tester, _recent());

      history.append(_message(36));
      page.complete(List.generate(12, (index) => _message(index - 12)));
      await tester.pumpAndSettle();
      _expectPosition(tester, anchor);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('history.navigator')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'paging keeps the latest message and preserves the earlier reading anchor',
    (tester) async {
      final history = await _open(tester);
      final position = _position(tester);
      final latest = _visibleMessage(tester, _recent());
      final earlier = <Message>[];
      Future<void> prepend() async {
        final page = List.generate(
          50,
          (index) => _message(index - earlier.length - 50),
        );
        earlier.insertAll(0, page);
        history.setPaging(Completer<List<Message>>()..complete(page));
        expect(await history.loadOlder(), 50);
        await tester.pumpAndSettle();
      }

      for (var i = 0; i < 10; i++) {
        await prepend();
        _expectPosition(tester, latest);
        expect(position.extentAfter, lessThan(1));
      }
      expect(position.minScrollExtent, lessThan(-5000));
      position.jumpTo(-2400);
      await tester.pumpAndSettle();
      final anchor = _visibleMessage(tester, earlier);
      final state = tester.state<MessageListState>(find.byType(MessageList));
      expect(state.visibleAnchor(position)?.messageId, anchor.id);
      final visible = state.visibleForRead(position);
      expect(visible, isNotEmpty);
      expect(visible.every((id) => id.startsWith('m--')), isTrue);
      await prepend();
      _expectPosition(tester, anchor);
      expect(state.visibleForRead(position), visible);
      await tester.tap(find.byKey(const ValueKey('history.navigator')));
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThan(1));
    },
  );

  testWidgets(
    'DM-01 switching chats preserves the old reading position only in that chat',
    (tester) async {
      final history = await _open(tester);
      final position = _position(tester);
      position.jumpTo(position.maxScrollExtent * 0.4);
      await tester.pumpAndSettle();
      final anchor = _visibleMessage(tester, _recent());

      final last = _message(36);
      history.append(last);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('history.navigator')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );

      history.select(
        'other',
        List.generate(26, (index) => _message(100 + index)),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('history.navigator')),
          matching: find.text('1'),
        ),
        findsNothing,
      );
      expect(_position(tester).extentAfter, lessThan(1));

      history.select('history', [..._recent(), last]);
      await tester.pumpAndSettle();
      _expectPosition(tester, anchor);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('history.navigator')),
          matching: find.text('1'),
        ),
        findsNothing,
      );
    },
  );
}

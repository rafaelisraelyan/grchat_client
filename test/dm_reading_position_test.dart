import 'dart:async';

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
    final messages = await page.future;
    state = state.copyWith(
      messages: [...messages, ...state.messages],
      hasMore: false,
      loadingOlder: false,
    );
    return messages.length;
  }
}

Message _message(int sequence, {String? author}) => Message(
  id: 'm-$sequence',
  dmId: 'history',
  authorId: author ?? 'person-${sequence % 2}',
  authorNick: author == _mine ? 'Я' : 'Собеседник',
  text:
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

Future<_History> _open(WidgetTester tester) async {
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
  matching: find.byType(ListView),
);

ScrollPosition _position(WidgetTester tester) =>
    tester.widget<ListView>(_list()).controller!.position;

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

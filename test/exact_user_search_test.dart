import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Home extends HomeState {
  @override
  HomeData build() => HomeData(
    scope: ChannelScope(
      null,
      Channel(id: 'initial', name: 'Лагерь', type: 'text'),
    ),
  );

  @override
  Future<void> refresh() async {}
}

class _Connection extends GrchatConnection {
  final searches = <String>[];
  final opens = <String>[];
  final pending = <String, Completer<Map<String, dynamic>>>{};

  static Map<String, dynamic> found(String nick) => {
    'type': 'user_found',
    'user_id': nick,
    'nick': nick,
  };

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    final nick = fields['nick'] as String;
    if (type == 'find_user') {
      searches.add(nick);
      final request = pending[nick];
      if (request != null) return request.future;
      return found(nick);
    }
    expect(type, 'dm_open');
    opens.add(nick);
    return {'type': 'ok', 'dm_id': 'selected'};
  }
}

Future<_Connection> _open(WidgetTester tester) async {
  final connection = _Connection();
  addTearDown(connection.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        sessionProvider.overrideWith(_Account.new),
        homeStateProvider.overrideWith(_Home.new),
      ],
      child: MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showSearchDialog(context, ref),
              child: const Text('Поиск'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Поиск'));
  await tester.pumpAndSettle();
  return connection;
}

Future<void> _search(WidgetTester tester, String nick) async {
  await tester.enterText(find.byType(TextField), nick);
  await tester.pump();
  await tester.tap(find.text('Найти'));
  await tester.pump();
}

void main() {
  for (final (label, close) in [
    ('Cancel', (WidgetTester t) => t.tap(find.text('Отмена'))),
    ('Escape', (WidgetTester t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
    ('barrier', (WidgetTester t) => t.tapAt(const Offset(770, 575))),
  ]) {
    testWidgets('NAV-03 $label does not open a found user', (tester) async {
      final connection = await _open(tester);
      await _search(tester, 'Лена');
      await tester.pumpAndSettle();
      expect(find.text('Найден: Лена'), findsOneWidget);
      await close(tester);
      await tester.pumpAndSettle();
      expect(connection.opens, isEmpty);
      expect(find.text('Поиск и переход'), findsNothing);
    });
  }

  testWidgets('NAV-03 explicit Write opens only the confirmed result', (
    tester,
  ) async {
    final connection = await _open(tester);
    await _search(tester, 'Лена');
    await tester.pumpAndSettle();
    await _search(tester, 'Илья');
    await tester.pumpAndSettle();
    expect(find.text('Найден: Илья'), findsOneWidget);
    expect(connection.opens, isEmpty);
    await tester.tap(find.text('Написать'));
    await tester.pumpAndSettle();
    expect(connection.opens, ['Илья']);
  });

  testWidgets('NAV-03 stale response cannot replace a newer result', (
    tester,
  ) async {
    final connection = await _open(tester);
    final first = Completer<Map<String, dynamic>>();
    connection.pending['Лена'] = first;
    await _search(tester, 'Лена');
    await _search(tester, 'Илья');
    await tester.pumpAndSettle();
    first.complete(_Connection.found('Лена'));
    await tester.pumpAndSettle();
    expect(connection.searches, ['Лена', 'Илья']);
    expect(find.text('Найден: Лена'), findsNothing);
    expect(find.text('Найден: Илья'), findsOneWidget);
    await tester.tap(find.text('Написать'));
    await tester.pumpAndSettle();
    expect(connection.opens, ['Илья']);
  });

  testWidgets('NAV-03 a reply after closing makes no selection', (
    tester,
  ) async {
    final connection = await _open(tester);
    final request = Completer<Map<String, dynamic>>();
    connection.pending['Лена'] = request;
    await _search(tester, 'Лена');
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    request.complete(_Connection.found('Лена'));
    await tester.pumpAndSettle();
    expect(connection.opens, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

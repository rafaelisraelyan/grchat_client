import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/community_roster.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/community_roster_view.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Account extends SessionState {
  @override
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'test');
}

class _Connection extends GrchatConnection {
  final calls = <Map<String, dynamic>>[];
  final events = StreamController<Map<String, dynamic>>.broadcast();
  late FutureOr<Map<String, dynamic>> Function(Map<String, dynamic>) reply;

  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    expect(type, 'community_members');
    calls.add(fields);
    return reply(fields);
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

Member _member(String id, String nick, [String role = 'member']) =>
    Member(userId: id, nick: nick, role: role);

Map<String, dynamic> _wire(
  List<Member> members, {
  String? next,
  bool legacy = false,
}) => {
  'members': [
    for (final member in members)
      {'user_id': member.userId, 'nick': member.nick, 'role': member.role},
  ],
  if (!legacy) 'has_more': next != null,
  'next_after_user_id': ?next,
};

Widget _app(_Connection connection, Widget child) => ProviderScope(
  overrides: [
    connectionProvider.overrideWithValue(connection),
    sessionProvider.overrideWith(_Account.new),
  ],
  child: MaterialApp(
    theme: grchatLight,
    home: Scaffold(body: SizedBox(width: 230, child: child)),
  ),
);

Widget _roster({
  String id = 'community',
  CommunityRosterPage? initialPage,
  bool wait = false,
  ValueChanged<Member>? onMember,
}) => CommunityRosterView(
  communityId: id,
  initialPage: initialPage,
  waitForInitialPage: wait,
  memberBuilder: (member) => TextButton(
    onPressed: () => onMember?.call(member),
    child: Text(member.nick),
  ),
);

void main() {
  late _Connection connection;
  setUp(() => connection = _Connection());
  tearDown(() => connection.dispose());

  testWidgets('a seeded roster skips the first request and appends by cursor', (
    tester,
  ) async {
    connection.reply = (_) =>
        _wire([_member('second', 'Боб'), _member('third', 'Вера', 'mod')]);
    Member? selected;
    await tester.pumpWidget(
      _app(
        connection,
        _roster(
          initialPage: CommunityRosterPage.initial([
            _member('first', 'Алиса'),
            _member('second', 'Боб'),
          ], mayHaveMore: true),
          onMember: (member) => selected = member,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(connection.calls, isEmpty);
    expect(find.text('Алиса'), findsOneWidget);
    await tester.tap(find.text('Показать ещё'));
    await tester.pumpAndSettle();
    expect(connection.calls.single['after_user_id'], 'second');
    expect(connection.calls.single['limit'], 30);
    expect(find.text('Алиса'), findsOneWidget);
    expect(find.text('Боб'), findsOneWidget);
    expect(find.text('Вера'), findsOneWidget);
    expect(find.text('Показать ещё'), findsNothing);
    await tester.tap(find.text('Вера'));
    expect(selected?.role, 'mod');
  });

  testWidgets('waiting for the initial page never makes a duplicate request', (
    tester,
  ) async {
    final seed = ValueNotifier<CommunityRosterPage?>(null);
    addTearDown(seed.dispose);
    await tester.pumpWidget(
      _app(
        connection,
        ValueListenableBuilder(
          valueListenable: seed,
          builder: (_, page, _) =>
              _roster(initialPage: page, wait: page == null),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(connection.calls, isEmpty);
    seed.value = CommunityRosterPage.initial([_member('first', 'Алиса')]);
    await tester.pumpAndSettle();
    expect(connection.calls, isEmpty);
    expect(find.text('Алиса'), findsOneWidget);
  });

  testWidgets(
    'stale filter and scope replies do not replace the visible roster',
    (tester) async {
      final first = Completer<Map<String, dynamic>>();
      final filtered = Completer<Map<String, dynamic>>();
      final active = ValueNotifier('community');
      addTearDown(active.dispose);
      connection.reply = (fields) {
        if (fields['query'] == 'old') return first.future;
        if (fields['role'] == 'mod') return filtered.future;
        return _wire([_member('new', 'Новый результат')]);
      };
      await tester.pumpWidget(
        _app(
          connection,
          ValueListenableBuilder(
            valueListenable: active,
            builder: (_, id, _) => _roster(
              id: id,
              initialPage: CommunityRosterPage.initial([
                _member(id, id == 'community' ? 'Здесь' : 'Другой сервер'),
              ]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'old');
      await tester.pump(const Duration(milliseconds: 240));
      expect(connection.calls.last['query'], 'old');
      await tester.enterText(find.byType(TextField), 'new');
      first.complete(_wire([_member('old', 'Устаревший результат')]));
      await tester.pump();
      expect(find.text('Устаревший результат'), findsNothing);
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pumpAndSettle();
      expect(find.text('Новый результат'), findsOneWidget);

      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Модераторы').last);
      await tester.pump(const Duration(milliseconds: 240));
      expect(connection.calls.last['query'], 'new');
      expect(connection.calls.last['role'], 'mod');
      expect(connection.calls.last.containsKey('after_user_id'), isFalse);

      active.value = 'other-community';
      await tester.pump();
      filtered.complete(_wire([_member('stale', 'Чужой результат')]));
      await tester.pumpAndSettle();
      expect(find.text('Другой сервер'), findsOneWidget);
      expect(find.text('Чужой результат'), findsNothing);
      expect(find.text('Все роли'), findsOneWidget);
    },
  );

  testWidgets(
    'legacy roster filters case-insensitive literal nick and role locally',
    (tester) async {
      connection.reply = (_) => _wire([
        _member('first', 'Ada%'),
        _member('second', 'Adam', 'mod'),
      ], legacy: true);
      await tester.pumpWidget(_app(connection, _roster()));
      await tester.pumpAndSettle();
      expect(connection.calls, hasLength(1));
      await tester.enterText(find.byType(TextField), 'aDA%');
      await tester.pumpAndSettle();
      expect(find.text('Ada%'), findsOneWidget);
      expect(find.text('Adam'), findsNothing);
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Модераторы').last);
      await tester.pumpAndSettle();
      expect(find.text('Участники не найдены'), findsOneWidget);
      expect(connection.calls, hasLength(1));
    },
  );

  testWidgets('stale continuation reloads the first page once', (tester) async {
    connection.reply = (fields) => fields['after_user_id'] != null
        ? {'type': 'error', 'code': 'BAD_REQUEST'}
        : _wire([_member('fresh', 'Актуальный список')]);
    await tester.pumpWidget(
      _app(
        connection,
        _roster(
          initialPage: CommunityRosterPage.initial([
            _member('stale', 'Старая страница'),
          ], mayHaveMore: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Показать ещё'));
    await tester.pumpAndSettle();
    expect(connection.calls, hasLength(2));
    expect(connection.calls.first['after_user_id'], 'stale');
    expect(connection.calls.last.containsKey('after_user_id'), isFalse);
    expect(find.text('Актуальный список'), findsOneWidget);
    expect(find.text('Старая страница'), findsNothing);
    expect(find.text('Показать ещё'), findsNothing);
  });

  testWidgets('roster pushes coalesce while a page is in flight', (
    tester,
  ) async {
    final old = Completer<Map<String, dynamic>>();
    connection.reply = (fields) => fields['after_user_id'] != null
        ? old.future
        : _wire([_member('remaining', 'Оставшийся участник')]);
    await tester.pumpWidget(
      _app(
        connection,
        _roster(
          initialPage: CommunityRosterPage.initial([
            _member('removed', 'Удалённый участник'),
          ], mayHaveMore: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Показать ещё'));
    await tester.pump();
    for (final type in [
      'role_changed',
      'member_removed',
      'community_roles_changed',
    ]) {
      connection.events.add({'type': type, 'community_id': 'community'});
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(connection.calls, hasLength(1));
    old.complete(_wire([_member('remaining', 'Оставшийся участник')]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    await tester.pumpAndSettle();
    expect(connection.calls, hasLength(2));
    expect(connection.calls.last.containsKey('after_user_id'), isFalse);
    expect(find.text('Удалённый участник'), findsNothing);
    expect(find.text('Оставшийся участник'), findsOneWidget);
  });
}

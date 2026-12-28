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
  Session? build() => Session(userId: 'owner', nick: 'Я', token: 'fixture');
}

class _Places extends HomeState {
  final opened = <String>[];

  @override
  HomeData build() => const HomeData(loading: false);

  void addChannels({int extra = 0}) {
    state = state.copyWith(
      myChannels: [
        Channel(id: 'news', name: 'Полевой журнал', type: 'broadcast'),
        Channel(id: 'reports', name: 'Сводки', type: 'broadcast'),
        for (var index = 0; index < extra; index++)
          Channel(id: 'extra-$index', name: 'Раздел $index', type: 'broadcast'),
      ],
    );
  }

  void addVoiceRoom() {
    state = state.copyWith(
      communities: [
        Community(
          id: 'community',
          name: 'Штаб',
          role: 'member',
          channels: [
            Channel(
              id: 'voice',
              name: 'Штабная',
              type: 'voice',
              communityId: 'community',
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<void> refresh() async {}

  @override
  Future<void> selectStandaloneChannel(Channel channel) async {
    opened.add(channel.id);
  }
}

class _Connection extends GrchatConnection {
  final lookups = <String>[];
  final opens = <String>[];
  final requests = <String>[];

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add(type);
    switch (type) {
      case 'find_user':
        final nick = fields['nick'] as String;
        lookups.add(nick);
        return {'type': 'user_found', 'user_id': nick, 'nick': nick};
      case 'dm_open':
        opens.add(fields['nick'] as String);
        return {'type': 'ok', 'dm_id': 'selected'};
      default:
        return {'type': 'ok'};
    }
  }
}

Future<(_Places, _Connection)> _show(
  WidgetTester tester, {
  List<String> recentKeys = const [],
}) async {
  final connection = _Connection();
  addTearDown(connection.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProvider.overrideWithValue(connection),
        sessionProvider.overrideWith(_Account.new),
        homeStateProvider.overrideWith(_Places.new),
      ],
      child: MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => Column(
              children: [
                TextButton(
                  onPressed: () =>
                      showQuickNav(context, ref, recentKeys: recentKeys),
                  child: const Text('Палитра'),
                ),
                TextButton(
                  onPressed: () => showSearchDialog(context, ref),
                  child: const Text('Поиск людей'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  final context = tester.element(find.byType(Consumer));
  final places = ProviderScope.containerOf(
    context,
  ).read(homeStateProvider.notifier) as _Places;
  return (places, connection);
}

void main() {
  testWidgets('scroll clips the selected result ink below the search field', (
    tester,
  ) async {
    final (places, _) = await _show(tester);
    places.addChannels(extra: 20);
    await tester.tap(find.text('Палитра'));
    await tester.pumpAndSettle();
    final dialog = find.byKey(const ValueKey('search.palette'));
    final list = find.descendant(of: dialog, matching: find.byType(ListView));
    final clip = find
        .descendant(of: list, matching: find.byType(Viewport))
        .first;
    expect(tester.getRect(clip), tester.getRect(list));
    expect(tester.widget<Viewport>(clip).clipBehavior, Clip.hardEdge);
    final search = tester.getRect(find.byType(TextField));
    expect(search.bottom, lessThan(tester.getRect(clip).top));
    final position = tester.widget<ListView>(list).controller!;
    position.jumpTo(110);
    await tester.pumpAndSettle();
    expect(position.offset, 110);
    expect(tester.getRect(find.byType(TextField)), search);
    expect(tester.takeException(), isNull);
  });

  testWidgets('NAV-01 opens a scoped palette even with no places', (
    tester,
  ) async {
    await _show(tester);
    await tester.tap(find.text('Палитра'));
    await tester.pumpAndSettle();
    expect(find.text('Поиск и переход'), findsOneWidget);
    expect(find.text('Доступных мест пока нет'), findsOneWidget);
    await tester.tap(find.text('Каталог сообществ'));
    await tester.pumpAndSettle();
    expect(find.text('Каталог сообществ'), findsOneWidget);
    expect(find.text('server/'), findsOneWidget);
  });

  testWidgets('NAV-01 arrows and Enter open the selected accessible place', (
    tester,
  ) async {
    final (places, _) = await _show(tester);
    places.addChannels();
    await tester.tap(find.text('Палитра'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(places.opened, ['reports']);
  });

  testWidgets('NAV-01 recent places are ordered and limited to access', (
    tester,
  ) async {
    final (places, _) = await _show(
      tester,
      recentKeys: ['c:missing', 'c:reports'],
    );
    places.addChannels();
    await tester.tap(find.text('Палитра'));
    await tester.pumpAndSettle();
    expect(find.text('НЕДАВНИЕ'), findsOneWidget);
    expect(find.text('Канал'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(places.opened, ['reports']);
  });

  testWidgets('NAV-01 voice room search opens its lobby without a request', (
    tester,
  ) async {
    final (places, connection) = await _show(tester);
    places.addVoiceRoom();
    await tester.tap(find.text('Палитра'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'штабная');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(Consumer));
    final scope = ProviderScope.containerOf(context)
        .read(homeStateProvider)
        .scope;
    expect(scope?.key, 'c:voice');
    expect(connection.requests, isEmpty);
  });

  testWidgets('NAV-01 global people lookup opens a chat only on Write', (
    tester,
  ) async {
    final (_, connection) = await _show(tester);
    await tester.tap(find.text('Поиск людей'));
    await tester.pumpAndSettle();
    expect(find.text('Поиск и переход'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Лена');
    await tester.pump();
    expect(connection.lookups, isEmpty);
    await tester.tap(find.text('Найти'));
    await tester.pumpAndSettle();
    expect(connection.lookups, ['Лена']);
    expect(connection.opens, isEmpty);
    await tester.tap(find.text('Написать'));
    await tester.pumpAndSettle();
    expect(connection.opens, ['Лена']);
  });
}

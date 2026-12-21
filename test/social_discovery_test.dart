import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/social_home.dart';
import 'package:grchat_client/src/chat/widgets/dialogs.dart';
import 'package:grchat_client/src/chat/widgets/scope_search.dart';
import 'package:grchat_client/src/chat/workspace_folders.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Session extends SessionState {
  @override
  Session build() => Session(userId: 'user', nick: 'Ada', token: 'session');
}

class _Home extends HomeState {
  @override
  HomeData build() {
    final thread = DmThread(
      id: 'group',
      isGroup: true,
      members: [DmMember(userId: 'peer', nick: 'Kira')],
    );
    return HomeData(
      dms: [thread],
      scope: DmScope(thread, 'user'),
      loading: false,
    );
  }
}

class _Connection extends GrchatConnection {
  _Connection({this.supported = true});
  final bool supported;
  final updates = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get pushes => updates.stream;
  bool paged = false;
  bool withContext = false;
  bool withPost = false;
  bool inserted = false;
  @override
  bool get isOpen => withContext;
  final commands = <String>[];
  String edgeState = 'pending';
  String? sentNick;
  List<String>? scopes;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    commands.add(type);
    if (type == 'ping') {
      return {
        'type': 'pong',
        if (supported) ...{'social_v': 1, 'content_search_v': 1},
        if (withContext) 'message_reply_v': 1,
      };
    }
    expect(fields['session_token'], 'session');
    if (type == 'social_decide') {
      expect(fields['event_id'], 'friend1');
      expect(fields['action'], 'accept');
      edgeState = 'accepted';
      return {'type': 'social_decide_ok', 'state': edgeState};
    }
    if (type == 'social_send') {
      sentNick = fields['nick'];
      expect(fields['request_id'], hasLength(36));
      return {'type': 'social_send_ok'};
    }
    if (type == 'content_search') scopes = fields['scopes'];
    if (type == 'content_search' && withPost) {
      return {
        'type': 'content_search_ok',
        'items': [
          <String, dynamic>{
            'id': 'publication',
            'channel_id': 'channel',
            'nick': 'Kira',
            'kind': 'post',
            'title': 'Наука',
            'snippet': '‹Исследования›',
            'created_at': '2026-12-01T10:00:00Z',
          },
        ],
      };
    }
    if (type == 'post_get') {
      return {
        'type': 'post_get_ok',
        'post': <String, dynamic>{
          'message_id': fields['post_id'],
          'channel_id': fields['channel_id'],
          'kind': 'post',
          'text': 'Полная публикация',
        },
      };
    }
    if (type == 'content_search' && withContext) {
      return {
        'type': 'content_search_ok',
        'items': [
          for (int i = 0; i < 12; i++)
            <String, dynamic>{
              'id': 'hit$i',
              'nick': 'Kira',
              'kind': 'text',
              'dm_id': scopes == null ? 'unlisted' : 'group',
              'snippet': '‹Комнатами› ‹Running›',
              'created_at': '2026-12-01T10:00:00Z',
            },
        ],
      };
    }
    if (type == 'message_context') {
      return {
        'type': 'message_context_ok',
        'messages': [
          <String, dynamic>{
            'message_id': fields['message_id'],
            'dm_id': fields['dm_id'],
            'author_nick': 'Kira',
            'text': 'Полный оригинал',
            'created_at': '2026-12-01T10:00:00Z',
          },
        ],
      };
    }
    if (type == 'social_feed' && paged) {
      final start = fields['cursor'] == null ? 0 : 6;
      return {
        'type': 'social_feed_ok',
        if (start == 0) 'cursor': 'next',
        'items': [
          if (start == 0 && inserted)
            <String, dynamic>{
              'id': 'new',
              'nick': 'Iris',
              'created_at': '2026-12-01T11:00:00Z',
              'kind': 'friend',
              'status': 'pending',
            },
          for (int i = start; i < start + 6; i++)
            <String, dynamic>{
              'id': 'item$i',
              'nick': 'Kira',
              'created_at': '2026-12-01T10:00:${40 - i}Z',
              'kind': 'friend',
              'status': 'accepted',
              'seen': true,
            },
        ],
      };
    }
    return {
      'type': '${type}_ok',
      'items': [
        <String, dynamic>{
          'nick': 'Kira',
          'created_at': '2026-12-01T10:00:00Z',
          if (type == 'social_feed') ...{
            'id': 'friend1',
            'kind': 'friend',
            'status': edgeState,
          } else ...{
            'id': 'message1',
            'kind': 'text',
            'snippet': '‹привет› atlas',
            'dm_id': 'group',
          },
        },
      ],
    };
  }
}

Future<void> _mount(WidgetTester t, _Connection conn, Widget body) async {
  addTearDown(conn.dispose);
  addTearDown(conn.updates.close);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        homeStateProvider.overrideWith(_Home.new),
        connectionProvider.overrideWithValue(conn),
      ],
      child: MaterialApp(
        theme: grchatDark,
        home: Scaffold(body: body),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  for (final supported in [true, false]) {
    testWidgets('narrow feed keeps one accessible header while scrolling '
        '(social_v1=$supported)', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(supported ? 320 : 400, 440);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final conn = _Connection(supported: supported)..paged = true;
      var left = false;
      var searched = false;
      await _mount(
        t,
        conn,
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(2)),
          child: SocialHome(
            onBack: () => left = true,
            onSearch: () => searched = true,
            onPost: (_, _) {},
          ),
        ),
      );
      final header = find.byKey(const ValueKey('social.header'));
      final back = find.byKey(const ValueKey('social.back'));
      final more = find.byKey(const ValueKey('social.more'));
      expect(header, findsOneWidget);
      expect(t.getSize(header).height, lessThanOrEqualTo(64));
      expect(find.text('Лента'), findsOneWidget);
      expect(find.bySemanticsLabel('Ваше пространство'), findsOneWidget);
      final before = t.getRect(header);
      final list = find.byType(ListView);
      final scroll = t.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)).first,
      );
      await t.drag(list, const Offset(0, -350));
      await t.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(0));
      if (supported) {
        conn.updates.add({'type': 'message_new', 'kind': 'post'});
        await t.pumpAndSettle();
        final update = find.byKey(const ValueKey('social.updates'));
        expect(update.hitTestable(), findsOneWidget);
        expect(t.getTopLeft(update).dy, greaterThan(before.bottom));
      }
      expect(t.getRect(header), before);
      expect(back.hitTestable(), findsOneWidget);
      expect(more.hitTestable(), findsOneWidget);
      await t.tap(more);
      await t.pumpAndSettle();
      await t.tap(find.text('Поиск'));
      await t.pumpAndSettle();
      expect(searched, isTrue);
      await t.tap(back);
      await t.pumpAndSettle();
      expect(left, isTrue);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('push keeps paged feed and scroll until user refreshes', (
    t,
  ) async {
    final conn = _Connection()..paged = true;
    await _mount(t, conn, SocialHome(onBack: () {}, onPost: (_, _) {}));
    final more = find.text('Загрузить ещё');
    await t.ensureVisible(more);
    await t.pumpAndSettle();
    await t.tap(more);
    await t.pumpAndSettle();
    final last = find.byKey(const ValueKey('item11'));
    await t.ensureVisible(last);
    await t.pumpAndSettle();
    final position = t.getTopLeft(last);
    conn.updates.add({'type': 'message_new', 'text': 'Hi'});
    await t.pump();
    expect(find.byKey(const ValueKey('social.updates')), findsNothing);
    conn.updates.add({'type': 'message_new', 'text': 'Hi @Ada.'});
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('social.updates')), findsOneWidget);
    expect(t.getTopLeft(last), position);
    expect(conn.commands.where((c) => c == 'social_feed'), hasLength(2));
    conn.inserted = true;
    conn.updates.add({'type': 'social_changed', 'privacy': false});
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(t.getTopLeft(last).dy, closeTo(position.dy, 1));
    expect(conn.commands.where((c) => c == 'social_feed'), hasLength(4));
    expect(find.byKey(const ValueKey('new')), findsOneWidget);
    conn.updates.add({'type': 'member_removed'});
    await t.pump();
    await t.pump();
    expect(last, findsNothing);
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
  });

  testWidgets('Ctrl+K returns to the selected scope and result position', (
    t,
  ) async {
    final conn = _Connection()..withContext = true;
    await _mount(
      t,
      conn,
      Consumer(
        builder: (context, ref, _) => TextButton(
          onPressed: () => showQuickNav(context, ref),
          child: const Text('Ctrl+K'),
        ),
      ),
    );
    await t.tap(find.text('Ctrl+K'));
    await t.pumpAndSettle();
    await t.tap(find.text('Сообщения'));
    await t.pumpAndSettle();
    final input = find.byKey(const ValueKey('search.input'));
    await t.enterText(input, 'Комната run');
    await t.pump();
    await t.tap(find.text('Найти'));
    await t.pumpAndSettle();
    expect(find.text('Переписка'), findsOneWidget);
    await t.tap(find.textContaining('Здесь · '));
    await t.pumpAndSettle();
    expect(conn.scopes, ['d:group']);
    final hit = find.byKey(const ValueKey('hit8'));
    await t.dragUntilVisible(
      hit,
      find.byKey(const ValueKey('search.content.results')),
      const Offset(0, -135),
    );
    await t.ensureVisible(hit);
    await t.pumpAndSettle();
    final before = t.getTopLeft(hit);
    await t.tap(hit);
    await t.pumpAndSettle();
    expect(find.text('Полный оригинал'), findsOneWidget);
    conn.updates.add({'type': 'social_changed', 'privacy': false});
    await t.pump();
    await t.tap(find.byTooltip('Вернуться'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).controller!.text, 'Комната run');
    expect(t.getTopLeft(hit), before);
    expect(conn.commands.where((c) => c == 'content_search'), hasLength(2));
    conn.updates.add({'type': 'social_changed', 'privacy': true});
    await t.pumpAndSettle();
    expect(hit, findsNothing);
  });
  test('folder keys include servers and standalone channels without sharing labels', () {
    final scopes = SearchScope.choices(const HomeData(), (
      items: [
        (
          id: 'test',
          name: 'Private name',
          icon: 0,
          entries: ['d:peer', 'server:group', 'channel:news'],
        ),
      ],
      selected: 0,
      system: SystemCollection.all,
    ));
    expect(scopes.last.keys, ['d:peer', 'server:group', 'c:news']);
  });

  testWidgets(
    'friend request changes the rendered state only after the server response',
    (t) async {
      final conn = _Connection();
      await _mount(t, conn, SocialHome(onBack: () {}, onPost: (_, _) {}));
      expect(find.text('Принять'), findsOneWidget);
      await t.tap(find.text('Принять'));
      await t.pumpAndSettle();
      expect(find.text('В друзьях'), findsOneWidget);
      expect(find.text('Принять'), findsNothing);
      await t.tap(find.byKey(const ValueKey('social.more')));
      await t.pumpAndSettle();
      await t.tap(find.text('Пригласить'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '@Vera');
      await t.tap(find.text('Отправить'));
      await t.pumpAndSettle();
      expect(conn.sentNick, 'Vera');
    },
  );

  testWidgets('search switches between all and current conversation', (
    t,
  ) async {
    final conn = _Connection();
    await _mount(
      t,
      conn,
      UniversalSearchPage(recentKeys: const [], onBack: () {}),
    );
    await t.tap(find.text('Сообщения'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('search.input')), 'Привет');
    await t.pump();
    await t.tap(find.text('Найти'));
    await t.pumpAndSettle();
    expect(find.text('@Kira'), findsOneWidget);
    expect(conn.scopes, isNull);
    await t.tap(find.textContaining('Здесь · '));
    await t.pumpAndSettle();
    expect(conn.scopes, ['d:group']);
    await t.enterText(
      find.byKey(const ValueKey('search.input')),
      'Новый запрос',
    );
    await t.pumpAndSettle();
    expect(find.text('@Kira'), findsNothing);
  });

  testWidgets('unsubscribe closes the active search preview', (t) async {
    final conn = _Connection()..withPost = true;
    await _mount(
      t,
      conn,
      UniversalSearchPage(recentKeys: const [], onBack: () {}),
    );
    await t.tap(find.text('Сообщения'));
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(const ValueKey('search.input')),
      'Исследования',
    );
    await t.pump();
    await t.tap(find.text('Найти'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('publication')));
    await t.pumpAndSettle();
    expect(find.text('Полная публикация'), findsOneWidget);
    conn.updates.add({'type': 'subscription_removed', 'channel_id': 'channel'});
    await t.pumpAndSettle();
    expect(find.text('Полная публикация'), findsNothing);
    expect(find.byKey(const ValueKey('publication')), findsNothing);
  });

  testWidgets('old server never receives a social command', (t) async {
    final conn = _Connection(supported: false);
    await _mount(t, conn, SocialHome(onBack: () {}, onPost: (_, _) {}));
    expect(find.text('Пригласить'), findsNothing);
    expect(conn.commands, isNot(contains('social_feed')));
  });
}

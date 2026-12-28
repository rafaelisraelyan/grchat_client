import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/social_notifications.dart';
import 'package:grchat_client/src/chat/widgets/social_notification_center.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Map = Map<String, dynamic>;

_Map _row(
  String id, {
  String kind = 'friend',
  String state = 'pending',
  bool outgoing = false,
  bool seen = false,
  String? source,
}) => {
  'id': id,
  'kind': kind,
  'status': state,
  'created_at': '2026-01-03T02:01:00Z',
  'nick': 'user-$id',
  'outgoing': outgoing,
  'seen': seen,
  'target_id': ?source,
};
bool _pending(_Map row) =>
    row['status'] == 'pending' && row['outgoing'] != true;

class _Wire extends GrchatConnection {
  final rows = <_Map>[];
  final calls = <(String, _Map)>[];
  final statusEvents = StreamController<ConnStatus>.broadcast(sync: true);
  final updates = StreamController<_Map>.broadcast(sync: true);
  bool social = true, modern = true, moreLegacy = false, fail = false;
  int? total;
  int generation = 1;
  Completer<void>? decide;

  @override
  int get socketGeneration => generation;
  @override
  bool get isOpen => true;
  @override
  Stream<_Map> get pushes => updates.stream;
  @override
  Stream<ConnStatus> get status => statusEvents.stream;

  List<_Map> sent(String cmd) => [
    for (final call in calls)
      if (call.$1 == cmd) call.$2,
  ];

  @override
  Future<_Map> request(
    String type, {
    String? reqId,
    _Map fields = const {},
  }) async {
    calls.add((type, fields));
    if (type == 'ping') {
      return {
        'type': 'pong',
        if (social) 'social_v': 1,
        if (social && modern) 'social_notifications_v': 1,
      };
    }
    expect(fields['session_token'], anyOf('a', 'b'));
    if (fail) return {'type': 'error', 'code': 'RATE_LIMITED'};
    final pending = rows.where(_pending);
    final items = rows.where((item) => !_pending(item));
    if (type == 'social_notifications') {
      expect(modern, isTrue);
      final history = fields['view'] == 'history';
      return {
        'type': 'social_notifications_ok',
        'pending_count': total ?? pending.length,
        'unread_count': total ?? pending.where((r) => r['seen'] != true).length,
        'items': [
          for (final row in history ? items : pending) {...row},
        ],
      };
    }
    if (type == 'social_feed') {
      expect(modern, isFalse);
      final friends = fields['filter'] == 'friends';
      expect(fields['filter'], anyOf('friends', 'invitations'));
      if (fields['cursor'] != null) {
        expect(fields['cursor'], 'friends-next');
        moreLegacy = false;
        return {
          'type': 'social_feed_ok',
          'items': [_row('later')],
        };
      }
      return {
        'type': 'social_feed_ok',
        if (moreLegacy && friends) 'cursor': 'friends-next',
        'items': [
          for (final r in rows)
            if ((r['kind'] == 'friend') == friends) {...r},
        ],
      };
    }
    final row = rows.singleWhere((r) => r['id'] == fields['event_id']);
    if (type == 'social_read') {
      expect(fields.containsKey('event_stamp'), modern);
      row['seen'] = true;
      return {'type': 'social_read_ok'};
    }
    if (type == 'social_decide') {
      await decide?.future;
      row['status'] = switch (fields['action']) {
        'accept' => 'accepted',
        'decline' => 'declined',
        'revoke' => 'revoked',
        'remove' => 'removed',
        _ => throw StateError('unknown decision'),
      };
      if (row['status'] == 'accepted' && row['kind'] == 'group') {
        row['target_id'] = 'room';
      }
      return {'type': 'social_decide_ok', 'state': row['status']};
    }
    throw StateError('Unsupported $type');
  }

  @override
  Future<void> dispose() async {
    await statusEvents.close();
    await updates.close();
    await super.dispose();
  }
}

class _Home extends HomeState {
  int refreshes = 0;
  @override
  HomeData build() => HomeData(
    loading: false,
    communities: [
      Community(
        id: 'server',
        name: 'Тестовый сервер',
        role: 'member',
        channels: [],
      ),
    ],
    dms: [
      DmThread(
        id: 'room',
        isGroup: true,
        members: [DmMember(userId: 'user', nick: 'Лена')],
      ),
      DmThread(
        id: 'dm',
        isGroup: false,
        members: [DmMember(userId: 'user', nick: 'Никита')],
      ),
    ],
  );
  @override
  Future<void> refresh() async {
    refreshes++;
  }

  void revoke() => state = const HomeData(loading: false);
}

Finder _find(String id) => find.byKey(ValueKey<String>('social.center.$id'));

Future<void> _tap(WidgetTester t, String id) async {
  final control = _find(id);
  expect(control, findsOneWidget);
  await Scrollable.ensureVisible(t.element(control), alignment: .5);
  await t.pump();
  expect(control.hitTestable(), findsOneWidget);
  await t.tap(control);
  await t.pumpAndSettle();
}

class _Harness {
  _Harness(this.t);
  final WidgetTester t;
  final wire = _Wire();
  final home = _Home();
  late final ProviderContainer app;
  final sources = <DiscoveryItem>[];
  bool closedBeforeSource = false;
  Future<void> mount({
    double scale = 1,
    Size size = const Size(1280, 720),
    bool dark = true,
    bool onSource = true,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    app = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(wire),
        homeStateProvider.overrideWith(() => home),
      ],
    );
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'a', nick: 'Ada', token: 'a'));
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: app,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark ? GrchatTheme.defaultTheme.darkTheme : grchatLight,
          builder: (_, child) => MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SocialNotificationBell(
                    onSource: onSource
                        ? (item) {
                            closedBeforeSource = _find('panel')
                                .evaluate()
                                .isEmpty;
                            sources.add(item);
                          }
                        : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> refresh() async {
    await app.read(socialNotificationsProvider.notifier).refresh();
    await t.pumpAndSettle();
  }

  Future<void> close() async {
    await t.pumpWidget(const SizedBox.shrink());
    app.dispose();
    await wire.dispose();
    await t.pump();
  }
}

void _scenario(String name, Future<void> Function(_Harness) work) {
  testWidgets(name, (tester) async {
    final h = _Harness(tester);
    try {
      await work(h);
      expect(tester.takeException(), isNull);
    } finally {
      await h.close();
    }
  });
}

void main() {
  for (final size in const [
    Size(400, 600),
    Size(1280, 720),
    Size(1920, 1080),
  ]) {
    for (final dark in [true, false]) {
      for (final scale in [1.0, 2.0]) {
        _scenario(
          'panel $size dark=$dark scale=$scale sees each kind once and returns focus',
          (h) async {
            final t = h.t;
            h.wire.rows.addAll([
              _row('g', kind: 'group'),
              _row('f'),
              _row('s', kind: 'community'),
            ]);
            await h.mount(size: size, scale: scale, dark: dark);
            expect(find.text('3'), findsOneWidget);
            expect(find.text('Принять'), findsNothing);
            expect(
              t.getSize(_find('bell')).shortestSide,
              greaterThanOrEqualTo(44),
            );
            await _tap(t, 'bell');
            final rect = t.getRect(_find('panel'));
            if (size.width < 560) {
              expect(rect.width, size.width);
            } else {
              expect(rect.width / size.width, inInclusiveRange(.25, .84));
            }
            for (final name in ['close', 'history']) {
              expect(
                t.getSize(_find(name)).shortestSide,
                greaterThanOrEqualTo(44),
              );
              expect(_find(name).hitTestable(), findsOneWidget);
            }
            expect(find.text('Запрос дружбы'), findsOneWidget);
            expect(_find('source.g'), findsNothing);
            expect(_find('source.s'), findsNothing);
            expect(
              t.getSize(_find('accept.f')).shortestSide,
              greaterThanOrEqualTo(44),
            );
            await t.sendKeyEvent(LogicalKeyboardKey.escape);
            await t.pumpAndSettle();
            expect(_find('panel'), findsNothing);
            expect(
              t.widget<IconButton>(_find('bell')).focusNode!.hasFocus,
              isTrue,
            );
            expect(h.wire.sent('social_read'), isEmpty);
          },
        );
      }
    }
  }

  _scenario(
    'the bell uses the 999+ cap and keeps its pill within one hit target',
    (h) async {
      h.wire.total = 999;
      await h.mount(scale: 2, size: const Size(400, 600));
      expect(find.text('999'), findsOneWidget);
      expect(_find('badge').hitTestable(), findsNothing);
      h.wire.total = 1000;
      await h.refresh();
      expect(find.text('999+'), findsOneWidget);
      expect(find.text('1000'), findsNothing);
      final focused = h.t.getSemantics(_find('bell')).getSemanticsData();
      expect(focused.value, contains('Непрочитанных 1000'));
      expect(focused.tooltip, 'Уведомления');
      h.wire.total = 500000;
      await h.refresh();
      expect(find.text('999+'), findsOneWidget);
      expect(find.text('999++'), findsNothing);
      final icon = h.t.getRect(find.byIcon(Icons.notifications_none_rounded));
      expect(icon.overlaps(h.t.getRect(_find('badge'))), isFalse);
      final hit = h.t.getRect(_find('bell'));
      final badge = h.t.getRect(_find('badge'));
      expect(hit.contains(badge.center), isTrue);
      await h.t.tapAt(badge.center);
      await h.t.pumpAndSettle();
      expect(_find('panel'), findsOneWidget);
    },
  );

  _scenario(
    'read keeps the decision pending and accepting once updates a group',
    (h) async {
      final t = h.t;
      h.wire.rows.add(_row('invite', kind: 'group'));
      await h.mount();
      await _tap(t, 'bell');
      await _tap(t, 'read.invite');
      expect(_find('accept.invite'), findsOneWidget);
      expect(_find('read.invite'), findsNothing);
      expect(_find('pending'), findsOneWidget);
      expect(
        h.wire.sent('social_read').single['event_stamp'],
        h.wire.rows.single['created_at'],
      );
      final gate = h.wire.decide = Completer<void>();
      await t.tap(_find('accept.invite'));
      await t.pump();
      await t.tap(_find('accept.invite'));
      await t.pump();
      expect(h.wire.sent('social_decide'), hasLength(1));
      expect(
        t.widget<OutlinedButton>(_find('decline.invite')).onPressed,
        isNull,
      );
      gate.complete();
      await t.pumpAndSettle();
      expect(h.home.refreshes, 1);
      expect(_find('pending'), findsNothing);
      expect(find.text('Нет ожидающих запросов'), findsOneWidget);
      expect(h.sources, isEmpty);
      await _tap(t, 'history');
      await _tap(t, 'source.invite');
      expect(h.sources.single.targetId, 'room');
      expect(h.closedBeforeSource, isTrue);
    },
  );

  _scenario(
    'social_v only uses old filters, exact totals after both tails and no fake archive',
    (h) async {
      h.wire.modern = false;
      h.wire.moreLegacy = true;
      h.wire.rows.addAll([
        _row('in'),
        _row('out', kind: 'community', outgoing: true),
        _row('known', state: 'accepted'),
      ]);
      await h.mount();
      expect(find.text('1+'), findsOneWidget);
      await _tap(h.t, 'bell');
      await _tap(h.t, 'more');
      expect(find.text('2'), findsOneWidget);
      await _tap(h.t, 'read.in');
      expect(
        h.wire.sent('social_read').single.containsKey('event_stamp'),
        isFalse,
      );
      await _tap(h.t, 'history');
      expect(find.text('Связи'), findsOneWidget);
      expect(find.textContaining('без архива решений'), findsOneWidget);
      expect(_find('source.out'), findsNothing);
      await _tap(h.t, 'revoke.out');
      expect(h.wire.sent('social_decide').single['action'], 'revoke');
      expect(h.wire.sent('social_notifications'), isEmpty);
      expect(
        h.wire.sent('social_feed').map((e) => e['filter']),
        everyElement(anyOf('friends', 'invitations')),
      );
    },
  );

  _scenario(
    'cancel friendship removal, then explicitly confirm without duplicate controls',
    (h) async {
      h.wire.rows.add(_row('f', state: 'accepted', seen: true));
      await h.mount();
      await _tap(h.t, 'bell');
      await _tap(h.t, 'history');
      await _tap(h.t, 'remove.f');
      expect(find.text('Удалить @user-f из друзей?'), findsOneWidget);
      await h.t.tap(find.text('Отмена'));
      await h.t.pumpAndSettle();
      expect(h.wire.sent('social_decide'), isEmpty);
      await _tap(h.t, 'remove.f');
      await _tap(h.t, 'remove.f');
      expect(h.wire.sent('social_decide').single['action'], 'remove');
      expect(_find('remove.f'), findsNothing);
      expect(find.textContaining('Дружба завершена'), findsOneWidget);
    },
  );

  for (final failure in [
    'logout',
    'account',
    'membership',
    'connection',
    'generation',
  ]) {
    _scenario('close before source, no navigation after $failure', (h) async {
      final t = h.t;
      h.wire.rows.add(
        _row(
          'accepted',
          kind: 'community',
          state: 'accepted',
          source: 'server',
        ),
      );
      await h.mount();
      await _tap(t, 'bell');
      await _tap(t, 'history');
      expect(find.textContaining('Тестовый сервер'), findsOneWidget);
      await t.tap(_find('source.accepted'));
      switch (failure) {
        case 'logout':
          h.app.read(sessionProvider.notifier).set(null);
        case 'account':
          h.app
              .read(sessionProvider.notifier)
              .set(Session(userId: 'b', nick: 'Other', token: 'b'));
        case 'membership':
          h.home.revoke();
        case 'connection':
          h.wire.statusEvents.add(ConnStatus.offline);
        case 'generation':
          h.wire.generation++;
      }
      await t.pumpAndSettle();
      expect(_find('panel'), findsNothing);
      expect(h.sources, isEmpty);
    });
  }

  _scenario(
    'a visible panel closes on account change and old rows cannot flash in the next scope',
    (h) async {
      h.wire.rows.add(_row('previous'));
      await h.mount();
      await _tap(h.t, 'bell');
      expect(find.textContaining('user-previous'), findsOneWidget);
      h.wire.rows.clear();
      h.app
          .read(sessionProvider.notifier)
          .set(Session(userId: 'b', nick: 'Bee', token: 'b'));
      await h.t.pump();
      expect(find.textContaining('user-previous'), findsNothing);
      await h.t.pumpAndSettle();
      expect(_find('panel'), findsNothing);
      await _tap(h.t, 'bell');
      expect(find.text('Нет ожидающих запросов'), findsOneWidget);
      expect(h.wire.sent('social_notifications').last['session_token'], 'b');
    },
  );

  _scenario(
    'history hides sources without actual membership, prevents DM navigation and marks expiry',
    (h) async {
      h.wire.rows.addAll([
        _row('ended', kind: 'community', state: 'expired'),
        _row('private', kind: 'group', state: 'joined', source: 'dm'),
        _row('gone', kind: 'community', state: 'accepted', source: 'gone'),
      ]);
      await h.mount();
      await _tap(h.t, 'bell');
      await _tap(h.t, 'history');
      expect(find.textContaining('Срок истёк'), findsOneWidget);
      expect(find.text('Открыть источник'), findsNothing);
      expect(find.text('Принять'), findsNothing);
      expect(find.text('Отклонить'), findsNothing);
      expect(h.sources, isEmpty);
    },
  );

  _scenario('callback is optional even for a visible group', (h) async {
    h.wire.rows.add(
      _row('joined', kind: 'group', state: 'accepted', source: 'room'),
    );
    await h.mount(onSource: false);
    await _tap(h.t, 'bell');
    await _tap(h.t, 'history');
    expect(find.text('Открыть источник'), findsNothing);
  });

  _scenario(
    'error and offline preserve the last valid snapshot and permit an explicit refresh',
    (h) async {
      h.wire.rows.add(_row('request'));
      await h.mount();
      await _tap(h.t, 'bell');
      h.wire.fail = true;
      await _tap(h.t, 'decline.request');
      expect(_find('item.request'), findsOneWidget);
      expect(_find('retry'), findsOneWidget);
      expect(find.text('Нет ожидающих запросов'), findsNothing);
      h.wire.statusEvents.add(ConnStatus.offline);
      await h.t.pumpAndSettle();
      expect(
        h.t.widget<FilledButton>(_find('accept.request')).onPressed,
        isNull,
      );
      h.wire.statusEvents.add(ConnStatus.connected);
      await h.t.pumpAndSettle();
      h.wire.fail = false;
      await _tap(h.t, 'retry');
      expect(_find('retry'), findsNothing);
      expect(h.wire.sent('social_decide'), hasLength(1));
      await _tap(h.t, 'decline.request');
      expect(h.wire.sent('social_decide'), hasLength(2));
      expect(find.text('Нет ожидающих запросов'), findsOneWidget);
      await _tap(h.t, 'close');
      expect(_find('panel'), findsNothing);
    },
  );

  _scenario(
    'history and close controls stay reachable while scrolling at 200 percent',
    (h) async {
      h.wire.rows.addAll([
        for (var i = 0; i < 15; i++) _row('f$i'),
        {..._row('last', kind: 'group'), 'expires_at': '2031-02-05T05:30:00Z'},
      ]);
      await h.mount(size: const Size(400, 600), scale: 2);
      await _tap(h.t, 'bell');
      final fixed = h.t.getRect(_find('history'));
      await h.t.scrollUntilVisible(_find('decline.last'), 400);
      await h.t.pumpAndSettle();
      expect(h.t.getRect(_find('history')), fixed);
      expect(_find('close').hitTestable(), findsOneWidget);
      expect(find.textContaining('до '), findsOneWidget);
      await _tap(h.t, 'decline.last');
      expect(h.wire.sent('social_decide').single['event_id'], 'last');
    },
  );

  _scenario('offline before opening disables unavailable actions', (h) async {
    h.wire.rows.add(_row('f'));
    await h.mount();
    h.wire.statusEvents.add(ConnStatus.offline);
    await h.t.pumpAndSettle();
    await _tap(h.t, 'bell');
    expect(h.t.widget<FilledButton>(_find('accept.f')).onPressed, isNull);
    expect(h.t.widget<TextButton>(_find('retry')).onPressed, isNull);
    expect(h.wire.sent('social_decide'), isEmpty);
  });

  _scenario('a newer decision on another device supersedes the confirmation', (
    h,
  ) async {
    h.wire.rows.add(_row('f'));
    await h.mount();
    await _tap(h.t, 'bell');
    await _tap(h.t, 'accept.f');
    expect(find.text('Теперь вы друзья'), findsOneWidget);
    h.wire.rows.single['status'] = 'removed';
    h.wire.updates.add({'type': 'social_changed', 'privacy': false});
    await h.t.pump(const Duration(milliseconds: 200));
    await h.t.pumpAndSettle();
    expect(find.text('Теперь вы друзья'), findsNothing);
    await _tap(h.t, 'history');
    expect(find.textContaining('Дружба завершена'), findsOneWidget);
    expect(_find('remove.f'), findsNothing);
  });

  _scenario('no center or requests on an unsupported server', (h) async {
    h.wire.social = false;
    await h.mount();
    expect(_find('bell'), findsNothing);
    expect(h.wire.sent('social_notifications'), isEmpty);
    expect(h.wire.sent('social_feed'), isEmpty);
  });
}

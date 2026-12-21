import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/context_sidebar.dart';
import 'package:grchat_client/src/notify/notify.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo_data.dart';

typedef _Json = Map<String, dynamic>;

class _Wire extends DemoConnection {
  final incoming = StreamController<_Json>.broadcast();
  Completer<_Json>? pending;
  Completer<_Json>? pendingChannels;
  bool revoked = false;
  bool legacy = false;
  bool reject = false;
  int dmLists = 0;

  @override
  Stream<_Json> get pushes => incoming.stream;

  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    if (type == 'list_my_channels') {
      final blocked = pendingChannels;
      pendingChannels = null;
      if (blocked != null) return blocked.future;
      if (revoked) return {'channels': []};
    }
    if (type == 'dm_list') {
      dmLists++;
      if (legacy) {
        return {
          'dms': [
            {
              'dm_id': 'older',
              'last_message': {'text': 'legacy', 'created_at': 'invalid'},
            },
            {'dm_id': 'empty'},
          ],
        };
      }
      final blocked = pending;
      pending = null;
      if (blocked != null) return blocked.future;
    }
    if (type == 'dm_pin' && reject) {
      return {'type': 'error', 'code': 'FORBIDDEN'};
    }
    return super.request(type, reqId: reqId, fields: fields);
  }

  @override
  Future<void> dispose() async {
    await incoming.close();
    await super.dispose();
  }
}

class _Toasts extends Fake implements NotifyBackend {
  final tags = <String>[];
  @override
  bool get supported => true;
  @override
  void showMessage({
    required String tag,
    required String title,
    required String body,
    NotifyTap? onTap,
  }) {
    tags.add(tag);
  }
}

void main() {
  final session = Session(
    userId: DemoConnection.selfId,
    nick: DemoConnection.selfName,
    token: 'fixture',
  );

  test('DM metadata tolerates legacy, specifies author and sorts pins before recency', () async {
    final wire = _Wire();
    addTearDown(wire.dispose);
    final repo = ChatRepository(wire, session);
    final dms = await repo.dmList();
    expect(dms.map((d) => d.id), ['lena', 'sasha', 'team']);
    expect(dms.first.pinned, isTrue);
    expect(dms[1].muted, isTrue);
    expect(dms.last.lastMessageId, 'team1');
    expect(dms.last.preview(session.userId), startsWith('Антон: '));
    await repo.pinDm('lena', false);
    expect((await repo.dmList()).first.id, 'sasha');
    wire.reject = true;
    await expectLater(
      repo.pinDm('team', true),
      throwsA(isA<GrchatException>()),
    );
    expect((await repo.dmList()).last.pinned, isFalse);
    wire.legacy = true;
    final legacy = await repo.dmList();
    expect(legacy.map((d) => d.id), ['older', 'empty']);
    final old = legacy.singleWhere((d) => d.id == 'older');
    expect(old.lastAt, isNull);
    expect(old.muted, isNull);
    expect(old.pinned, isFalse);
    expect(old.preview(session.userId), 'legacy');
  });

  test('Calendar boundaries, time zones and empty media bodies', () {
    final now = DateTime(2026, 1, 1, 8, 3);
    expect(dmTimeLabel(now.toUtc(), now), '08:03');
    expect(dmTimeLabel(DateTime(2025, 12, 31, 23), now), 'Вчера');
    expect(dmTimeLabel(DateTime(2025, 12, 10), now), '10.12.25');
    expect(dmTimeLabel(now, DateTime(2026, 2)), '01.01');
    for (final (kind, label) in [
      ('voice_message', 'Голосовое сообщение'),
      ('video_note', 'Видеокружок'),
      ('text', 'Вложение'),
    ]) {
      final dm = DmThread(
        id: 'd',
        isGroup: false,
        members: [],
        lastAuthorId: 'me',
        lastKind: kind,
        hasAttachments: true,
      );
      expect(dm.preview('me'), 'Вы: $label');
    }
  });

  testWidgets('a burst of messages updates one preview without delaying pins', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final wire = _Wire();
    final c = ProviderContainer(
      overrides: [connectionProvider.overrideWithValue(wire)],
    );
    try {
      c.read(sessionProvider.notifier).set(session);
      final home = c.read(homeStateProvider.notifier);
      await home.init();
      await t.pump(const Duration(seconds: 1));
      final initial = wire.dmLists;
      void message(int id) => wire.incoming.add({
        'type': 'message_new',
        'message_id': 'preview-$id',
        'dm_id': 'sasha',
        'author_id': session.userId,
        'author_nick': session.nick,
        'text': 'message',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      for (var i = 0; i < 8; i++) {
        message(i);
      }
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      expect(wire.dmLists, initial);
      message(8);
      await t.pump(const Duration(milliseconds: 50));
      expect(wire.dmLists, initial + 1);
      message(9);
      wire.incoming.add({'type': 'dms_changed'});
      await t.pump();
      expect(wire.dmLists, initial + 2);
      await t.pump(const Duration(milliseconds: 400));
      expect(wire.dmLists, initial + 2);
      message(10);
      await t.pump();
      c.read(sessionProvider.notifier).set(null);
      await t.pump(const Duration(milliseconds: 400));
      expect(wire.dmLists, initial + 2);
    } finally {
      c.dispose();
      await wire.dispose();
    }
  });

  testWidgets(
    'Other session changes converge, stale lists lose and mute gates the notification backend',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      const window = MethodChannel('window_manager');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        window,
        (call) async => call.method == 'isFocused' ? false : null,
      );
      final wire = _Wire();
      final backend = _Toasts();
      final c = ProviderContainer(
        overrides: [
          connectionProvider.overrideWithValue(wire),
          notifyBackendProvider.overrideWithValue(backend),
        ],
      );
      try {
        c.read(sessionProvider.notifier).set(session);
        final home = c.read(homeStateProvider.notifier);
        await home.init();
        await t.pump(const Duration(seconds: 1));
        final current = c.read(homeStateProvider).scope?.key;
        expect(current, 'c:main');
        final stale = wire.pending = Completer<_Json>();
        final first = home.refreshDms();
        await t.pump();
        final other = ChatRepository(wire, session);
        await other.pinDm('lena', false);
        wire.incoming.add({'type': 'dms_changed'});
        await t.pump();
        stale.complete({'dms': []});
        await first;
        expect(c.read(homeStateProvider).dms.first.id, 'sasha');
        await home.setDmPinned('lena', true);
        expect(c.read(homeStateProvider).dms.first.id, 'lena');
        Future<void> message(String id) async {
          wire.incoming.add({
            'type': 'message_new',
            'message_id': id,
            'dm_id': 'sasha',
            'author_nick': 'Саша',
            'author_id': 'sasha',
            'text': 'Привет',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          });
          await t.pump();
        }

        await message('1');
        expect(backend.tags, isEmpty);
        expect(home.muted('d:sasha'), isTrue);
        await other.notifications(['d:sasha'], muted: false);
        wire.incoming.add({'type': 'notifications_changed'});
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(home.muted('d:sasha'), isFalse);
        await message('2');
        await t.pumpAndSettle();
        expect(backend.tags, ['chat:d:sasha']);
        await home.setMuted('d:sasha', true);
        await message('3');
        expect(backend.tags, ['chat:d:sasha']);
        expect(c.read(homeStateProvider).scope?.key, current);
      } finally {
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(window, null);
        c.dispose();
        await wire.dispose();
      }
    },
  );

  testWidgets('revocation survives a concurrent event for another channel', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final wire = _Wire();
    final container = ProviderContainer(
      overrides: [connectionProvider.overrideWithValue(wire)],
    );
    try {
      container.read(sessionProvider.notifier).set(session);
      final state = container.read(homeStateProvider.notifier);
      await state.init();
      final channel = container.read(homeStateProvider).myChannels.single;
      await state.selectStandaloneChannel(channel);
      final old = await wire.request('list_my_channels');
      final pending = wire.pendingChannels = Completer<_Json>();
      final first = state.refreshOwnership(channelId: channel.id);
      await tester.pump();
      wire.revoked = true;
      await state.refreshOwnership(channelId: 'other');
      pending.complete(old);
      await first;
      expect(container.read(homeStateProvider).scope, isNull);
      expect(container.read(homeStateProvider).myChannels, isEmpty);
    } finally {
      container.dispose();
      await wire.dispose();
    }
  });

  testWidgets('DM menu via keyboard, pointer and touch never opens the chat', (
    t,
  ) async {
    final actions = <String>[];
    final thread = DmThread(
      id: 'dm',
      isGroup: true,
      members: [DmMember(userId: 'u', nick: 'Длинное имя участника')],
      lastAt: DateTime.now(),
      pinned: true,
      lastText: 'Первая строка\nВторая строка',
    );
    for (final scale in [2.0, 1.0]) {
      await t.pumpWidget(
        MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: SizedBox(
                width: 220,
                child: DmRow(
                  thread: thread,
                  myId: 'me',
                  selected: false,
                  muted: true,
                  unread: 103,
                  onTap: () => actions.add('open'),
                  onPin: () => actions.add('pin'),
                  onMute: () => actions.add('mute'),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('103'), findsOneWidget);
      expect(find.text('Первая строка Вторая строка'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    await t.tap(find.text('Открепить чат'));
    await t.pumpAndSettle();
    await t.tapAt(t.getCenter(find.byType(DmRow)), buttons: 2);
    await t.pumpAndSettle();
    await t.tap(find.text('Включить уведомления'));
    await t.pumpAndSettle();
    await t.longPress(find.byType(DmRow));
    await t.pumpAndSettle();
    expect(find.text('Открепить чат'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(actions, ['pin', 'mute']);
  });
}

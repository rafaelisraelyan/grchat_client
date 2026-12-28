import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/history_motion.dart';
import 'package:grchat_client/src/chat/widgets/social_home.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/redesign_demo_data.dart';

class _Peer extends DemoConnection {
  final events = StreamController<Map<String, dynamic>>.broadcast();
  final commands = <String>[];
  bool stale = false;
  bool denied = false;
  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    commands.add(type);
    if (type == 'post_get' && denied) {
      return {'type': 'error', 'code': 'NO_PERMISSION'};
    }
    final answer = await super.request(type, reqId: reqId, fields: fields);
    if (type == 'post_get' && stale) {
      return {
        ...answer,
        'post': <String, dynamic>{
          ...answer['post'] as Map<String, dynamic>,
          'text': 'Изменённый текст',
        },
      };
    }
    return answer;
  }

  int calls(String command) => commands.where((v) => v == command).length;
}

class _Account extends SessionState {
  @override
  Session build() => Session(
    userId: DemoConnection.selfId,
    nick: DemoConnection.selfName,
    token: 'demo',
  );
}

class _Home extends HomeState {
  @override
  HomeData build() => HomeData(
    myChannels: [
      Channel(id: 'journal', name: 'Полевой журнал', type: 'broadcast'),
    ],
    loading: false,
  );
}

Finder _key(String name) => find.byKey(ValueKey(name));

Future<_Peer> _mount(
  WidgetTester t, {
  double width = 700,
  double text = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 760);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final peer = _Peer();
  addTearDown(peer.dispose);
  addTearDown(peer.events.close);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        connectionProvider.overrideWithValue(peer),
        sessionProvider.overrideWith(_Account.new),
        homeStateProvider.overrideWith(_Home.new),
      ],
      child: MaterialApp(
        theme: grchatDark,
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 760),
              textScaler: TextScaler.linear(text),
            ),
            child: SocialHome(onBack: () {}, onPost: (_, _) {}),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return peer;
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  for (final compact in [false, true]) {
    testWidgets(
      'confirmed deletion fades a visible publication, revocation cancels it compact=$compact',
      (t) async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final peer = await _mount(t);
        if (compact) await _tap(t, _key('social.density'));
        final stage = t.state<HistoryMotionState>(find.byType(HistoryMotion));
        const deletion = {'type': 'message_deleted', 'message_id': 'post2'};
        peer.events.add({'type': 'message_deleted', 'message_id': 'unknown'});
        await t.pump();
        expect(stage.imageCount, 0);
        peer.events.add(deletion);
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        expect(_key('social.post.post2'), findsNothing);
        expect(_key('social.post.post1'), findsOneWidget);
        expect(_key('social.updates'), findsNothing);
        expect(stage.imageCount, 1);
        expect(stage.particleCount, inInclusiveRange(1, 4600));
        peer.events.add(deletion);
        await t.pump();
        expect(stage.imageCount, 1);
        peer.denied = true;
        peer.events.add({'type': 'member_removed'});
        await t.pump();
        expect(stage.imageCount, 0);
        expect(stage.particleCount, 0);
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(_key('social.post.post1'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final size in [(700.0, 1.0), (320.0, 2.0)]) {
    testWidgets('one publication stream for both densities $size', (t) async {
      final p = await _mount(t, width: size.$1, text: size.$2);
      expect(find.text('Принять'), findsNothing);
      expect(_key('social.post.post2'), findsOneWidget);
      final before = p.calls('post_get');
      expect(before, 2);
      await _tap(t, _key('social.density'));
      expect(find.byTooltip('Развернуть публикации'), findsOneWidget);
      await _tap(t, _key('social.density'));
      expect(p.calls('post_get'), before);
      expect(p.calls('social_publications'), 1);
      await _tap(t, _key('social.center.bell'));
      expect(find.text('Принять'), findsWidgets);
      await _tap(t, _key('social.center.close'));
      await _tap(t, _key('social.mode.friends'));
      expect(_key('social.post.post2'), findsOneWidget);
      expect(_key('social.post.post1'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('a revoked publication leaves no old card or source picker', (
    t,
  ) async {
    final p = await _mount(t);
    await _tap(t, find.byTooltip('Переслать').first);
    expect(_key('dest.saved'), findsOneWidget);
    p.denied = true;
    p.events.add({'type': 'member_removed'});
    await t.pump();
    await t.pumpAndSettle();
    expect(_key('dest.saved'), findsNothing);
    expect(_key('social.post.post2'), findsNothing);
    expect(p.calls('message_forward'), 0);
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(_key('social.post.post2'), findsNothing);
    expect(find.text('Публикация недоступна'), findsWidgets);
  });
  testWidgets('stale preview cannot be forwarded or directly saved', (t) async {
    final p = await _mount(t)
      ..stale = true;
    for (final action in ['Переслать', 'В избранное']) {
      final before = p.calls('post_get');
      final button = find.descendant(
        of: _key('social.post.post2'),
        matching: find.byTooltip(action),
      );
      await _tap(t, button);
      expect(p.calls('post_get'), before + 1, reason: action);
      await t.pumpAndSettle();
      expect(_key('dest.saved'), findsNothing);
      expect(p.calls('message_forward'), 0);
      expect(p.calls('saved_open'), 0);
    }
    expect(p.calls('post_get'), 4);
  });
}

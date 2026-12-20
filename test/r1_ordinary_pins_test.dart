import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/chat/widgets/ordinary_pins.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

final _scope = DmScope(DmThread(id: 'chat', isGroup: false, members: []), 'me');

class _Home extends HomeState {
  @override
  HomeData build() => HomeData(scope: _scope, loading: false);
}

class _Account extends SessionState {
  @override
  Session build() => Session(userId: 'me', nick: 'Лена', token: 'fixture');
}

class _Connection extends GrchatConnection {
  final events = StreamController<Map<String, dynamic>>.broadcast();
  final requests = <String>[];
  final pins = <Map<String, dynamic>>[
    for (final id in ['new', 'old'])
      {
        'dm_id': 'chat',
        'message_id': id,
        'author_nick': 'Длинное имя участника',
        'text': id == 'new'
            ? 'План встречи на выходных и вопросы для обсуждения'
            : 'Маршрут',
      },
  ];
  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    requests.add(type);
    expect(fields['dm_id'], 'chat');
    if (type == 'message_pin') {
      expect(fields['pinned'], false);
      pins.removeWhere((m) => m['message_id'] == fields['message_id']);
    }
    return {
      'type': 'message_pins',
      'dm_id': 'chat',
      'can_pin': true,
      'pins': pins,
    };
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

void main() {
  test('only a server projected author survives a reaction, legacy source links fail closed', () {
    final fields = <String, dynamic>{
      'author_id': 'anna',
      'author_nick': 'Анна',
    };
    final action = MessageActionState.fromJson({
      'forwarded': true,
      'forward_origin': fields,
    });
    expect(action.origin?.authorId, 'anna');
    expect(
      action.reactionChanged({'reaction_version': 1}).origin?.author,
      'Анна',
    );
    expect(action.hideOrigin().origin, isNull);
    expect(action.hideOrigin().forwarded, isTrue);
    for (final forbidden in [
      'message_id',
      'channel_id',
      'dm_id',
      'source_type',
      'url',
    ]) {
      expect(ForwardOrigin.parse({...fields, forbidden: 'hidden'}), isNull);
    }
    expect(
      ForwardOrigin.parse({
        'author_nick': 'Анна',
        'source_type': 'room',
        'channel_id': 'channel',
        'message_id': 'original',
      }),
      isNull,
    );
    expect(ForwardOrigin.parse({...fields, 'author_id': ''}), isNull);
    expect(
      MessageActionState.fromJson({'forward_origin': fields}).origin,
      isNull,
    );
  });

  for (final enabled in [true, false]) {
    testWidgets('pin list at 150% scaling with capability $enabled', (
      tester,
    ) async {
      final connection = _Connection();
      addTearDown(connection.dispose);
      await tester.binding.setSurfaceSize(const Size(340, 520));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            connectionProvider.overrideWithValue(connection),
            sessionProvider.overrideWith(_Account.new),
            homeStateProvider.overrideWith(_Home.new),
            messageFeaturesProvider.overrideWith(
              (_) async => {if (enabled) 'message_pins_v'},
            ),
          ],
          child: MaterialApp(
            theme: grchatDark,
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: Scaffold(
                body: Column(
                  children: [
                    OrdinaryPinBar(scope: _scope),
                    Expanded(
                      child: MessageList(
                        messages: [
                          Message.fromJson({
                            ...connection.pins.first,
                            'text': 'Копия',
                            'forwarded': true,
                          }),
                        ],
                        myId: 'me',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey('ordinaryPins.list'));
      expect(find.text('Переслано'), findsOneWidget);
      if (!enabled) {
        expect(connection.requests, isEmpty);
        expect(list, findsNothing);
        return;
      }
      expect(list, findsOneWidget);
      expect(tester.getSize(list).width, greaterThanOrEqualTo(36));
      await tester.tap(list);
      await tester.pumpAndSettle();
      expect(find.text('Закрепления · 2'), findsOneWidget);
      expect(find.text('Маршрут'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ordinaryPins.remove.old')));
      await tester.pumpAndSettle();
      expect(find.text('Маршрут'), findsNothing);
      expect(find.text('Закрепления · 1'), findsOneWidget);
      connection.pins.clear();
      connection.events.add({
        'type': 'message_deleted',
        'dm_id': 'chat',
        'message_id': 'new',
      });
      await tester.pumpAndSettle();
      expect(find.text('Закреплений больше нет'), findsOneWidget);
      expect(list, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}

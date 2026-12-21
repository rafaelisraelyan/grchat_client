import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/home_screen.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _LocalAccount extends SessionState {
  @override
  Session? build() => Session(userId: 'local', nick: 'Алексей', token: '');
}

/// A synthetic, disconnected home. Inserts and receipts exercise the same
/// presentation code as HomeState. This fixture makes no transport claims.
class MotionInbox extends HomeState {
  static DmThread dm(String name) => DmThread(
    id: name,
    isGroup: false,
    members: [DmMember(userId: name, nick: name)],
  );
  static final active = dm('Анна');
  int _sequence = 0;
  Message _item(String id, String text, bool own, {int fire = 0}) => Message(
    id: id,
    dmId: active.id,
    authorId: own ? 'local' : active.id,
    authorNick: own ? 'Алексей' : 'Анна',
    text: text,
    createdAt: DateTime.utc(
      2026,
      12,
      21,
      11,
      20 + _sequence++,
    ).toIso8601String(),
    action: fire > 0
        ? MessageActionState(counts: {'fire': fire})
        : const MessageActionState(),
  );
  @override
  HomeData build() => HomeData(
    dms: [active, dm('Михаил'), dm('Алина'), dm('Никита'), dm('Марина')],
    unread: const {'d:Михаил': 999, 'd:Алина': 12, 'd:Никита': 4},
    messages: [
      _item('first', 'Как насчёт прогулки в субботу?', false),
      _item('answer', 'Давай! Встречаемся у маяка?', true),
      _item(
        'plan',
        'В пять у набережной. Успеем увидеть закат.',
        false,
        fire: 1,
      ),
    ],
    scope: DmScope(active, 'local'),
    loading: false,
    hasMore: false,
  );
  @override
  Future<void> init() async {}
  @override
  void sendTyping(bool typing) {}
  @override
  Future<void> send(String text) async {
    append('sent$_sequence', text, local: true);
  }

  void append(
    String id,
    String text, {
    bool local = false,
    bool synchronized = false,
  }) {
    if (local) arrivals.confirmed(arrivals.revision, id);
    arrivals.inserted(id);
    state = state.copyWith(
      messages: [...state.messages, _item(id, text, local || synchronized)],
    );
  }

  void refreshRow() {
    state = state.copyWith(
      messages: [for (final m in state.messages) m.withAction(m.action)],
    );
  }

  void delete(String id) {
    arrivals.removed(id);
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          if (m.id != id) m,
      ],
    );
  }

  @override
  Future<void> reactTo(Message message, String? reaction) async {
    state = state.copyWith(
      messages: [
        for (final m in state.messages)
          m.id == message.id
              ? m.withAction(
                  MessageActionState(
                    version: m.action.version + 1,
                    counts: {'fire': reaction == 'fire' ? 2 : 1},
                    mine: reaction,
                  ),
                )
              : m,
      ],
    );
  }
}

ProviderContainer motionContainer() => ProviderContainer(
  overrides: [
    sessionProvider.overrideWith(_LocalAccount.new),
    homeStateProvider.overrideWith(MotionInbox.new),
    discoveryCapabilitiesProvider.overrideWith(
      (_) async => (social: false, search: false),
    ),
    connStatusProvider.overrideWith((_) => Stream.value(ConnStatus.connected)),
    messageFeaturesProvider.overrideWith(
      (_) async => {'message_reaction_v', 'message_reply_v'},
    ),
  ],
);
Widget motionScene(
  ProviderContainer app, {
  GlobalKey? boundary,
  ThemeData? theme,
}) => UncontrolledProviderScope(
  container: app,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme ?? grchatDark,
    home: RepaintBoundary(key: boundary, child: const HomeScreen()),
  ),
);

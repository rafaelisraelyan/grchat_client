import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:grchat_client/src/secure/secure_navigation.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _Connection extends GrchatConnection {
  final hints = StreamController<Map<String, dynamic>>.broadcast();
  final first = Completer<void>();
  int polls = 0;
  bool limited = false;
  @override
  Stream<Map<String, dynamic>> get pushes => hints.stream;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (type != 'secure_inbox') throw StateError(type);
    if (++polls == 1) await first.future;
    if (limited) return {'type': 'error', 'code': 'RATE_LIMITED'};
    return {'type': type, 'items': []};
  }
}

void main() {
  testWidgets('Coalesce wakeups across a slow scan and cancel on logout', (
    tester,
  ) async {
    final c = _Connection();
    final root = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(c),
        messageFeaturesProvider.overrideWith((_) async => {'secure_inbox_v'}),
      ],
    );
    final auth = root.read(sessionProvider.notifier);
    auth.set(Session(userId: 'fixture', nick: 'Me', token: 'fixture'));
    await root.read(messageFeaturesProvider.future);
    final sub = root.listen(secureInboxProvider, (_, _) {});
    Future<void> wait(int ms) async {
      await tester.pump(Duration(milliseconds: ms));
      await tester.pump();
    }

    void burst() {
      for (var i = 0; i < 100; i++) {
        c.hints.add({'type': 'secure_inbox_changed'});
      }
    }

    try {
      await wait(0);
      burst();
      await wait(600);
      expect(c.polls, experimentalMlsBuild ? 1 : 0);
      c.first.complete();
      await wait(0);
      await wait(760);
      await root.read(secureInboxProvider.future);
      expect(c.polls, experimentalMlsBuild ? 2 : 0);
      c.hints.add({'type': 'other'});
      await wait(0);
      await wait(500);
      expect(c.polls, experimentalMlsBuild ? 2 : 0);
      burst();
      await wait(0);
      await wait(760);
      await root.read(secureInboxProvider.future);
      expect(c.polls, experimentalMlsBuild ? 3 : 0);
      // The poll is due in 100 ms. A hint must not postpone it.
      await wait(3900);
      burst();
      await wait(0);
      await wait(120);
      await root.read(secureInboxProvider.future);
      expect(c.polls, experimentalMlsBuild ? 4 : 0);
      c.limited = true;
      burst();
      await wait(0);
      await wait(760);
      await root.read(secureInboxProvider.future);
      expect(c.polls, experimentalMlsBuild ? 5 : 0);
      burst();
      await wait(0);
      await wait(5000);
      await root.read(secureInboxProvider.future);
      expect(c.polls, experimentalMlsBuild ? 5 : 0);
      auth.set(null);
      await wait(0);
      await wait(11000);
      expect(c.polls, experimentalMlsBuild ? 5 : 0);
      expect(c.hints.hasListener, isFalse);
    } finally {
      sub.close();
      root.dispose();
      c.dispose();
      await c.hints.close();
    }
  });
}

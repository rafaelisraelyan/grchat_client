import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/pending_operations.dart';
import 'package:shared_preferences/shared_preferences.dart';

const root = String.fromEnvironment('GRCHAT_R31_PENDING_ROOT');
const mode = String.fromEnvironment('GRCHAT_R31_PENDING_MODE');
const scope = ('loopback.invalid', 'synthetic-account', null, 'synthetic-chat');

void main() {
  test('ordinary pending operation process $mode', () async {
    final directory = Directory(root).absolute;
    if (root.isEmpty ||
        !await File('${directory.path}/r31-synthetic.marker').exists()) {
      throw StateError('Requires a marked isolated fixture directory');
    }
    SharedPreferences.setMockInitialValues({});
    final journal = PendingOperations.profile(() async => directory);
    Future<Map<String, dynamic>> send(
      String? expected,
      Future<Map<String, dynamic>> Function(String) submit,
    ) => journal.run(
      scope: scope,
      action: 'message_send',
      origin: null,
      text: 'synthetic queued text',
      proposed: 'new-id-$mode',
      expected: expected,
      send: submit,
    );

    switch (mode) {
      case 'holder':
        await send(null, (id) async {
          expect(id, 'new-id-holder');
          await File('${directory.path}/holder.pid')
              .writeAsString('$pid', flush: true);
          // The harness terminates this process before it sees an acknowledgement.
          return Completer<Map<String, dynamic>>().future;
        });
      case 'contender':
        final pending = (await journal.entries(scope)).single;
        await expectLater(
          send(pending.id, (_) => throw StateError('must not send')),
          throwsA(
            isA<GrchatException>().having(
              (e) => e.code,
              'code',
              'OPERATION_PENDING',
            ),
          ),
        );
        await File('${directory.path}/contender.ok')
            .writeAsString('$pid', flush: true);
      case 'recover':
        final pending = (await journal.entries(scope)).single;
        expect(pending.id, 'new-id-holder');
        await send(pending.id, (id) async {
          expect(id, 'new-id-holder');
          return {'type': 'message_sent', 'message_id': 'synthetic-ack'};
        });
        expect(await journal.entries(scope), isEmpty);
        await File('${directory.path}/recover.ok')
            .writeAsString('$pid', flush: true);
      default:
        throw StateError('Unknown fixture mode');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}

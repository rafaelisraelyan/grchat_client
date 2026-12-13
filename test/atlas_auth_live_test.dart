import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

Future<String> _waitForCode(File mailbox, String email, int ordinal) async {
  final entry = RegExp('^${RegExp.escape(email)}\\t(\\d{6})\$');
  for (var attempt = 0; attempt < 100; attempt++) {
    if (await mailbox.exists()) {
      final codes = (await mailbox.readAsLines())
          .map(entry.firstMatch)
          .whereType<RegExpMatch>();
      if (codes.length >= ordinal) {
        return codes.elementAt(ordinal - 1).group(1)!;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('Test inbox did not deliver the expected code');
}

void main() {
  test(
    'AUTH-01 register, verify and reset through local TLS; reject old password',
    skip: _fixtureRoot.isEmpty ? 'Local feature fixture required.' : false,
    () async {
      final fixture = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final caPath = fixture['ca'] as String;
      final port = fixture['serverPort'] as int;
      final mailbox = File(fixture['mail'] as String);
      final client = GrchatConnection(devCaPath: caPath);
      final resetClient = GrchatConnection(devCaPath: caPath);
      addTearDown(client.dispose);
      addTearDown(resetClient.dispose);

      final random = Random.secure();
      String password() =>
          base64UrlEncode(List<int>.generate(24, (_) => random.nextInt(256)));
      final nick =
          'atlasauth_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
      final email = '$nick@feature-fixture.invalid';
      final oldPassword = password();
      final newPassword = password();

      await client.connect('127.0.0.1', port);
      final auth = AuthRepository(client);
      expect(
        await auth.register(nick: nick, email: email, password: oldPassword),
        isTrue,
      );
      await auth.verifyEmail(
        email: email,
        code: await _waitForCode(mailbox, email, 1),
      );
      final original = await auth.login(login: email, password: oldPassword);

      await resetClient.connect('127.0.0.1', port);
      final recovery = AuthRepository(resetClient);
      await recovery.forgot(email: email);
      final resetCode = await _waitForCode(mailbox, email, 2);
      final wrongCode = resetCode == '000000' ? '000001' : '000000';
      await expectLater(
        recovery.reset(email: email, code: wrongCode, newPassword: newPassword),
        throwsA(
          isA<GrchatException>().having((e) => e.code, 'code', 'BAD_CODE'),
        ),
      );
      await recovery.reset(
        email: email,
        code: resetCode,
        newPassword: newPassword,
      );
      await expectLater(
        recovery.login(login: email, password: oldPassword),
        throwsA(
          isA<GrchatException>().having(
            (e) => e.code,
            'code',
            'BAD_CREDENTIALS',
          ),
        ),
      );
      final recovered = await recovery.login(
        login: email,
        password: newPassword,
      );
      expect(recovered.userId, original.userId);
    },
  );
}

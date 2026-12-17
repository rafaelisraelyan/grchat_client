import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';

import '../tool/redesign_demo_data.dart';

void main() {
  const email = 'demo@atlas.invalid';
  const password = 'atlas1234';
  const code = '123456';
  late DemoConnection connection;
  late AuthRepository auth;
  setUp(() {
    connection = DemoConnection();
    auth = AuthRepository(connection);
  });
  tearDown(() => connection.dispose());

  Matcher failure(String code) =>
      throwsA(isA<GrchatException>().having((e) => e.code, 'code', code));

  Future<bool> register() => auth.register(
    nick: 'demo',
    email: email,
    displayName: 'Мира',
    password: password,
    challenge: (_) async => fail('Demo must not request a challenge'),
  );

  test(
    'registration and resend change the password only on verification',
    () async {
      expect(await register(), isTrue);
      await auth.resendCode(email: email);
      await expectLater(
        auth.verifyEmail(email: email, code: '000000'),
        failure('BAD_CODE'),
      );
      await expectLater(
        auth.login(login: 'demo', password: password),
        failure('BAD_CREDENTIALS'),
      );
      expect((await auth.login(login: 'demo', password: 'atlas')).nick, 'Мира');
      await auth.logout();
      await auth.verifyEmail(email: email, code: code);
      await expectLater(
        auth.verifyEmail(email: email, code: code),
        failure('CODE_EXPIRED'),
      );
      await expectLater(auth.resendCode(email: email), failure('CODE_EXPIRED'));
      await expectLater(register(), failure('EMAIL_TAKEN'));
      await expectLater(
        auth.login(login: 'demo', password: 'atlas'),
        failure('BAD_CREDENTIALS'),
      );
      expect(
        (await auth.login(login: 'demo', password: password)).userId,
        DemoConnection.selfId,
      );
    },
  );

  test(
    'other identities and passwords are rejected without starting enrollment',
    () async {
      const other = 'other@atlas.invalid';
      await expectLater(
        auth.register(nick: 'other', email: email, password: password),
        failure('BAD_NICK'),
      );
      await expectLater(
        auth.register(nick: 'demo', email: other, password: password),
        failure('BAD_EMAIL'),
      );
      await expectLater(
        auth.register(
          nick: 'demo',
          email: email,
          displayName: 'Тест',
          password: password,
        ),
        failure('BAD_DISPLAY_NAME'),
      );
      await expectLater(
        auth.register(nick: 'demo', email: email, password: 'different'),
        failure('WEAK_PASSWORD'),
      );
      await expectLater(auth.forgot(email: other), failure('BAD_EMAIL'));
      await expectLater(
        auth.verifyEmail(email: email, code: code),
        failure('CODE_EXPIRED'),
      );
      await expectLater(
        auth.reset(email: email, code: code, newPassword: password),
        failure('CODE_EXPIRED'),
      );
      expect((await auth.login(login: 'demo', password: 'atlas')).nick, 'Мира');
    },
  );

  test(
    'registration and recovery codes cannot be used interchangeably',
    () async {
      expect(await register(), isTrue);
      await expectLater(
        auth.reset(email: email, code: code, newPassword: password),
        failure('CODE_EXPIRED'),
      );
      await auth.forgot(email: email);
      await expectLater(
        auth.verifyEmail(email: email, code: code),
        failure('CODE_EXPIRED'),
      );
      await expectLater(auth.resendCode(email: email), failure('CODE_EXPIRED'));
      await auth.reset(email: email, code: code, newPassword: password);
    },
  );

  test(
    'reset revokes old sessions and consumes its code only on success',
    () async {
      final old = await auth.login(login: 'demo', password: 'atlas');
      expect(
        (await auth.accountRequest('session_list'))['sessions'],
        hasLength(2),
      );
      await auth.forgot(email: email);
      await auth.forgot(email: email);
      await expectLater(
        auth.reset(email: email, code: '000000', newPassword: password),
        failure('BAD_CODE'),
      );
      await expectLater(
        auth.reset(email: email, code: code, newPassword: 'different'),
        failure('WEAK_PASSWORD'),
      );
      expect(await auth.ensureSession(), isTrue);
      await auth.reset(email: email, code: code, newPassword: password);
      expect(await auth.ensureSession(), isFalse);
      await expectLater(
        auth.reset(email: email, code: code, newPassword: password),
        failure('CODE_EXPIRED'),
      );
      await expectLater(
        auth.login(login: 'demo', password: 'atlas'),
        failure('BAD_CREDENTIALS'),
      );
      final current = await auth.login(login: email, password: password);
      expect(current.sessionId, isNot(old.sessionId));
      final sessions =
          (await auth.accountRequest('session_list'))['sessions'] as List;
      expect(sessions, hasLength(1));
      expect(sessions.single['session_id'], current.sessionId);

      final otherDemo = DemoConnection();
      addTearDown(otherDemo.dispose);
      final original = await AuthRepository(otherDemo)
          .login(login: 'demo', password: 'atlas');
      expect(original.nick, 'Мира');
    },
  );
}

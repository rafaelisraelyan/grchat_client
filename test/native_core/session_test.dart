import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

typedef _Reply = Map<String, dynamic>;

final class _SessionPeer extends GrchatConnection {
  int generation = 1;
  final calls = <String>[];
  final replies = <Completer<_Reply>>[];

  @override
  int get socketGeneration => generation;

  @override
  Future<_Reply> request(
    String type, {
    String? reqId,
    _Reply fields = const {},
  }) {
    calls.add(type);
    final reply = Completer<_Reply>();
    replies.add(reply);
    return reply.future;
  }
}

_Reply _login(String id, {bool legacy = false}) => {
  'type': 'login_ok',
  'user_id': id,
  'session_token': 'fixture',
  'nick': 'user',
  if (!legacy) ...{'account_v': 1, 'session_id': 'current'},
};

const _revoked = {'type': 'error', 'code': 'NOT_AUTHENTICATED'};

void main() {
  late _SessionPeer wire;
  late AuthRepository auth;
  Future<Session> login() => auth.login(login: 'user', password: 'synthetic');
  final rejected = throwsA(
    isA<GrchatException>().having((e) => e.code, 'code', 'BAD_RESPONSE'),
  );
  setUp(() {
    wire = _SessionPeer();
    auth = AuthRepository(wire);
    addTearDown(wire.dispose);
  });

  test('late login cannot resurrect a forgotten or replaced account', () async {
    final first = login();
    auth.forget();
    wire.replies[0].complete(_login('old'));
    await expectLater(first, rejected);
    expect(auth.session, isNull);
    final old = login();
    final next = login();
    wire.replies[2].complete(_login('new'));
    final current = await next;
    wire.replies[1].complete(_login('old'));
    await expectLater(old, rejected);
    expect(auth.session, same(current));
  });

  test(
    'legacy reconnect signs in only once and can still be cancelled',
    () async {
      final initial = login();
      wire.replies.single.complete(_login('legacy', legacy: true));
      await initial;
      final a = auth.ensureSession();
      final b = auth.ensureSession();
      expect(wire.calls, ['login', 'list_my_communities']);
      wire.replies[1].complete(_revoked);
      await Future<void>.delayed(Duration.zero);
      final c = auth.ensureSession();
      expect(wire.calls, ['login', 'list_my_communities', 'login']);
      auth.forget();
      wire.replies[2].complete(_login('legacy', legacy: true));
      expect(await Future.wait([a, b, c]), [false, false, false]);
      expect(auth.session, isNull);
      expect(await auth.ensureSession(), isFalse);
      expect(wire.calls, hasLength(3));
    },
  );

  test('legacy reconnect can upgrade to a revocable session', () async {
    final initial = login();
    wire.replies.single.complete(_login('legacy', legacy: true));
    await initial;
    final resume = auth.ensureSession();
    wire.replies[1].complete(_revoked);
    await Future<void>.delayed(Duration.zero);
    wire.replies[2].complete(_login('legacy'));
    expect(await resume, isTrue);
    expect(auth.session?.sessionId, 'current');
    final nowRevoked = auth.ensureSession();
    wire.replies[3].complete(_revoked);
    expect(await nowRevoked, isFalse);
    expect(auth.session, isNull);
    expect(wire.calls.where((v) => v == 'login'), hasLength(2));
  });

  test('modern login cannot omit the revocation identifier', () async {
    final attempt = login();
    wire.replies.single.complete(_login('modern')..remove('session_id'));
    await expectLater(attempt, rejected);
    expect(auth.session, isNull);
    expect(await auth.ensureSession(), isFalse);
    expect(wire.calls, ['login']);
  });

  test(
    'silent reconnect may not change user after a nickname is reused',
    () async {
      final attempt = login();
      wire.replies.single.complete(_login('previous', legacy: true));
      await attempt;
      final resume = auth.ensureSession();
      wire.replies[1].complete(_revoked);
      await Future<void>.delayed(Duration.zero);
      wire.replies[2].complete(_login('somebody-else', legacy: true));
      expect(await resume, isFalse);
      expect(auth.session, isNull);
      expect(await auth.ensureSession(), isFalse);
      expect(wire.calls, ['login', 'list_my_communities', 'login']);
    },
  );

  test('unknown account capability never opts into password replay', () async {
    final attempt = login();
    wire.replies.single.complete(_login('unknown')..['account_v'] = 2);
    await expectLater(attempt, rejected);
    expect(await auth.ensureSession(), isFalse);
    expect(wire.calls, ['login']);
  });

  test(
    'an old socket cannot complete login, refresh or revoke a session',
    () async {
      final stale = login();
      wire.generation++;
      wire.replies[0].complete(_login('stale'));
      await expectLater(stale, rejected);
      final attempt = login();
      wire.replies[1].complete(_login('current'));
      final session = await attempt;
      final chats = ChatRepository(wire, session);
      final old = auth.ensureSession();
      final dms = chats.dmList();
      wire.generation++;
      final current = auth.ensureSession();
      wire.replies[2].complete(_revoked);
      expect(await old, isFalse);
      expect(auth.session, same(session));
      wire.replies[3].complete({'type': 'dm_list', 'dms': []});
      await expectLater(dms, throwsStateError);
      wire.replies[4].complete({'type': 'my_communities', 'communities': []});
      expect(await current, isTrue);
      expect(auth.session, same(session));
      final settings = auth.accountRequest('account_get');
      wire.generation++;
      wire.replies[5].complete({'type': 'account_get_ok'});
      await expectLater(settings, rejected);
    },
  );
}

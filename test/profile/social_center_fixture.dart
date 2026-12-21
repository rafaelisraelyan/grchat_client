// Run only with native_core/tool/fixture.ps1 against a private disposable Java peer.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/social_notifications.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/transport/server_sign.dart';

import '../stage2b_live_test.dart' show mailCode;

const port = int.fromEnvironment('GRCHAT_STAGE2B_PORT');
const ca = String.fromEnvironment('GRCHAT_STAGE2B_CA');
const mail = String.fromEnvironment('GRCHAT_STAGE2B_MAIL_FIXTURE');
const modern = bool.fromEnvironment('SOCIAL_CENTER_V1');
final notices = socialNotificationsProvider;
int checked = 0;
int signals = 0;
int bad = 0;

Future<ServerSigCheck> _check(String line) async {
  final result = await checkServerEnvelopeSig(line);
  if (result == ServerSigCheck.ok) {
    checked++;
    return result;
  }
  bad++;
  return ServerSigCheck.bad;
}

Future<({GrchatConnection wire, Session session})> _device(
  String nick, {
  bool existing = false,
}) async {
  final context = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificatesBytes(File(ca).readAsBytesSync());
  final wire = GrchatConnection(
    connector: (host, port) => SecureSocket.connect(
      host,
      port,
      context: context,
      onBadCertificate: (_) => false,
    ),
    verifier: _check,
  );
  addTearDown(wire.dispose);
  await wire.connect('127.0.0.1', port);
  final auth = AuthRepository(wire);
  final email = '$nick@example.test';
  final pass = 'Fixture!$nick';
  if (!existing) {
    expect(
      await auth.register(nick: nick, email: email, password: pass),
      isTrue,
    );
    await auth.verifyEmail(email: email, code: await mailCode(email));
  }
  final session = await auth.login(login: nick, password: pass);
  return (wire: wire, session: session);
}

Future<ProviderContainer> _observer(
  String nick, {
  bool existing = false,
}) async {
  final device = await _device(nick, existing: existing);
  final provider = ProviderContainer(
    overrides: [connectionProvider.overrideWithValue(device.wire)],
  );
  addTearDown(provider.dispose);
  provider.read(sessionProvider.notifier).set(device.session);
  final watch = device.wire.pushes.listen((message) {
    if (message['type'] == 'social_changed') signals++;
  });
  addTearDown(watch.cancel);
  provider.listen(notices, (_, _) {}, fireImmediately: true);
  return provider;
}

Future<SocialNotificationState> _until(
  ProviderContainer provider,
  bool Function(SocialNotificationState) ready,
) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 8)) {
    final state = provider.read(notices);
    if (state.error != null) throw StateError('Notification snapshot error');
    if (!state.loading && state.available && ready(state)) return state;
    await Future<void>.delayed(const Duration(milliseconds: 35));
  }
  throw TimeoutException('Notification snapshot did not converge');
}

void main() {
  test('two real authenticated sessions synchronize notifications over signed TLS', () async {
    expect(port, greaterThan(1024));
    expect(ca, isNotEmpty);
    expect(mail, isNotEmpty);
    final suffix = DateTime.now().microsecondsSinceEpoch.remainder(1000000);
    final a = await _device('Issuer$suffix');
    final nick = 'Viewer$suffix';
    final first = await _observer(nick);
    final second = await _observer(nick, existing: true);
    final sender = DiscoveryRepository(a.wire, a.session);
    final chat = ChatRepository(a.wire, a.session);
    final controller = first.read(notices.notifier);
    for (final device in [first, second]) {
      final state = await _until(device, (s) => s.pending.isEmpty);
      expect(state.modern, modern);
      expect(state.pendingCount, 0);
    }
    await sender.send(
      nick,
      'friend',
      null,
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    );
    final pending = (await _until(
      first,
      (s) => s.unreadCount == 1,
    )).pending.single;
    expect((await _until(second, (s) => s.pendingCount == 1)).unreadCount, 1);
    expect(await controller.act(pending, 'read'), 'seen');
    final synced = await _until(
      second,
      (s) => s.unreadCount == 0 && s.pendingCount == 1,
    );
    expect(synced.pending.single.seen, isTrue);
    expect(
      await second.read(notices.notifier).act(synced.pending.single, 'accept'),
      'accepted',
    );
    await _until(first, (s) => s.pendingCount == 0);
    await controller.loadHistory();
    final accepted = await _until(first, (s) => s.history.isNotEmpty);
    expect(accepted.history.single.status, 'accepted');
    final room = await chat.createCommunity('Atlas private', isPrivate: true);
    await sender.send(
      nick,
      'community',
      room.communityId,
      'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    );
    final incoming = (await _until(
      second,
      (s) => s.pendingCount == 1,
    )).pending.single;
    expect(incoming.targetId, isNull);
    await _until(first, (s) => s.pendingCount == 1);
    expect(
      await second.read(notices.notifier).act(incoming, 'accept'),
      'accepted',
    );
    final joined = await _until(first, (s) => s.pendingCount == 0);
    final real = await ChatRepository(
      first.read(connectionProvider),
      first.read(sessionProvider)!,
    ).myCommunities();
    expect(real.where((c) => c.id == room.communityId), hasLength(1));
    if (modern) {
      expect(
        joined.history.singleWhere((i) => i.id == incoming.id).targetId,
        room.communityId,
      );
    }
    await _device('Partner$suffix');
    final group = await chat.openGroupDm(['Partner$suffix']);
    await sender.send(
      nick,
      'group',
      group.id,
      'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    );
    final invite = (await _until(
      first,
      (s) => s.pendingCount == 1,
    )).pending.single;
    await _until(second, (s) => s.pendingCount == 1);
    expect(await controller.act(invite, 'decline'), 'declined');
    await _until(second, (s) => s.pendingCount == 0);
    final resumed = await _observer(nick, existing: true);
    await _until(resumed, (s) => s.pendingCount == 0);
    await resumed.read(notices.notifier).loadHistory();
    final finalState = await _until(resumed, (s) => s.historyLoaded);
    if (modern) {
      expect(
        finalState.history.singleWhere((i) => i.id == invite.id).status,
        'declined',
      );
      expect(
        finalState.history.singleWhere((i) => i.id == incoming.id).status,
        'accepted',
      );
    }
    expect(
      finalState.history.singleWhere((i) => i.id == pending.id).status,
      'accepted',
    );
    expect(finalState.unreadCount, 0);
    expect(checked, greaterThan(20));
    expect(bad, 0);
    expect(signals, greaterThanOrEqualTo(12));
    debugPrint(
      'SOCIAL_TLS modern=$modern checked=$checked bad=$bad pushes=$signals pending=0 unread=0 history=${finalState.history.length}',
    );
  }, timeout: const Timeout(Duration(seconds: 90)));
}

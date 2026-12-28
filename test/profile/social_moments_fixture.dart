// Run only with native_core/tool/fixture.ps1 against a private disposable Java peer.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/chat/social_publications.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/transport/server_sign.dart';

import '../stage2b_live_test.dart' show mailCode;

const port = int.fromEnvironment('GRCHAT_STAGE2B_PORT');
const ca = String.fromEnvironment('GRCHAT_STAGE2B_CA');
const mail = String.fromEnvironment('GRCHAT_STAGE2B_MAIL_FIXTURE');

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

Future<SocialMoment?> _visible(
  SocialMomentsRepository repo,
  String id, {
  bool missing = false,
}) async {
  final deadline = Stopwatch()..start();
  while (deadline.elapsed < const Duration(seconds: 8)) {
    try {
      final result = (await repo.page()).items
          .where((x) => x.id == id)
          .singleOrNull;
      if ((result == null) == missing) return result;
    } on StateError {
      // A post-commit invalidation raced a read. No mutation is retried.
    }
    await Future<void>.delayed(const Duration(milliseconds: 90));
  }
  throw TimeoutException('Moment snapshots did not converge');
}

void main() {
  test('signed TLS, opt-in and withdrawal, exact MP4 bytes, ordinary DM and subscription controls', () async {
    expect(port, greaterThan(1024));
    expect(ca, isNotEmpty);
    expect(mail, isNotEmpty);
    final suffix = DateTime.now().microsecondsSinceEpoch.remainder(1000000);
    final nick = 'Look$suffix';
    final a = await _device('Share$suffix');
    final b = await _device(nick);
    final other = await _device(nick, existing: true);
    final watch = b.wire.pushes.listen((message) {
      if (message['type'] == 'moments_changed') signals++;
    });
    addTearDown(watch.cancel);
    final issuer = DiscoveryRepository(a.wire, a.session);
    final recipient = DiscoveryRepository(b.wire, b.session);
    final author = SocialMomentsRepository(a.wire, a.session);
    final reader = SocialMomentsRepository(b.wire, b.session);
    final twin = SocialMomentsRepository(other.wire, other.session);
    addTearDown(author.dispose);
    addTearDown(reader.dispose);
    addTearDown(twin.dispose);
    expect(await author.supported(), isTrue);
    await issuer.send(
      nick,
      'friend',
      null,
      'aa111111-1111-4111-8111-111111111111',
    );
    final id = (await recipient.notifications()).items.single.id;
    expect(await recipient.decide(id, 'accept'), 'accepted');
    final status = await author.publish(
      kind: MomentKind.status,
      text: 'Synthetic status',
      hours: 6,
      media: await File('tool/redesign_media/route.jpg').readAsBytes(),
      mime: 'image/jpeg',
    );
    await _visible(reader, status.id, missing: true);
    final shared = await author.edit(
      status,
      text: 'Open to friends',
      audience: MomentAudience.friends,
    );
    final row = (await _visible(reader, status.id))!;
    expect(row.version, shared.version);
    expect((await twin.statusFor(a.session.userId))?.text, 'Open to friends');
    final still = await reader.media(row);
    final pixels = still.bytes;
    expect(pixels.take(4), orderedEquals([137, 80, 78, 71]));
    await author.edit(shared, text: 'Private', audience: MomentAudience.self);
    await still.revoked.timeout(const Duration(seconds: 4));
    expect(pixels.every((e) => e == 0), isTrue);
    await _visible(reader, status.id, missing: true);
    await expectLater(reader.get(row), throwsA(isA<GrchatException>()));
    final movie = await File('tool/redesign_media/route.mp4').readAsBytes();
    expect(movie.length, greaterThan(2 * 24576));
    final posted = await author.publish(
      kind: MomentKind.story,
      media: movie,
      mime: 'video/mp4',
      confirmVideoMetadata: (notice) async =>
          notice == momentVideoMetadataWarning,
      audience: MomentAudience.friends,
    );
    final story = (await _visible(reader, posted.id))!;
    final lease = await reader.media(story);
    final buffer = lease.bytes;
    expect(buffer, orderedEquals(movie));
    await reader.react(story, 'fire');
    expect((await _visible(twin, posted.id))!.myReaction, 'fire');
    expect((await author.get(posted)).reactions['fire'], 1);
    expect(lease.valid, isTrue);
    final dm = await reader.reply(story, 'Explicit reply');
    final chat = ChatRepository(a.wire, a.session);
    final messages = await chat.historyDm(dm);
    expect(messages.single.text, 'Explicit reply');
    expect(messages.single.attachments, isEmpty);
    await author.remove(posted);
    await lease.revoked.timeout(const Duration(seconds: 4));
    expect(buffer.every((e) => e == 0), isTrue);
    await _visible(twin, posted.id, missing: true);
    await expectLater(reader.media(story), throwsA(isA<GrchatException>()));
    final channel = await chat.createChannel(
      name: 'Atlas notice',
      type: 'broadcast',
    );
    final viewer = ChatRepository(b.wire, b.session);
    await viewer.subscribeChannel(channel.alias);
    await chat.sendChannel(channel.channelId, 'Public post');
    final posts = SocialPublicationsRepository(recipient);
    for (final mode in [
      PublicationMode.forYou,
      PublicationMode.subscriptions,
    ]) {
      final page = await posts.page(mode);
      expect(page.modern, isTrue);
      expect(page.items.single.snippet, 'Public post');
    }
    expect((await posts.page(PublicationMode.friends)).items, isEmpty);
    await viewer.unsubscribeChannel(channel.alias);
    expect((await posts.page(PublicationMode.forYou)).items, isEmpty);
    expect(signals, greaterThanOrEqualTo(4));
    expect(checked, greaterThan(40));
    expect(bad, 0);
    debugPrint(
      'MOMENT_TLS checked=$checked bad=$bad pushes=$signals png=${pixels.length} bytes=${movie.length} direct=1 leaked=0 subscription=1',
    );
  }, timeout: const Timeout(Duration(minutes: 1)));
}

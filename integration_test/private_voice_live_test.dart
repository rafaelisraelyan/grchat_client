import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/voice/voice_state.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

class _FixtureTrust extends HttpOverrides {
  _FixtureTrust(this.trust);

  final SecurityContext trust;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(trust);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'CALL-01 joins muted and only publishes after explicit unmute',
    () async {
      final fixture = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = fixture['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(
        fixture,
        ports['A'] as int,
        'mute_a_$suffix',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(
        fixture,
        ports['B'] as int,
        'mute_b_$suffix',
      );
      addTearDown(b.dispose);
      final previous = HttpOverrides.current;
      HttpOverrides.global = _FixtureTrust(
        SecurityContext(withTrustedRoots: true)
          ..setTrustedCertificates(fixture['mediaCa'] as String),
      );
      addTearDown(() => HttpOverrides.global = previous);

      final community = await _ok(b, 'create_community', {
        'name': 'Atlas · проверка микрофона',
        'alias': 'mute_$suffix',
      });
      final communityId = community['community_id'] as String;
      final channel = await _ok(b, 'create_channel', {
        'community_id': communityId,
        'channel_type': 'voice',
        'name': 'Тестовая комната',
      });
      final channelId = channel['channel_id'] as String;
      final invite = await _ok(b, 'create_invite', {
        'community_id': communityId,
      });
      await _ok(a, 'join_by_invite', {'code': invite['code']});
      await _ok(b, 'voice_join', {'channel_id': channelId});
      addTearDown(() async {
        await _ok(b, 'voice_leave', {});
      });
      final credentials = await _ok(b, 'voice_token', {
        'channel_id': channelId,
      });
      final observer = lk.Room();
      addTearDown(observer.dispose);
      await observer.connect(
        credentials['url'] as String,
        credentials['token'] as String,
      );

      final session = a.read(voiceSessionProvider.notifier);
      addTearDown(session.leave);
      await session.join(channelId: channelId, title: 'Тестовая комната');
      final identity = a.read(sessionProvider)!.userId;
      lk.RemoteParticipant? participant() => observer.remoteParticipants.values
          .where((peer) => peer.identity.split('.').first == identity)
          .firstOrNull;
      await _waitUntil(
        'peer joined observer room',
        () => participant() != null,
      );
      expect(a.read(voiceSessionProvider)?.muted, isTrue);
      expect(participant()!.audioTrackPublications, isEmpty);
      // ignore: avoid_print
      print('CALL-01 observer confirmed no published audio when entering');

      await session.toggleMute();
      expect(a.read(voiceSessionProvider)?.muted, isFalse);
      await _waitUntil(
        'observer sees published microphone',
        () => participant()!.audioTrackPublications.any((p) => !p.muted),
      );
      await session.toggleMute();
      await _waitUntil(
        'observer sees microphone muted again',
        () => participant()!.audioTrackPublications.every((p) => p.muted),
      );
      expect(a.read(voiceSessionProvider)?.muted, isTrue);
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'Guarded Caddy/LiveKit stops an active member when the voice rule changes',
    () async {
      final ready = await File('$_fixtureRoot/ready.json').readAsString();
      final fixture = jsonDecode(ready) as Map<String, dynamic>;
      final ports = fixture['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(
        fixture,
        ports['A'] as int,
        'vc_a_$suffix',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(
        fixture,
        ports['B'] as int,
        'vc_b_$suffix',
      );
      addTearDown(b.dispose);
      final ping = await a.read(connectionProvider).request('ping');
      expect(
        ping['community_voice_acl_v'],
        1,
        reason: 'Enable private voice in the local fixture',
      );
      final group = await _ok(a, 'create_community', {
        'name': 'Проверка голосового доступа',
        'alias': 'voice_$suffix',
      });
      final communityId = group['community_id'] as String;
      final created = await _ok(a, 'create_channel', {
        'community_id': communityId,
        'channel_type': 'voice',
        'name': 'Закрываемая комната',
      });
      final channelId = created['channel_id'] as String;
      final invite = await _ok(a, 'create_invite', {
        'community_id': communityId,
      });
      await _ok(b, 'join_by_invite', {'code': invite['code']});
      await _ok(b, 'voice_join', {'channel_id': channelId});
      final tokenInfo = await _ok(b, 'voice_token', {'channel_id': channelId});
      final address = tokenInfo['url'] as String;
      expect(Uri.parse(address).scheme, 'wss');
      expect(Uri.parse(address).port, fixture['wssPort']);
      final token = tokenInfo['token'] as String;

      final root = HttpOverrides.current;
      HttpOverrides.global = _FixtureTrust(
        SecurityContext(withTrustedRoots: true)
          ..setTrustedCertificates(fixture['mediaCa'] as String),
      );
      addTearDown(() => HttpOverrides.global = root);
      final room = lk.Room();
      final listener = room.createListener();
      final removal = Completer<lk.DisconnectReason?>();
      listener.on<lk.RoomDisconnectedEvent>((event) {
        if (!removal.isCompleted) removal.complete(event.reason);
      });
      addTearDown(() async {
        await listener.dispose();
        await room.dispose();
      });
      try {
        await room.connect(address, token);
      } catch (error) {
        fail('Guarded LiveKit connection failed: ${error.runtimeType}');
      }
      expect(room.connectionState, lk.ConnectionState.connected);

      final changed = await _ok(a, 'community_voice_acl_set', {
        'community_id': communityId,
        'channel_id': channelId,
        'voice_level': 'admin',
      });
      expect(changed['voice_level'], 'admin');
      final reason = await removal.future.timeout(const Duration(seconds: 15));
      expect(reason, lk.DisconnectReason.participantRemoved);
      expect(room.connectionState, lk.ConnectionState.disconnected);
      final denied = await _raw(b, 'voice_token', {'channel_id': channelId});
      expect(denied['type'], 'error');
      final hiddenRoster = await _raw(b, 'voice_members', {
        'channel_id': channelId,
      });
      expect(hiddenRoster['type'], 'error');
      // ignore: avoid_print
      print(
        'PRIVATE VOICE: guarded WSS connected, LiveKit removed active participant, token and roster denied after revoke',
      );
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _waitUntil(String reason, bool Function() condition) async {
  for (var attempt = 0; attempt < 120; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('LiveKit state was not observed within 12 seconds: $reason');
}

Future<Map<String, dynamic>> _raw(
  ProviderContainer container,
  String type,
  Map<String, Object?> fields,
) => container
    .read(connectionProvider)
    .request(
      type,
      fields: {
        'session_token': container.read(sessionProvider)!.token,
        ...fields,
      },
    );

Future<Map<String, dynamic>> _ok(
  ProviderContainer container,
  String type,
  Map<String, Object?> fields,
) async {
  final response = await _raw(container, type, fields);
  expect(
    response['type'],
    isNot('error'),
    reason: '$type: ${response['code']}',
  );
  return response;
}

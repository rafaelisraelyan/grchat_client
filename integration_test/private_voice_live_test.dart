import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:camera_windows/camera_windows.dart';
import 'package:grchat_client/src/call/camera_lock.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/media_session.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/voice/voice_state.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
const _localHardware =
    kDebugMode &&
    bool.fromEnvironment('GRCHAT_R3_LOOPBACK') &&
    bool.fromEnvironment('GRCHAT_R32_LOCAL_HARDWARE');
const _reconnectFixture = bool.fromEnvironment(
  'GRCHAT_VOICE_RECONNECT_FIXTURE',
);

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
    'R3.2 capture preview hands off to a call and back after peer hangup',
    () async {
      final fixture = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = fixture['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final peer = 'camera_b_$suffix';
      final a = await openMediaFixtureAccount(
        fixture,
        ports['A'] as int,
        'camera_a_$suffix',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(fixture, ports['B'] as int, peer);
      addTearDown(b.dispose);
      final sender = a.read(callStateProvider.notifier)..ensureListening();
      final receiver = b.read(callStateProvider.notifier)..ensureListening();
      addTearDown(sender.hangup);
      addTearDown(receiver.hangup);

      // Exercise camera_windows with the note's preview settings only.
      // Recording is intentionally never started, including temporary MP4s.
      await _preview('before-call');
      await sender.startCall(peerNick: peer, video: true);
      await _waitUntil(
        'incoming video',
        () => b.read(callStateProvider)?.video == true,
      );
      receiver.toggleRingCamera();
      await receiver.acceptIncoming();
      await _waitUntil(
        'active',
        () => b.read(callStateProvider)?.phase == CallPhase.active,
      );
      await _inboundVideo(receiver, 'initial');
      await sender.toggleCamera();
      expect(a.read(callStateProvider)?.cameraOff, isTrue);
      await sender.toggleCamera();
      expect(a.read(callStateProvider)?.cameraOff, isFalse);
      await _inboundVideo(receiver, 'after-off-on');
      await receiver.hangup();
      await _waitUntil(
        'remote hangup',
        () => a.read(callStateProvider) == null,
      );
      await _preview('after-hangup');
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty || !_localHardware,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'R3.1 production coordinator rooms recover and leave after active revoke',
    () async {
      final fixture = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = fixture['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final owner = await openMediaFixtureAccount(
        fixture,
        ports['A'] as int,
        'voice_owner_$suffix',
      );
      addTearDown(owner.dispose);
      final member = await openMediaFixtureAccount(
        fixture,
        ports['B'] as int,
        'voice_member_$suffix',
      );
      addTearDown(member.dispose);
      final previous = HttpOverrides.current;
      HttpOverrides.global = _FixtureTrust(
        SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates(fixture['mediaCa'] as String),
      );
      addTearDown(() => HttpOverrides.global = previous);

      final ping = await owner.read(connectionProvider).request('ping');
      expect(ping['community_voice_acl_v'], 1);
      final community = await _ok(owner, 'create_community', {
        'name': 'Проверка голосовой комнаты R3.1',
        'alias': 'voice_r31_$suffix',
      });
      final communityId = community['community_id'] as String;
      final created = await _ok(owner, 'create_channel', {
        'community_id': communityId,
        'channel_type': 'voice',
        'name': 'Комната синхронизации',
      });
      final channelId = created['channel_id'] as String;
      final invite = await _ok(owner, 'create_invite', {
        'community_id': communityId,
      });
      await _ok(member, 'join_by_invite', {'code': invite['code']});

      for (final client in [owner, member]) {
        // HomeScreen starts the signaling roster listener on a real login.
        client.read(voiceStateProvider.notifier).ensureListening();
        // Keep the call overlay's subscriptions live without mounting UI.
        addTearDown(client.listen(voiceSessionProvider, (_, _) {}).close);
        addTearDown(client.listen(connStatusProvider, (_, _) {}).close);
        final voice = client.read(voiceSessionProvider.notifier);
        final coordinator = client.read(mediaCoordinatorProvider.notifier);
        addTearDown(voice.leave);
        expect(coordinator.requestSlot('fixture voice'), SessionRequest.free);
        final started = await coordinator.switchStart(
          () => voice.join(channelId: channelId, title: 'Комната'),
          'fixture voice',
        );
        expect(started, SwitchResult.switched);
        expect(coordinator.activeMedia()?.kind, MediaSessionKind.voice);
        expect(client.read(voiceSessionProvider)?.muted, isTrue);
      }
      final ownerState = owner.read(voiceSessionProvider.notifier);
      final memberState = member.read(voiceSessionProvider.notifier);
      final userId = member.read(sessionProvider)!.userId;
      await _waitUntil(
        'both clients see a connected voice peer',
        () => [owner, member].every(
          (client) => client
              .read(voiceSessionProvider)!
              .peers
              .any((peer) => !peer.self),
        ),
      );

      Future<void> publishMicrophone() async {
        await memberState.toggleMute();
        await _waitUntil(
          'both production sessions observe the live microphone',
          () =>
              member.read(voiceSessionProvider)?.muted == false &&
              owner
                      .read(voiceSessionProvider)
                      ?.peers
                      .any((p) => p.id == userId && !p.muted) ==
                  true,
        );
        // ignore: avoid_print
        print('R32 LIVEKIT both production sessions observe microphone on');
      }

      if (_localHardware) await publishMicrophone();
      await ownerState.serverMute(
        channelId: channelId,
        userId: userId,
        muted: true,
      );
      await _waitUntil(
        'member observes moderator microphone lock',
        () =>
            member.read(voiceSessionProvider)?.serverMutedMe == true &&
            member.read(voiceSessionProvider)?.muted == true,
      );
      await expectLater(
        memberState.toggleMute(),
        throwsA(
          isA<GrchatException>().having(
            (error) => error.code,
            'code',
            'MUTED_BY_SERVER',
          ),
        ),
      );
      await ownerState.serverMute(
        channelId: channelId,
        userId: userId,
        muted: false,
      );
      await _waitUntil(
        'member observes release of microphone lock but stays muted',
        () =>
            member.read(voiceSessionProvider)?.serverMutedMe == false &&
            member.read(voiceSessionProvider)?.muted == true,
      );
      // ignore: avoid_print
      print(
        'VOICE-R31 two production rooms joined muted; moderator lock/unlock observed',
      );

      final connection = member.read(connectionProvider);
      final before = connection.socketGeneration;
      // Drop only the member's loopback JSONL connection. LiveKit stays up.
      await File('$_fixtureRoot/cut-B.txt').writeAsString('1200', flush: true);
      await _waitUntil(
        'member reconnects over a new signaling socket',
        () =>
            connection.socketGeneration > before &&
            member.read(connStatusProvider).value == ConnStatus.connected,
      );
      final recovery = member.read(voiceStateProvider.notifier);
      var admitted = false;
      for (var attempt = 0; attempt < 30; attempt++) {
        await recovery.refresh(channelId);
        // The server issues a token only after the new socket owns the lease.
        final token = await _raw(member, 'voice_token', {
          'channel_id': channelId,
        });
        admitted = token['token'] is String;
        if (admitted &&
            recovery.joinedChannelId == channelId &&
            member.read(voiceSessionProvider)?.channelId == channelId) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(admitted, isTrue);
      expect(recovery.joinedChannelId, channelId);
      expect(member.read(voiceSessionProvider)?.channelId, channelId);
      expect(member.read(voiceSessionProvider)?.muted, isTrue);
      // ignore: avoid_print
      print(
        'VOICE-R31 signaling socket changed; room, roster and muted state recovered',
      );

      if (_localHardware) await publishMicrophone();
      final changed = await _ok(owner, 'community_voice_acl_set', {
        'community_id': communityId,
        'channel_id': channelId,
        'voice_level': 'admin',
      });
      expect(changed['voice_level'], 'admin');
      await _waitUntil(
        'member exits on SFU participant removal',
        () => member.read(voiceSessionProvider) == null,
      );
      final memberCoordinator = member.read(mediaCoordinatorProvider.notifier);
      expect(memberCoordinator.activeMedia(), isNull);
      expect(
        memberCoordinator.requestSlot('fixture voice'),
        SessionRequest.free,
      );
      final denied = await _raw(member, 'voice_token', {
        'channel_id': channelId,
      });
      expect(denied['type'], 'error');
      final roster = await _raw(member, 'voice_members', {
        'channel_id': channelId,
      });
      expect(roster['type'], 'error');
      expect(owner.read(voiceSessionProvider)?.channelId, channelId);
      await ownerState.leave();
      expect(
        owner.read(mediaCoordinatorProvider.notifier).activeMedia(),
        isNull,
      );
      // ignore: avoid_print
      print(
        'VOICE-R31 ACL revoke removed member; token and roster denied; both coordinator slots released',
      );
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty || !_reconnectFixture,
    timeout: const Timeout(Duration(minutes: 2)),
  );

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
      if (_localHardware) {
        int previous = 0;
        var increasing = false;
        for (var i = 0; i < 30; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          final track =
              participant()?.audioTrackPublications.firstOrNull?.track;
          final reports = await track?.receiver?.getStats();
          final packets =
              reports
                  ?.where((r) => r.type == 'inbound-rtp')
                  .fold<int>(
                    0,
                    (value, r) =>
                        value +
                        ((r.values['packetsReceived'] as num?)?.toInt() ?? 0),
                  ) ??
              0;
          if (previous > 0 && packets > previous) {
            increasing = true;
            // ignore: avoid_print
            print(
              'R32 LIVEKIT microphone inbound packets $previous -> $packets',
            );
            break;
          }
          previous = packets;
        }
        expect(increasing, isTrue);
      }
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

Future<void> _preview(String phase) async {
  final platform = CameraWindows();
  final cameras = await platform.availableCameras();
  expect(cameras, isNotEmpty);
  expect(CameraLock.acquire(), isTrue);
  int? handle;
  try {
    handle = await platform.createCameraWithSettings(
      cameras.first,
      const MediaSettings(
        resolutionPreset: ResolutionPreset.medium,
        enableAudio: false,
        fps: 30,
      ),
    );
    final size = platform.onCameraInitialized(handle).first;
    final init = platform.initializeCamera(handle);
    final (event, _) = await (
      size,
      init,
    ).wait.timeout(const Duration(seconds: 15));
    expect(event.previewWidth, greaterThan(0));
    expect(event.previewHeight, greaterThan(0));
    // ignore: avoid_print
    print(
      'R32 CAMERA $phase preview ${event.previewWidth}x${event.previewHeight} inputs=${cameras.length}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
  } finally {
    if (handle != null) {
      await platform.dispose(handle).timeout(const Duration(seconds: 15));
    }
    CameraLock.release();
    // ignore: avoid_print
    print('R32 CAMERA $phase disposed and unlocked');
  }
}

Future<void> _inboundVideo(CallState receiver, String phase) async {
  final inbound = RegExp(
    r'^RTP in: audio=(\d+)B/\d+p video=(\d+)B/',
    multiLine: true,
  );
  var previous = 0;
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final sample = inbound.firstMatch(await receiver.diagnosticsSummary());
    if (sample == null) continue;
    final video = int.parse(sample[2]!);
    if (previous > 0 && video > previous) {
      // ignore: avoid_print
      print('R32 CAMERA $phase inbound video bytes $previous -> $video');
      return;
    }
    previous = video;
  }
  fail('No increasing inbound video counter after $phase');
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

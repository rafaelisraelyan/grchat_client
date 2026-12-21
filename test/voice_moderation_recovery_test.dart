import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/voice/voice_state.dart';
import 'package:riverpod/riverpod.dart';

class _Connection extends GrchatConnection {
  final events = StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final requests = <Completer<Map<String, dynamic>>>[];

  @override
  Stream<Map<String, dynamic>> get pushes => events.stream;

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) {
    expect(type, 'voice_members');
    final reply = Completer<Map<String, dynamic>>();
    requests.add(reply);
    return reply.future;
  }

  void reply(int index, {bool? locked, bool peer = false}) {
    requests[index].complete({
      'members': [
        if (locked != null) {'user_id': 'local', 'muted': locked},
        {'user_id': 'remote', 'muted': peer},
      ],
    });
  }
}

class _Connecting extends VoiceState {
  @override
  String get joinedChannelId => 'current';
}

class _Joined extends VoiceSessionState {
  @override
  VoiceSession build() {
    super.build();
    return const VoiceSession(channelId: 'current', title: 'Voice', room: 'v');
  }
}

void main() {
  late ProviderContainer container;
  late VoiceSessionState controller;
  late _Connection wire;

  VoiceSession current() => container.read(voiceSessionProvider)!;
  void lock() => wire.events.add({
    'type': 'voice_muted',
    'channel_id': 'current',
    'user_id': 'local',
  });

  setUp(() {
    wire = _Connection();
    container = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(wire),
        voiceSessionProvider.overrideWith(_Joined.new),
      ],
    );
    container
        .read(sessionProvider.notifier)
        .set(Session(userId: 'local', nick: 'Self', token: 'test'));
    controller = container.read(voiceSessionProvider.notifier);
    addTearDown(() async {
      container.dispose();
      await wire.events.close();
      await wire.dispose();
    });
  });

  test(
    'roster restores a missed moderator lock and never auto-unmutes',
    () async {
      final refresh = controller.refreshChannel('current');
      wire.reply(0, locked: true);
      await refresh;
      expect(current().serverMutedMe, isTrue);
      expect(current().muted, isTrue);
      await expectLater(
        controller.toggleMute(),
        throwsA(isA<GrchatException>()),
      );
      final unlock = controller.refreshChannel('current');
      wire.reply(1, locked: false);
      await unlock;
      expect(current().serverMutedMe, isFalse);
      expect(current().muted, isTrue);
    },
  );

  test(
    'newer push wins over stale roster without losing other locks',
    () async {
      final refresh = controller.refreshChannel('current');
      lock();
      wire.reply(0, locked: false, peer: true);
      await refresh;
      expect(controller.serverMuted, {'local', 'remote'});
      expect(current().serverMutedMe, isTrue);
    },
  );

  test('out-of-order responses cannot roll back newer moderation', () async {
    final slow = controller.refreshChannel('current');
    final fast = controller.refreshChannel('current');
    wire.reply(1, locked: true, peer: true);
    await fast;
    wire.reply(0, locked: false);
    await slow;
    expect(controller.serverMuted, {'local', 'remote'});
    expect(current().serverMutedMe, isTrue);
  });

  test('another channel and missing self row cannot release the mic', () async {
    lock();
    final other = controller.refreshChannel('other');
    wire.reply(0, locked: false);
    await other;
    final partial = controller.refreshChannel('current');
    wire.reply(1);
    await partial;
    expect(controller.serverMuted, contains('local'));
    expect(current().serverMutedMe, isTrue);
  });
  test('moderation survives the gap between signalling and room connect', () {
    final joining = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(wire),
        voiceStateProvider.overrideWith(_Connecting.new),
      ],
    );
    addTearDown(joining.dispose);
    final waiting = joining.read(voiceSessionProvider.notifier);
    expect(joining.read(voiceSessionProvider), isNull);
    lock();
    expect(waiting.serverMuted, contains('local'));
    wire.events.add({
      'type': 'voice_unmuted',
      'channel_id': 'other',
      'user_id': 'local',
    });
    expect(waiting.serverMuted, contains('local'));
  });
}

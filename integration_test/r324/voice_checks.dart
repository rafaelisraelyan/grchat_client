part of 'voice_session_test.dart';

void _check(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

extension _Checks on _Lab {
  Future<void> waitFor(
    String name,
    bool Function() done, {
    int seconds = 14,
  }) async {
    stage = name;
    final limit = Stopwatch()..start();
    while (!done()) {
      if (failed || limit.elapsed.inSeconds >= seconds) throw StateError(name);
      await Future<void>.delayed(const Duration(milliseconds: 75));
    }
    if (failed) throw StateError('callback failure');
  }

  Future<(num, num, num)> readPackets(_Client c) async {
    final sender = c.room!.factory.publisher!;
    final stats = await sender.call('sample');
    _check(
      stats['relay'] == true && stats['active'] == true,
      'inactive sender',
    );
    final rx = await c.inbound!.getReceiverStats();
    final sub = c.room!.factory.subscriber!;
    final rows = await sub.getStats();
    final selected = rows
        .where((r) => r.type == 'transport')
        .map((r) => r.values['selectedCandidatePairId'])
        .nonNulls
        .firstOrNull;
    final pair = rows.firstWhere(
      (r) => r.type == 'candidate-pair' && r.id == selected,
    );
    final local = rows.firstWhere(
      (r) => r.id == pair.values['localCandidateId'],
    );
    _check(
      local.type == 'local-candidate' &&
          local.values['candidateType'] == 'relay',
      'subscriber not relayed',
    );
    return (
      stats['frames'] as num,
      rx?.packetsReceived ?? 0,
      rx?.bytesReceived ?? 0,
    );
  }

  Future<void> flow(String name) async {
    await waitFor(
      '$name-subscribed',
      () => clients.every(
        (c) =>
            c.inbound != null &&
            c.outbound != null &&
            c.other?.identity == clients[1 - c.number].id,
      ),
    );
    stage = name;
    final recovery = Stopwatch()..start();
    for (;;) {
      final status = <String>[];
      var connected = true;
      for (final c in clients) {
        final pc = c.room!.factory.publisher!;
        final info = await pc.call('sample');
        final sub = await c.room!.factory.subscriber!.getConnectionState();
        final ready =
            sub == RTCPeerConnectionState.RTCPeerConnectionStateConnected &&
            info['active'] == true &&
            info['relay'] == true;
        if (!ready) {
          status.add(
            'peer=${c.number} relay=${info['relay']} enabled=${info['active']} sender=${pc.connectionState.name} receiver=${sub?.name}',
          );
          connected = false;
        }
      }
      if (connected) break;
      if (recovery.elapsed.inSeconds >= 12) {
        for (final line in status) {
          debugPrint('VOICE phase=timed-out $line');
        }
        throw StateError('publication timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    debugPrint(
      'VOICE phase=$name media_ready_ms=${recovery.elapsedMilliseconds}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 650));
    final before = await Future.wait(clients.map(readPackets));
    final first = await rpc('stats');
    await Future<void>.delayed(const Duration(seconds: 2));
    final after = await Future.wait(clients.map(readPackets));
    final last = await rpc('stats');
    await ensureNoCapture();
    for (final c in clients) {
      final a = before[c.number], b = after[c.number];
      final tx = b.$1 - a.$1, rx = b.$2 - a.$2;
      _check(tx > 20 && rx > 20 && b.$3 > a.$3, 'missing packets');
      debugPrint(
        'VOICE phase=$name path=$route peer=${c.number} opus=$tx rx=$rx relay=true',
      );
    }
    final inactive = route == 'tcp' ? 'udp' : 'tcp';
    debugPrint(
      'VOICE phase=$name path=$route allocations=${last[route]['allocations']} rtp=${last[route]['rtp'] - first[route]['rtp']} other_rtp=${last[inactive]['rtp'] - first[inactive]['rtp']} refused=${last[route]['refused']} retired=${last[route]['retired']}',
    );
    _check(
      last[route]['allocations'] >= 4 &&
          last[route]['rtp'] > first[route]['rtp'] &&
          last[route]['refused'] == last[route]['retired'] &&
          last[inactive]['refused'] == last[inactive]['retired'] &&
          last[inactive]['rtp'] == first[inactive]['rtp'],
      'unexpected route',
    );
  }

  // Both production publisher and subscriber are native here. Media input
  // remains blocked by the test messenger. Exchange only fixed test bytes.
  Future<void> nativeDataRooms() async {
    stage = 'native-data';
    final before = closedPeers.length;
    final channelsBefore = channels;
    final inputs = opens;
    final rooms = [newRoom(), newRoom()];
    final listeners = <lk.EventsListener<lk.RoomEvent>>[];
    final seen = <int>{};
    final restored = <int>{};

    Future<void> exchange(int round) async {
      seen.clear();
      for (final (i, room) in rooms.indexed) {
        final local = room.localParticipant!;
        await local.publishData([round, i], reliable: true, topic: 'synthetic');
      }
      await waitFor(
        'native-data-$round',
        () => seen.containsAll([round * 2, round * 2 + 1]),
      );
    }

    try {
      for (final (i, room) in rooms.indexed) {
        final listener = room.createListener();
        listeners.add(listener);
        listener.on<lk.RoomReconnectedEvent>((_) => restored.add(i));
        listener.on<lk.DataReceivedEvent>((e) {
          if (e.topic != 'synthetic') return;
          final payload = e.data;
          if (payload.length != 2 || payload[1] != 1 - i) {
            failed = true;
            return;
          }
          seen.add(2 * payload.first + i);
        });
        await room
            .connect(
              'wss://127.0.0.1:${info['port']}',
              clients[i].groupToken,
              connectOptions: options(route),
            )
            .timeout(const Duration(seconds: 22));
      }
      await waitFor(
        'native-pair',
        () => rooms.every((room) => room.remoteParticipants.length == 1),
      );
      await exchange(1);
      await rpc('cut');
      await waitFor('native-resume', () => restored.length == 2, seconds: 31);
      await exchange(2);
      await ensureNoCapture();
    } finally {
      for (final listener in listeners) {
        await listener.dispose();
      }
      for (final room in rooms.reversed) {
        try {
          await room.disconnect();
        } finally {
          await room.dispose();
        }
      }
    }
    await ensureNoCapture();
    final count = closedPeers.length - before;
    final drained = channels - channelsBefore;
    _check(
      !failed &&
          count >= 4 &&
          drained >= 4 &&
          opens == inputs &&
          disposedPeers.length == closedPeers.length &&
          disposedPeers.containsAll(closedPeers),
      'native shutdown',
    );
    debugPrint(
      'VOICE phase=native-data peers=$count channels=$drained delivered=4 reconnects=${restored.length} late=0 capture=0',
    );
  }

  Future<void> run() async {
    await ensureNoCapture(first: true);
    start();
    final a = _Client(this, 0), b = _Client(this, 1);
    clients.addAll([a, b]);
    try {
      for (final c in clients) {
        stage = 'join-${c.number}';
        await c.join().timeout(const Duration(seconds: 22));
        _check(
          c.state!.muted && c.outbound == null && opens == 0,
          'automatic audio publish',
        );
      }
      await waitFor('hello', () => clients.every((c) => c.other != null));
      await ensureNoCapture();
      debugPrint('VOICE phase=join clients=2 listen_only=true synthetic=0');
      for (final c in clients) {
        stage = 'publish-${c.number}';
        await c.controller.toggleMute().timeout(const Duration(seconds: 16));
        _check(
          !c.state!.muted && c.outbound != null,
          'no synthetic publication',
        );
      }
      await flow('initial');
      stage = 'mute-a';
      await a.controller.toggleMute();
      await waitFor(
        'muted',
        () => a.state!.muted && b.other!.audioTrackPublications.single.muted,
      );
      final sender = a.room!.factory.publisher!;
      final off = await sender.call('sample');
      await Future<void>.delayed(const Duration(milliseconds: 750));
      final still = await sender.call('sample');
      _check(
        off['active'] == false && off['frames'] == still['frames'],
        'sender still active',
      );
      await a.controller.toggleMute();
      await waitFor(
        'unmute',
        () => !a.state!.muted && !b.other!.audioTrackPublications.single.muted,
      );
      debugPrint(
        'VOICE phase=mute local=true remote=true frames_while_muted=0',
      );
      await flow('unmuted');

      stage = 'moderation';
      void lockA(bool locked) {
        a.locked = locked;
        for (final c in clients) {
          c.wire.events.add({
            'type': locked ? 'voice_muted' : 'voice_unmuted',
            'channel_id': 'fixture',
            'user_id': a.id,
          });
        }
      }

      lockA(true);
      await waitFor(
        'locked',
        () =>
            a.state!.serverMutedMe &&
            a.state!.muted &&
            b.other!.audioTrackPublications.firstOrNull?.subscribed == false,
      );
      var denied = false;
      try {
        await a.controller.toggleMute();
      } on GrchatException catch (e) {
        denied = e.code == 'MUTED_BY_SERVER';
      }
      _check(denied, 'moderation ignored');
      lockA(false);
      await waitFor(
        'unlocked',
        () => !a.state!.serverMutedMe && a.state!.muted && b.inbound != null,
      );
      _check(
        (await sender.call('sample'))['active'] == false,
        'unlocked without user action',
      );
      await a.controller.toggleMute();
      debugPrint(
        'VOICE phase=moderator denied=true unsubscribed=true manual_restore=true',
      );
      await flow('restored');

      // Additional direct-SFU control, separate from ordinary GRChat moderation.
      stage = 'sdk-mute';
      final publication =
          a.room!.localParticipant!.audioTrackPublications.single;
      await rpc('mute-a', {'track': publication.sid});
      await waitFor(
        'sdk-muted',
        () =>
            publication.track?.muted == true &&
            b.other?.audioTrackPublications.firstOrNull?.muted == true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 650));
      final inactive = await sender.call('sample');
      debugPrint(
        'VOICE phase=sdk-mute local=${publication.track?.muted} remote=true sender_muted=${a.state!.muted} enabled=${inactive['active']}',
      );
      _check(a.state!.muted && inactive['active'] == false, 'stale SDK mute');
      await a.controller.toggleMute();
      await waitFor(
        'sdk-manual-restore',
        () =>
            !a.state!.muted &&
            publication.track?.muted == false &&
            b.other?.audioTrackPublications.firstOrNull?.muted == false,
      );
      _check((await sender.call('sample'))['active'] == true, 'manual restore');
      debugPrint('VOICE phase=sdk-restore manual=true');

      stage = 'signal-cut';
      final prior = await rpc('stats');
      await rpc('cut');
      await waitFor(
        'sdk-reconnect',
        () => clients.every((c) => c.reconnected > 0 && c.reconnecting > 0),
        seconds: 31,
      );
      final connected = await rpc('stats');
      _check(
        connected['accepted'] >= prior['accepted'] + 2,
        'signal did not reconnect',
      );
      debugPrint(
        'VOICE phase=wss recovery_a=${a.reconnected} recovery_b=${b.reconnected}',
      );
      await flow('reconnected');
      stage = 'presence';
      a.wire.restore(rejoin: false);
      b.wire.restore(rejoin: false);
      await waitFor(
        'same-lease',
        () => clients.every(
          (c) => c.wire.joins == 2 && c.state != null && !c.state!.muted,
        ),
      );

      stage = 'loss';
      final stopped = await rpc('pause');
      await Future<void>.delayed(const Duration(milliseconds: 380));
      final frozen = await Future.wait(
        clients.map((c) => c.inbound!.getReceiverStats()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1250));
      final second = await Future.wait(
        clients.map((c) => c.inbound!.getReceiverStats()),
      );
      for (var i = 0; i < 2; i++) {
        _check(
          frozen[i] != null &&
              second[i] != null &&
              frozen[i]!.packetsReceived == second[i]!.packetsReceived,
          'RTP crossed a closed path',
        );
      }
      route = 'tcp';
      final changed = await rpc('path', {'path': route});
      final blocked = changed['udp']['dropped'] - stopped['udp']['dropped'];
      _check(blocked > 0, 'unobserved outage');
      debugPrint('VOICE phase=outage dropped=$blocked udp_rx=0');
      final count = opens;
      for (final c in clients) {
        final old = c.room;
        c.wire.restore(rejoin: true);
        await waitFor(
          'new-lease-${c.number}',
          () =>
              c.room != old &&
              c.room?.factory.path == 'tcp' &&
              c.state != null &&
              c.room?.connectionState == lk.ConnectionState.connected,
          seconds: 22,
        );
        _check(
          c.state!.muted && c.outbound == null && opens == count,
          'unrequested resume',
        );
      }
      debugPrint('VOICE phase=renewal new_rooms=2 manual_restore=true');
      for (final c in clients) {
        await c.controller.toggleMute();
      }
      await flow('switched');
      stage = 'acl';
      await rpc('deny-a');
      await waitFor(
        'grant-removed',
        () =>
            a.room!.localParticipant?.permissions.canPublish == false &&
            b.other!.audioTrackPublications.isEmpty,
      );
      final before = await b.inbound?.getReceiverStats();
      _check(before == null, 'revoked audio remained subscribed');
      await Future<void>.delayed(const Duration(milliseconds: 650));
      final report = await a.room!.factory.publisher!.call('sample');
      debugPrint(
        'VOICE phase=denied enabled=${report['active']} sender_muted=${a.state!.muted} local_tracks=${a.room!.localParticipant!.audioTrackPublications.length}',
      );
      _check(
        !report['active'] && a.state!.muted && a.outbound == null,
        'revoked sender is stale',
      );
      final earlier = opens;
      await a.controller.toggleMute();
      await a.controller.toggleCamera();
      _check(
        a.state!.muted && a.state!.cameraOff && opens == earlier,
        'device opened without publish grant',
      );

      bool allowsOnly(String source) {
        final permissions = a.room!.localParticipant!.permissions;
        return permissions.canPublish &&
            permissions.canPublishSources.length == 1 &&
            permissions.canPublishSources.single.name == source;
      }

      await rpc('camera-a');
      await waitFor('camera-only', () => allowsOnly('CAMERA'));
      await a.controller.toggleMute();
      _check(
        a.state!.muted && opens == earlier,
        'microphone enabled with camera-only grant',
      );
      await rpc('mic-a');
      await waitFor('mic-only', () => allowsOnly('MICROPHONE'));
      await a.controller.toggleCamera();
      _check(
        a.state!.muted && a.state!.cameraOff && opens == earlier,
        'camera requested with microphone-only grant',
      );
      debugPrint(
        'VOICE phase=acl revoked=true remote_unpublished=true sender_muted=true local_tracks=0 wrong_source_opens=0',
      );
      await a.controller.toggleMute();
      _check(
        opens == earlier + 1 && !a.state!.muted,
        'manual republish failed',
      );
      await flow('manual');
      await rpc('camera-a');
      await waitFor(
        'mic-withdrawn',
        () => allowsOnly('CAMERA') && a.state!.muted && b.inbound == null,
      );
      await rpc('grant-a');
      await waitFor(
        'grant-restored',
        () => a.room!.localParticipant!.permissions.canPublishSources.isEmpty,
      );
      _check(
        a.state!.muted && a.outbound == null && opens == earlier + 1,
        'unrequested grant restore',
      );
      debugPrint('VOICE phase=source_acl mic_withdrawn=true still_muted=true');
      await rpc('remove-b');
      await waitFor(
        'removed',
        () => b.state == null && b.wire.leaves > 0 && a.other == null,
      );
      debugPrint('VOICE phase=removed session_cleared=true');
      stage = 'leave';
      await a.controller.leave();
      await waitFor('release', () => peers.isEmpty);
      await ensureNoCapture();
      await checkGroup();
      await nativeDataRooms();
      _check(!failed, 'unexpected async error');
      debugPrint(
        'VOICE phase=release receivers=$receivers synthetic=$opens os_samples=$checks capture=0',
      );
    } finally {
      for (final c in clients.reversed) {
        await c.close();
      }
    }
  }
}

void _runVoiceTest() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('GRCHAT_QA_VOICE');
  const executable = String.fromEnvironment('GRCHAT_QA_TURN_EXE');
  if (!enabled) return;
  testWidgets('Native voice sessions with synthetic publishers', (
    tester,
  ) async {
    if (!kDebugMode ||
        !Platform.isWindows ||
        !await File(executable).exists()) {
      throw StateError('isolated launcher required');
    }
    final env = Platform.environment;
    final ip = env['GRCHAT_QA_LOCAL_V4']!;
    final pipe = _Pipe(
      await Process.start(
        executable,
        ['virtual', 'voice'],
        environment: {
          'GRCHAT_QA_LOCAL_V4': ip,
          'SystemRoot': env['SystemRoot']!,
          'GRCHAT_QA_LIVEKIT_EXE': env['GRCHAT_QA_LIVEKIT_EXE']!,
        },
        includeParentEnvironment: false,
      ),
    );
    _Lab? active;
    _Pipe? monitor;
    try {
      final info = await pipe.read();
      monitor = _Pipe(
        await Process.start(env['GRCHAT_QA_PWSH']!, [
          '-MTA',
          '-NoLogo',
          '-NoProfile',
          '-WindowStyle',
          'Hidden',
          '-File',
          env['GRCHAT_QA_OBSERVER']!,
          '-TargetPid',
          '$pid',
        ]),
      );
      final lab = active = _Lab(pipe, monitor, ip, info);
      final trust = _LocalTrust(info['roots'] as String, info['port'] as int);
      final original = newRoom();
      lab.production = original.roomOptions;
      await original.dispose();
      await HttpOverrides.runWithHttpOverrides(lab.run, trust);
    } catch (error, stack) {
      debugPrint(
        'VOICE failed phase=${active?.stage ?? 'bootstrap'} error=${error.runtimeType}',
      );
      final own = stack
          .toString()
          .split('\n')
          .where(
            (l) =>
                l.contains('package:grchat_client/') ||
                l.contains('voice_session_test.dart:') ||
                l.contains('voice_pub.dart:') ||
                l.contains('voice_group.dart:') ||
                l.contains('voice_checks.dart:'),
          );
      for (final line in own.take(4)) {
        final match = RegExp(r'([a-z_]+\.dart:\d+:\d+)').firstMatch(line);
        if (match != null) debugPrint('VOICE stack=${match.group(1)}');
      }
      throw StateError('Local voice session verification failed');
    } finally {
      if (active != null) {
        await active.end();
      } else {
        await monitor?.close('close');
        await pipe.close('{"op":"close"}');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}

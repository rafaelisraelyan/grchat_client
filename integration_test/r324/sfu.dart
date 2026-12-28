part of 'relay_test.dart';

// Ordinary (non-private) rooms. Credentials exist only for this process tree.
// Disabling the capture track before publishing sends silence. DTX is off so
// that packet counters can demonstrate both directions over the real SFU.
Future<void> _roomTest(String executable, String transport, bool single) async {
  final host = Platform.environment['GRCHAT_QA_LOCAL_V4'];
  if (host == null ||
      InternetAddress.tryParse(host)?.type != InternetAddressType.IPv4) {
    throw StateError('Missing host-only test adapter');
  }
  final fixture = _Fixture(
    await Process.start(
      executable,
      ['virtual', transport],
      environment: {
        'GRCHAT_QA_LOCAL_V4': host,
        'SystemRoot': Platform.environment['SystemRoot']!,
        'GRCHAT_QA_LIVEKIT_EXE': Platform.environment['GRCHAT_QA_LIVEKIT_EXE']!,
      },
      includeParentEnvironment: false,
    ),
  );
  final rooms = <lk.Room>[];
  final tracks = <lk.LocalAudioTrack>[];
  final report = 'ICE sfu $transport media=true single=$single';
  var stage = 'start';
  _Fixture? monitor;
  try {
    final turn = await fixture.read();
    monitor = await _captureMonitor(true, report);
    final sfu = await fixture.read('sfu');
    final tokens = (sfu['tokens'] as List).cast<String>();
    final options = lk.ConnectOptions(
      singlePeerConnection: single,
      rtcConfiguration: lk.RTCConfiguration(
        iceTransportPolicy: lk.RTCIceTransportPolicy.relay,
        iceServers: [
          lk.RTCIceServer(
            urls: ['turn:$host:${turn['port']}?transport=$transport'],
            username: turn['username'] as String,
            credential: turn['credential'] as String,
          ),
        ],
      ),
    );
    for (final token in tokens) {
      stage = 'join-${rooms.length}';
      final room = newRoom();
      rooms.add(room);
      await room
          .connect(
            'ws://127.0.0.1:${sfu['port']}',
            token,
            connectOptions: options,
          )
          .timeout(const Duration(seconds: 24));
    }
    expect(rooms.length, 2);
    for (final room in rooms) {
      stage = 'publish-${tracks.length}';
      final track = await lk.LocalAudioTrack.create();
      tracks.add(track);
      track.mediaStreamTrack.enabled = false;
      await room.localParticipant!.publishAudioTrack(
        track,
        publishOptions: const lk.AudioPublishOptions(dtx: false, red: false),
      );
      expect(track.mediaStreamTrack.enabled, isFalse);
    }
    List<lk.RemoteAudioTrack> remote() => [
      for (final room in rooms)
        for (final peer in room.remoteParticipants.values)
          for (final pub in peer.audioTrackPublications)
            if (pub.track case final lk.RemoteAudioTrack audio) audio,
    ];
    stage = 'subscribe';
    await _until(() => remote().length == 2, const Duration(seconds: 15));
    expect(remote().length, 2);
    Future<List<(num, num, num)>> sample() async {
      final result = <(num, num, num)>[];
      for (var i = 0; i < 2; i++) {
        expect(tracks[i].mediaStreamTrack.enabled, isFalse);
        final tx = await tracks[i].getSenderStats();
        final rx = await remote()[i].getReceiverStats();
        result.add((
          tx?.packetsSent ?? 0,
          rx?.packetsReceived ?? 0,
          rx?.bytesReceived ?? 0,
        ));
      }
      return result;
    }

    Future<void> flow(String phase) async {
      stage = phase;
      final before = await sample();
      final previous = await fixture.read('stats');
      await Future<void>.delayed(const Duration(seconds: 3));
      final after = await sample();
      final current = await fixture.read('stats');
      if (monitor != null) {
        debugPrint(
          '$report phase=$phase os=${jsonEncode(await monitor.read("sample"))}',
        );
      }
      for (var i = 0; i < 2; i++) {
        final tx = after[i].$1 - before[i].$1;
        final rx = after[i].$2 - before[i].$2;
        debugPrint('$report phase=$phase peer=$i tx=$tx rx=$rx');
        expect(tx, greaterThan(0));
        expect(rx, greaterThan(0));
        expect(after[i].$3, greaterThan(before[i].$3));
      }
      debugPrint('$report phase=$phase stats=${jsonEncode(current)}');
      // One relayed transport per room in LiveKit 2.16 single-PC mode.
      // In legacy mode both publisher and subscriber need one each.
      final expected = rooms.length * (single ? 1 : 2);
      expect(current['allocations'], greaterThanOrEqualTo(expected));
      expect(current['rtp'], greaterThan(previous['rtp'] as int));
    }

    await flow('connected');
    stage = 'outage';
    await fixture.read('pause');
    await Future<void>.delayed(const Duration(seconds: 2));
    final resumed = await fixture.read('resume');
    expect(resumed['dropped'], greaterThan(0));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await flow('resumed');
  } catch (error) {
    // The SDK may include a URL/token in an exception. Only record its class.
    debugPrint('$report failedStage=$stage kind=${error.runtimeType}');
    throw StateError('Local SFU verification failed');
  } finally {
    try {
      for (final track in tracks) {
        if (track.isActive) {
          await track.stop();
        } else {
          await track.mediaStreamTrack.stop();
        }
      }
      for (final room in rooms.reversed) {
        await room.disconnect();
        await room.dispose();
      }
    } finally {
      try {
        await _releaseMonitor(monitor, report);
      } finally {
        await fixture.close();
      }
    }
  }
}

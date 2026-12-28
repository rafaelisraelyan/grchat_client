part of 'java_fixture_test.dart';

/// One client at a time. Both clients, the encrypted relays and the Flutter
/// test runner share a process. These are process samples, not allocation data.
final class _ReconnectTimings {
  final retiredUs = <int>[];
  final connectedUs = <int>[];
  final recoveredUs = <int>[];
  final handles = <int>[];
  final rss = <int>[];
  int cpuUs = 0;
  int sentBytes = 0;
  int receivedBytes = 0;
  int discardedBytes = 0;

  void sampleProcess() {
    handles.add(processHandles());
    rss.add(ProcessInfo.currentRss);
  }

  Map<String, Object> summary(_HistoryPeer peer) => {
    'case': 'reconnect-probe',
    'implementation': peer.name,
    'warmup_cycles': 2,
    'retired_reads': retiredUs.length * 2,
    'retire_pair_us': distribution(retiredUs),
    'connected_us': distribution(connectedUs),
    'session_and_cursor_us': distribution(recoveredUs),
    'process_cpu_us': cpuUs,
    'process_handles_every_10': handles,
    'process_rss_bytes_every_10': rss,
    'tls_sent_bytes': sentBytes,
    'tls_received_bytes': receivedBytes,
    'tls_discarded_bytes': discardedBytes,
    'relay_connections_including_warmup_and_setup': peer.gate.connected,
    'relay_overlap': peer.gate.overlaps,
  };

  Future<void> cycle(_HistoryPeer peer, String dm, List<String> ids) async {
    final client = peer.client;
    final gate = peer.gate;
    final endpoint = client.cacheEndpoint;
    final generation = client.socketGeneration;
    final connections = gate.connected;
    expect(endpoint, isNotNull);
    expect(generation, greaterThan(0));
    final pingId = operationId();
    final cpu = processCpuUs();
    final sent = gate.sentBytes;
    final received = gate.receivedBytes;
    final discarded = gate.discardedBytes;
    gate.discardReplies = true;
    final pending = <Future<void>>[];

    // Observe encrypted traffic in each direction after submitting each
    // read. Do not equate packet counts with decrypted message counts.
    Future<void> interrupt(Future<Object?> Function() submit) async {
      final before = gate.sentBytes;
      final replies = gate.discardedBytes;
      pending.add(
        expectLater(
          submit(),
          throwsA(anyOf(isA<StateError>(), isA<NotConnectedException>())),
        ),
      );
      final timer = Stopwatch()..start();
      while (gate.sentBytes == before || gate.discardedBytes == replies) {
        if (timer.elapsed > const Duration(seconds: 5)) {
          fail('No encrypted traffic during pending read');
        }
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }

    await interrupt(() => client.request('ping', reqId: pingId));
    await interrupt(() => peer.chats.historyDm(dm, limit: 2));
    final connected = client.status.firstWhere(
      (s) => s == ConnStatus.connected,
    );
    final timer = Stopwatch()..start();
    gate.cut();
    await Future.wait(pending).timeout(const Duration(seconds: 5));
    retiredUs.add(timer.elapsedMicroseconds);
    await connected.timeout(const Duration(seconds: 10));
    connectedUs.add(timer.elapsedMicroseconds);
    expect(client.socketGeneration, generation + 1);
    expect(client.cacheEndpoint, endpoint);
    expect(gate.accepted, connections + 1);
    expect(gate.connected, connections + 1);
    expect(gate.overlaps, 0);

    final auth = AuthRepository(client)..session = peer.session;
    expect(await auth.ensureSession(), isTrue);
    expect(auth.session?.userId, peer.session.userId);
    // Explicit reuse of an interrupted read's correlation ID must be possible.
    final pong = await client.request('ping', reqId: pingId);
    expect(pong['type'], 'pong');
    expect(pong['req_id'], pingId);
    expect(pong['sig'], isA<String>());
    final page = await peer.chats.historyDm(dm, limit: 2);
    expect(page.map((message) => message.id), ids);
    expect(page.map((message) => message.text), [_text(0), _text(1)]);
    final older = await peer.chats.historyDm(dm, limit: 1, beforeId: ids.last);
    expect(older.single.id, ids.first);
    recoveredUs.add(timer.elapsedMicroseconds);
    cpuUs += processCpuUs() - cpu;
    sentBytes += gate.sentBytes - sent;
    receivedBytes += gate.receivedBytes - received;
    discardedBytes += gate.discardedBytes - discarded;
  }
}

Future<void> _reconnectProbe() async {
  resetFixturePreferences();
  final peers = [
    await _HistoryPeer.open('rust', applicationConnection()),
    await _HistoryPeer.open('dart', _reference()),
  ];
  final opened = await _call(
    peers.first.client,
    peers.first.session,
    'dm_open',
    {'nick': peers.last.session.nick},
  );
  final dm = opened['dm_id'] as String;
  final ids = [
    await peers.first.send(peers.last, dm, 0),
    await peers.last.send(peers.first, dm, 1),
  ];
  expect(ids.toSet(), hasLength(2));
  final timings = {for (final peer in peers) peer: _ReconnectTimings()};
  for (var round = -2; round < 40; round++) {
    for (final peer in round.isEven ? peers : peers.reversed) {
      final sample = round < 0 ? _ReconnectTimings() : timings[peer]!;
      if (round == 0) sample.sampleProcess();
      await sample.cycle(peer, dm, ids);
      if ((round + 1) % 10 == 0) sample.sampleProcess();
    }
  }
  for (var i = 0; i < peers.length; i++) {
    final peer = peers[i];
    expect(peer.pushes[ids[1 - i]], 1);
    expect(peer.gate.connected, 43);
    expect(await peer.chats.pendingMessages(dmId: dm), isEmpty);
    stdout.writeln(jsonEncode(timings[peer]!.summary(peer)));
  }
}

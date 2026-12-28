part of 'java_fixture_test.dart';

/// Both peers speak to Java over the regular scheduler and strict signed TLS.
/// A separate connection for the same synthetic user witnesses the committed
/// mark while the caller receives no replies. No secret is written to output.
Future<void> _readStateProbe() async {
  resetFixturePreferences();
  final peers = [
    await _HistoryPeer.open('rust', applicationConnection()),
    await _HistoryPeer.open('dart', _reference()),
  ];
  for (final peer in peers) {
    expect((await peer.client.serverFeatures())['read_state_v'], 1);
  }
  final opened = await _call(
    peers.first.client,
    peers.first.session,
    'dm_open',
    {'nick': peers.last.session.nick},
  );
  final dm = opened['dm_id'] as String;
  final key = 'd:$dm';
  final ids = <String>[];
  for (var i = 0; i < 4; i++) {
    if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 650));
    ids.add(await peers[i % 2].send(peers[1 - i % 2], dm, i));
  }
  expect(ids.toSet(), hasLength(4));
  for (var i = 0; i < peers.length; i++) {
    final peer = peers[i];
    final firstIncoming = ids[1 - i];
    final lastIncoming = ids[3 - i];
    final client = peer.client;
    final gate = peer.gate;
    final endpoint = client.cacheEndpoint;
    final generation = client.socketGeneration;
    final first = <String, String>{};
    final unavailable = [
      for (var index = 0; index < 64; index++) 'd:${operationId()}',
    ];
    final windows = <int>[];
    final result = <String, int>{};
    final timer = Stopwatch()..start();
    await peer.chats.visitReadPages(
      [...unavailable, key, key],
      current: () => true,
      visit: (page) async {
        windows.add(page.length);
        result.addAll(await peer.chats.readCounts(page, first: first));
      },
    );
    final snapshotUs = timer.elapsedMicroseconds;
    expect(windows, [64, 1]);
    expect(result, {key: 2});
    expect(first, {key: firstIncoming});

    final witness = _reference();
    addTearDown(witness.dispose);
    await witness.connect('127.0.0.1', port);
    final witnessAuth = AuthRepository(witness)..session = peer.session;
    expect(await witnessAuth.ensureSession(), isTrue);
    final changed = witness.pushes
        .firstWhere(
          (message) =>
              message['type'] == 'read_changed' && message['dm_id'] == dm,
        )
        .timeout(const Duration(seconds: 10));
    final discarded = gate.discardedBytes;
    gate.discardReplies = true;
    final pending = expectLater(
      peer.chats.readCounts([key], mark: firstIncoming),
      throwsA(anyOf(isA<StateError>(), isA<NotConnectedException>())),
    );
    expect((await changed)['sig'], isA<String>());
    expect(await ChatRepository(witness, peer.session).readCounts([key]), {
      key: 1,
    });
    final wait = Stopwatch()..start();
    while (gate.discardedBytes == discarded) {
      if (wait.elapsed > const Duration(seconds: 5)) {
        fail('no withheld TLS traffic');
      }
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    final connected = client.status.firstWhere(
      (s) => s == ConnStatus.connected,
    );
    timer.reset();
    gate.cut();
    await pending.timeout(const Duration(seconds: 5));
    final retiredUs = timer.elapsedMicroseconds;
    await connected.timeout(const Duration(seconds: 10));
    expect(client.socketGeneration, generation + 1);
    expect(client.cacheEndpoint, endpoint);
    expect(gate.overlaps, 0);
    final auth = AuthRepository(client)..session = peer.session;
    expect(await auth.ensureSession(), isTrue);
    expect(await peer.chats.readCounts([key], first: first), {key: 1});
    expect(first, {key: lastIncoming});
    final restoredUs = timer.elapsedMicroseconds;
    expect(
      await peer.chats.readCounts([key], mark: lastIncoming, first: first),
      {key: 0},
    );
    expect(first, isEmpty);
    expect(await peer.chats.readCounts([key], first: first), {key: 0});
    expect(first, isEmpty);

    // Retire a multi-page cursor by changing generations inside its first visit.
    var visits = 0;
    await peer.chats.visitReadPages(
      [key, ...unavailable],
      current: () => true,
      visit: (page) async {
        visits++;
        expect(page.length, 64);
        expect(await peer.chats.readCounts(page), {key: 0});
        final online = client.status.firstWhere(
          (s) => s == ConnStatus.connected,
        );
        gate.cut();
        await online.timeout(const Duration(seconds: 10));
        expect(await auth.ensureSession(), isTrue);
      },
    );
    expect(visits, 1);
    expect(client.socketGeneration, generation + 2);
    expect(gate.overlaps, 0);
    expect(await peer.chats.readCounts([key]), {key: 0});
    expect(peer.pushes[firstIncoming], 1);
    expect(peer.pushes[lastIncoming], 1);
    stdout.writeln(
      jsonEncode({
        'case': 'read-state',
        'transport': peer.name,
        'tls_cancel': const bool.fromEnvironment(
          'GRCHAT_EXPERIMENTAL_TLS_CANCEL',
        ),
        'pages': windows,
        'unavailable': unavailable.length,
        'counts': [2, 1, 0],
        'witnessed_commit': true,
        'reconnects': 2,
        'stale_visits': visits - 1,
        'snapshot_us': snapshotUs,
        'retired_us': retiredUs,
        'restored_us': restoredUs,
      }),
    );
  }
}

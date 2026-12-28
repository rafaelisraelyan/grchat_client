part of 'java_fixture_test.dart';

/// Measures one signed page through the ordinary repository. Both clients,
/// their TLS relays and the Flutter test runner share a single OS process.
final class _HistoryTimings {
  final latencyUs = <int>[];
  final projectionUs = <int>[];
  final readyUs = <int>[];
  int cpuUs = 0;
  int totalCpuUs = 0;
  int? initialRss;
  int lastRss = 0;
  int sentBytes = 0;
  int receivedBytes = 0;
  int maxSampledRss = 0;

  Future<List<Message>> page(_HistoryPeer peer, String dm, int size) async {
    final sent = peer.gate.sentBytes;
    final received = peer.gate.receivedBytes;
    initialRss ??= ProcessInfo.currentRss;
    final cpu = processCpuUs();
    final timer = Stopwatch()..start();
    final messages = await peer.chats.historyDm(dm, limit: size);
    final delivered = timer.elapsedMicroseconds;
    // Keep the existing repository-only CPU metric comparable. The total
    // timer includes this sampling call but the projection timer does not.
    final deliveredCpu = processCpuUs();
    final beforeRows = timer.elapsedMicroseconds;
    final rows = HistoryRows()..update(messages);
    final ready = timer.elapsedMicroseconds;
    totalCpuUs += processCpuUs() - cpu;
    cpuUs += deliveredCpu - cpu;
    latencyUs.add(delivered);
    projectionUs.add(ready - beforeRows);
    readyUs.add(ready);
    sentBytes += peer.gate.sentBytes - sent;
    receivedBytes += peer.gate.receivedBytes - received;
    final rss = lastRss = ProcessInfo.currentRss;
    if (rss > maxSampledRss) maxSampledRss = rss;
    expect([
      for (var i = 0; i < rows.current.length; i++) ...rows.current[i].messages,
    ], messages);
    return messages;
  }

  Map<String, Object> summary() => {
    'latency_us': distribution(latencyUs),
    'prepare_rows_us': distribution(projectionUs),
    'request_to_rows_us': distribution(readyUs),
    'process_cpu_us': cpuUs,
    'process_cpu_to_rows_us': totalCpuUs,
    'initial_process_rss_bytes': initialRss!,
    'last_process_rss_bytes': lastRss,
    'peak_sampled_process_rss_bytes': maxSampledRss,
    'tls_sent_bytes': sentBytes,
    'tls_received_bytes': receivedBytes,
  };
}

final class _HistoryPeer {
  _HistoryPeer(this.name, this.client, this.session, this.gate)
    : chats = ChatRepository(client, session);

  final String name;
  final GrchatConnection client;
  final Session session;
  final _TlsGate gate;
  final ChatRepository chats;
  final pushes = <String, int>{};

  static Future<_HistoryPeer> open(String name, GrchatConnection client) async {
    final gate = await _TlsGate.start(port);
    addTearDown(gate.close);
    addTearDown(client.dispose);
    await client.connect('127.0.0.1', gate.port);
    final nick = name + operationId().substring(0, 8);
    final session = await _login(client, nick);
    final peer = _HistoryPeer(name, client, session, gate);
    final events = client.pushes.listen((message) {
      if (message['type'] != 'message_new') return;
      final id = message['message_id'] as String;
      peer.pushes.update(id, (count) => count + 1, ifAbsent: () => 1);
    });
    addTearDown(events.cancel);
    return peer;
  }

  Future<String> send(_HistoryPeer reader, String dm, int index) async {
    final text = _text(index);
    final id = operationId();
    final observed = reader.client.pushes
        .firstWhere(
          (event) =>
              event['type'] == 'message_new' &&
              event['dm_id'] == dm &&
              event['text'] == text,
        )
        .timeout(const Duration(seconds: 10));
    Future<Map<String, dynamic>> request({String? pending}) =>
        chats.messageAction(
          'message_send',
          dmId: dm,
          text: text,
          requestId: pending == null ? id : operationId(),
          expectedPendingId: pending,
        );

    if (index < 98) {
      final reply = await request();
      final push = await observed;
      expect(push['message_id'], reply['message_id']);
      expect(push['sig'], isA<String>());
      return reply['message_id'] as String;
    }

    // Drop the reply only after the other client has seen this exact message.
    // Recover at the same endpoint. Reuse the durable request ID only after
    // an explicit retry. The freshly proposed ID must never reach Java.
    final previous = await reader.chats.historyDm(dm, limit: 2);
    final cursor = previous.last.id;
    final endpoint = client.cacheEndpoint;
    expect(endpoint, isNotNull);
    final generation = client.socketGeneration;
    gate.replies!.pause();
    final interrupted = expectLater(
      request(),
      throwsA(anyOf(isA<StateError>(), isA<NotConnectedException>())),
    );
    final push = await observed;
    expect(push['sig'], isA<String>());
    final reconnected = client.status.firstWhere(
      (s) => s == ConnStatus.connected,
    );
    gate.cut();
    await interrupted;
    await reconnected.timeout(const Duration(seconds: 10));
    expect(client.socketGeneration, greaterThan(generation));
    expect(client.cacheEndpoint, endpoint);
    final auth = AuthRepository(client)..session = session;
    expect(await auth.ensureSession(), isTrue);
    final pending = (await chats.pendingMessages(dmId: dm)).single;
    expect(pending.id, id);
    final replay = await request(pending: pending.id);
    expect(replay['message_id'], push['message_id']);
    expect(await chats.pendingMessages(dmId: dm), isEmpty);

    await expectLater(
      _call(client, session, 'message_send', {
        'request_id': id,
        'dm_id': dm,
        'text': 'different payload',
      }),
      throwsA(
        isA<GrchatException>().having(
          (e) => e.code,
          'code',
          'REQUEST_CONFLICT',
        ),
      ),
    );
    for (final peer in [this, reader]) {
      final older = await peer.chats.historyDm(dm, limit: 1, beforeId: cursor);
      expect(older.single.id, previous.first.id);
      final latest = await peer.chats.historyDm(dm, limit: 2);
      expect(latest.map((m) => m.id), [cursor, push['message_id']]);
    }
    return replay['message_id'] as String;
  }

  Future<void> checkSharedRead(String dm, String lastId) async {
    Future<Map<String, dynamic>> read() => client.request(
      'history',
      fields: {'session_token': session.token, 'dm_id': dm, 'limit': 1},
    );
    final first = read();
    expect(identical(first, read()), isTrue);
    final result = await first;
    expect(result['messages'][0]['message_id'], lastId);
    final next = read();
    expect(identical(first, next), isFalse);
    expect((await next)['messages'][0]['message_id'], lastId);
  }
}

// Distinct prefixes for the server's duplicate filter. The larger variant
// crosses the 256 KiB staging limit without exceeding 2,000 UTF-16 units.
const _historyBodyBytes = bool.fromEnvironment('GRCHAT_LARGE_HISTORY_PROBE')
    ? 3072
    : 1024;
String _text(int index) {
  final count = (_historyBodyBytes - 6) ~/ 2;
  return "${index.toString().padLeft(3, '0')}: ${'Ж' * count}.";
}

Future<void> _historyProbe() async {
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
  final ids = <String>[];
  expect(utf8.encode(_text(0)), hasLength(_historyBodyBytes));
  expect(_text(0).length, lessThanOrEqualTo(2000));
  for (var i = 0; i < 100; i++) {
    // At most one write per author per 1.3 seconds. Keep the real scheduler.
    if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 650));
    ids.add(await peers[i % 2].send(peers[1 - i % 2], dm, i));
  }
  expect(ids.toSet(), hasLength(100));
  for (final peer in peers) {
    await peer.checkSharedRead(dm, ids.last);
    expect(
      await peer.chats.historyDm(dm, limit: 1, beforeId: ids.first),
      isEmpty,
    );
  }

  const sizes = [1, 100];
  final samples = {
    for (final peer in peers)
      for (final size in sizes) (peer, size): _HistoryTimings(),
  };
  // Two warm-up pairs for each page size, then 40 measured pairs.
  // Switch order and wait outside the timed interval to avoid rate delays.
  for (var round = 0; round < 42; round++) {
    for (final size in sizes) {
      await Future<void>.delayed(const Duration(milliseconds: 540));
      for (final peer in round.isEven ? peers : peers.reversed) {
        final sample = round < 2 ? _HistoryTimings() : samples[(peer, size)]!;
        final page = await sample.page(peer, dm, size);
        expect(page.map((message) => message.id), ids.skip(100 - size));
        for (var i = 0; i < page.length; i++) {
          expect(page[i].text, _text(100 - size + i));
        }
      }
    }
  }
  for (var i = 0; i < ids.length; i++) {
    expect(peers[1 - i % 2].pushes[ids[i]], 1);
  }
  for (final entry in samples.entries) {
    final (peer, size) = entry.key;
    stdout.writeln(
      jsonEncode({
        'case': 'history-probe',
        'implementation': peer.name,
        'page_size': size,
        'message_utf8_bytes': _historyBodyBytes,
        'unique_ids': ids.length,
        'verified_incoming_pushes': 50,
        'recovered_confirmations': 1,
        ...entry.value.summary(),
      }),
    );
  }
}

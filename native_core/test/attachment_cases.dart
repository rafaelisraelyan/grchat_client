part of 'java_fixture_test.dart';

/// Forward encrypted bytes unchanged. The fixture can suspend one direction
/// after the last acknowledged chunk to make commit races deterministic.
final class _TlsGate {
  _TlsGate(this._listener);
  final ServerSocket _listener;
  Socket? _downstream;
  Socket? _upstream;
  StreamSubscription<Uint8List>? requests;
  StreamSubscription<Uint8List>? replies;
  int sentBytes = 0;
  int receivedBytes = 0;
  int accepted = 0;
  int connected = 0;
  int overlaps = 0;
  bool discardReplies = false;
  int discardedBytes = 0;

  int get port => _listener.port;

  static Future<_TlsGate> start(
    int targetPort, {
    bool mismatchedHost = false,
  }) async {
    final listener = await ServerSocket.bind(
      mismatchedHost ? '127.0.0.2' : '127.0.0.1',
      0,
    );
    final gate = _TlsGate(listener);
    listener.listen((client) async {
      gate.accepted++;
      if (gate._downstream != null) gate.overlaps++;
      gate.cut();
      gate._downstream = client;
      try {
        final server = await Socket.connect('127.0.0.1', targetPort);
        if (!identical(client, gate._downstream)) {
          server.destroy();
          return;
        }
        gate._upstream = server;
        gate.connected++;
        gate.requests = client.listen(
          (bytes) {
            gate.sentBytes += bytes.length;
            server.add(bytes);
          },
          onDone: server.destroy,
          onError: (_) => server.destroy(),
        );
        gate.replies = server.listen(
          (bytes) {
            gate.receivedBytes += bytes.length;
            if (gate.discardReplies) {
              gate.discardedBytes += bytes.length;
            } else {
              client.add(bytes);
            }
          },
          onDone: client.destroy,
          onError: (_) => client.destroy(),
        );
      } catch (_) {
        client.destroy();
      }
    });
    return gate;
  }

  void cut() {
    discardReplies = false;
    unawaited(requests?.cancel());
    unawaited(replies?.cancel());
    requests = null;
    replies = null;
    _upstream?.destroy();
    _downstream?.destroy();
    _upstream = null;
    _downstream = null;
  }

  Future<void> close() async {
    cut();
    await _listener.close();
  }
}

Future<void> _exerciseAttachments(
  GrchatConnection client,
  Session account,
  _TlsGate gate,
  GrchatConnection observer,
  Session peer,
  String dm,
) async {
  final native = client is NativeGrchatConnection;
  final features = await client.serverFeatures();
  expect(features['multi_attachment_v'], 1);
  expect(features['file_transfer_v'], 1);
  final api = FileApi(
    client,
    account,
    recovery: () => features['file_recovery_v'] == 1,
  );
  final reader = FileApi(observer, peer, transfers: () => true);
  final prefs = await SharedPreferences.getInstance();
  final root = await Directory.systemTemp.createTemp('grchat-files-');
  addTearDown(() => root.delete(recursive: true));
  final primary = File('${root.path}/first.txt');
  final second = File('${root.path}/second.txt');
  final original = Uint8List.fromList(List.generate(270419, (i) => i % 251));
  final changed = Uint8List.fromList(original)..last ^= 1;
  final marker = utf8.encode('second attachment');
  await primary.writeAsBytes(original);
  await second.writeAsBytes(marker);
  final caption = 'batch-${operationId()}';

  Future<void> send({
    Digest? reviewed,
    bool Function()? active,
    void Function(double done)? progress,
  }) => api.uploadFiles(
    dmId: dm,
    text: caption,
    active: active ?? () => true,
    onProgress: progress,
    paths: [primary.path, second.path],
    files: [
      (
        name: 'first.txt',
        length: original.length,
        mime: 'text/plain',
        digest: reviewed,
        open: primary.openRead,
      ),
      (
        name: 'second.txt',
        length: marker.length,
        mime: 'text/plain',
        digest: sha256.convert(marker),
        open: second.openRead,
      ),
    ],
  );

  Matcher code(String value) =>
      throwsA(isA<GrchatException>().having((e) => e.code, 'code', value));
  Future<List<Message>> records() async =>
      (await ChatRepository(observer, peer).historyDm(dm))
          .where((m) => m.text == caption)
          .toList();

  // Interrupt a partial transfer. No receipt or automatically replayed write.
  var active = true;
  await expectLater(
    send(active: () => active, progress: (_) => active = false),
    throwsA(isA<MediaTransferCancelled>()),
  );
  expect(prefs.getKeys(), isEmpty);
  await primary.writeAsBytes(changed);
  await expectLater(
    send(reviewed: sha256.convert(original)),
    code('BAD_DIGEST'),
  );
  expect(prefs.getKeys(), isEmpty);
  await primary.writeAsBytes(original);

  // The receiving account withdraws permission after all data has arrived.
  final finished = Completer<void>();
  final denied = expectLater(
    send(
      progress: (done) {
        if (done == 1) {
          gate.requests!.pause();
          finished.complete();
        }
      },
    ),
    code('NOT_MEMBER'),
  );
  await finished.future.timeout(const Duration(seconds: 15));
  Future<void> block(bool value) async {
    await _call(observer, peer, 'account_block', {
      'nick': account.nick,
      'blocked': value,
    });
  }

  try {
    await block(true);
  } finally {
    gate.requests!.resume();
  }
  await denied;
  await block(false);
  expect(prefs.getKeys(), isEmpty);
  expect(await records(), isEmpty);

  // Lose the acknowledgement only after the other client observes the push.
  final observed = observer.pushes.firstWhere(
    (message) =>
        message['type'] == 'message_new' &&
        message['dm_id'] == dm &&
        message['text'] == caption,
  );
  final pending = expectLater(
    send(
      progress: (done) {
        if (done == 1) gate.replies!.pause();
      },
    ),
    code('BATCH_PENDING'),
  );
  await observed.timeout(const Duration(seconds: 15));
  final generation = client.socketGeneration;
  final connected = client.status.firstWhere((s) => s == ConnStatus.connected);
  gate.cut();
  await pending;
  await connected.timeout(const Duration(seconds: 10));
  expect(client.socketGeneration, greaterThan(generation));
  final auth = AuthRepository(client)..session = account;
  expect(await auth.ensureSession(), isTrue);
  expect(prefs.getKeys(), hasLength(1));
  expect(await records(), hasLength(1));

  // Same filename and length, new content. The original receipt must survive
  // until the user explicitly selects the original stream a second time.
  await primary.writeAsBytes(changed);
  final progress = <double>[];
  final timer = Stopwatch()..start();
  await send(progress: progress.add);
  timer.stop();
  expect(progress.last, 1);
  expect(progress, orderedEquals([...progress]..sort()));
  expect(progress, hasLength(native ? 4 : 13));
  expect(prefs.getKeys(), hasLength(1));
  await primary.writeAsBytes(original);
  await send(progress: (_) => fail('receipt replay sent new bytes'));
  expect(prefs.getKeys(), isEmpty);
  final saved = await records();
  expect(saved, hasLength(2));
  for (final (message, bytes) in [
    (saved.first, original),
    (saved.last, changed),
  ]) {
    expect(message.attachments, hasLength(2));
    final data = await reader.download(message.attachments.first.fileId);
    expect(sha256.convert(data), sha256.convert(bytes));
  }
  stdout.writeln(
    jsonEncode({
      'case': 'attachment-parity',
      'implementation': native ? 'rust' : 'dart',
      'bytes': original.length + marker.length,
      'progress_callbacks': progress.length,
      'single_sample_us': timer.elapsedMicroseconds,
      'confirmed_messages': saved.length,
      'file_recovery_v': features['file_recovery_v'] == 1,
    }),
  );
}

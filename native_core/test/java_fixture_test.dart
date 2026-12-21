// Deliberately separate from the hermetic Flutter test suite.
// The fixture is mandatory here. No server, CA or bridge means a failed run.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/history_rows.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/native_core/generated/api.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/transport/server_sign.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/native_core/fixture_preferences.dart';
import '../../test/stage2b_live_test.dart' show mailCode;
import 'windows_metrics.dart';

part 'attachment_cases.dart';
part 'history_probe.dart';
part 'read_state_probe.dart';
part 'reconnect_probe.dart';

const port = int.fromEnvironment('GRCHAT_STAGE2B_PORT');
const testId = String.fromEnvironment('GRCHAT_FIXTURE_SHA');

Future<Session> _login(GrchatConnection client, String nick) async {
  final auth = AuthRepository(client);
  final address = '$nick@example.test';
  final password = 'Fixture!$nick';
  expect(
    await auth.register(nick: nick, email: address, password: password),
    isTrue,
  );
  await auth.verifyEmail(email: address, code: await mailCode(address));
  return auth.login(login: nick, password: password);
}

Future<Map<String, dynamic>> _call(
  GrchatConnection client,
  Session session,
  String verb,
  Map<String, dynamic> fields,
) async {
  final reply = await client.request(
    verb,
    fields: {...fields, 'session_token': session.token},
  );
  if (reply['type'] == 'error') throw GrchatException(reply['code'] as String);
  return reply;
}

GrchatConnection _reference() => GrchatConnection(
  verifier: (line) async =>
      await checkServerEnvelopeSig(line) == ServerSigCheck.ok
      ? ServerSigCheck.ok
      : ServerSigCheck.bad,
);

Future<void> _resumeMedia(
  GrchatConnection client,
  Session session,
  String dm,
  FileApi files,
) async {
  final directory = await Directory.systemTemp.createTemp('grchat-ffi-');
  addTearDown(() => directory.delete(recursive: true));
  final input = File('${directory.path}/source.m4a');
  final content = Uint8List(1048771);
  for (var i = 0; i < content.length; i++) {
    content[i] = i % 251;
  }
  await input.writeAsBytes(content);
  final digest = sha256.convert(content);
  final uploadId = operationId();
  final media = MediaMessageMetadata.voice(
    durationMs: 1000,
    waveform: [0, 128, 255],
  );
  final offer = await _call(client, session, 'file_offer', {
    'dm_id': dm,
    'filename': 'voice_message.m4a',
    'size_bytes': content.length,
    'mime': 'audio/mp4',
    'upload_id': uploadId,
    'media': media.toOfferJson(digest.toString()),
  });
  final fileId = offer['file_id'] as String;
  final chunkSize = offer['chunk_size'] as int;
  final prefix = await _call(client, session, 'file_chunk', {
    'file_id': fileId,
    'index': 0,
    'data': base64Encode(Uint8List.sublistView(content, 0, chunkSize)),
  });
  expect(prefix['received_bytes'], chunkSize);
  final progress = <double>[];
  Future<void> upload() => files.uploadMedia(
    channelId: null,
    dmId: dm,
    file: input,
    media: media,
    uploadId: uploadId,
    onProgress: progress.add,
  );
  await upload();
  expect(progress.first, chunkSize / content.length);
  expect(progress.last, 1);
  expect(progress, orderedEquals([...progress]..sort()));
  progress.clear();
  await upload();
  expect(progress, [1]);
  final history = await _call(client, session, 'history', {
    'dm_id': dm,
    'limit': 50,
  });
  final records = (history['messages'] as List)
      .expand((message) => message['attachments'] as List? ?? const [])
      .where((attachment) => attachment['file_id'] == fileId);
  expect(records, hasLength(1));
  final attachment = Attachment.fromJson(
    records.single as Map<String, dynamic>,
  );
  final output = File('${directory.path}/download.part');
  final cancel = MediaTransferCancellation();
  await expectLater(
    files.downloadTo(
      attachment,
      output,
      cancel,
      onProgress: (done) {
        if (done > 0 && done < 1) cancel.cancel();
      },
    ),
    throwsA(isA<MediaTransferCancelled>()),
  );
  expect(await output.exists(), isFalse);
  expect(await directory.list().length, 1);
  final lateCancel = MediaTransferCancellation();
  await files.downloadTo(
    attachment,
    output,
    lateCancel,
    onProgress: (done) {
      if (done == 1) lateCancel.cancel();
    },
  );
  expect(lateCancel.isCancelled, isTrue);
  expect(await sha256.bind(output.openRead()).single, digest);
  await expectLater(
    files.downloadTo(attachment, output, MediaTransferCancellation()),
    throwsA(isA<GrchatException>()),
  );
  expect(await sha256.bind(output.openRead()).single, digest);
  expect(await directory.list().length, 2);
  final mediaOutput = File('${directory.path}/verified.m4a');
  MediaMessageMetadata metadata(String hash) =>
      MediaMessageMetadata.fromJson(media.toOfferJson(hash))!;
  await expectLater(
    files.downloadMedia(attachment, metadata('0' * 64), mediaOutput),
    throwsA(
      isA<GrchatException>().having(
        (error) => error.code,
        'integrity',
        'MEDIA_HASH_MISMATCH',
      ),
    ),
  );
  expect(await mediaOutput.exists(), isFalse);
  expect(await directory.list().length, 2);
  await files.downloadMedia(
    attachment,
    metadata(digest.toString()),
    mediaOutput,
  );
  expect(await sha256.bind(mediaOutput.openRead()).single, digest);
  expect(await directory.list().length, 3);
}

void main() {
  setUpAll(() {
    expect(port, greaterThan(0));
    expect(testId, matches(RegExp(r'^[a-f0-9]{40}$')));
    expect(const bool.fromEnvironment('GRCHAT_REQUIRE_SIGNED'), isTrue);
    expect(nativeCoreEnabled, isTrue);
    expect(Platform.isWindows, isTrue);
  });

  test(
    'signed read-state restoration after a lost mark confirmation',
    _readStateProbe,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  if (const bool.fromEnvironment('GRCHAT_HISTORY_PROBE')) {
    test(
      'signed history pages and lost confirmations across reconnect',
      _historyProbe,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }

  if (const bool.fromEnvironment('GRCHAT_RECONNECT_PROBE')) {
    test(
      'signed reconnect retires pending reads and recovers the same session',
      _reconnectProbe,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }

  if (const bool.fromEnvironment('GRCHAT_EXPERIMENTAL_TLS_CANCEL')) {
    test(
      'cancelable TLS rejects an unknown issuer and mismatched host',
      () async {
        // The ephemeral fixture certificate has exactly the IP SAN 127.0.0.1.
        final gate = await _TlsGate.start(port, mismatchedHost: true);
        addTearDown(gate.close);
        for (final (host, target, debug) in [
          ('127.0.0.1', port, false),
          ('127.0.0.2', gate.port, true),
        ]) {
          final client = GrchatConnection(isDebug: debug);
          try {
            await expectLater(
              client.connect(host, target).timeout(const Duration(seconds: 5)),
              throwsA(isA<HandshakeException>()),
            );
            expect(client.socketGeneration, 0);
          } finally {
            await client.dispose();
          }
        }
        expect(gate.connected, 1);
        expect(gate.receivedBytes, greaterThan(0));
      },
    );

    test(
      'a rejected signature still expires at the existing request deadline',
      () async {
        var rejected = 0;
        final client = GrchatConnection(
          verifier: (line) async {
            final check = await checkServerSig(line, '1' * 64);
            if (check == ServerSigCheck.bad) rejected++;
            return check;
          },
        );
        addTearDown(client.dispose);
        await client.connect('127.0.0.1', port);
        const id = 'rejected-signature-ping';
        final timer = Stopwatch()..start();
        await expectLater(
          client.request('ping', reqId: id),
          throwsA(isA<TimeoutException>()),
        );
        expect(
          timer.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 14900)),
        );
        expect(rejected, greaterThan(0));
        expect(client.isOpen, isTrue);
        await expectLater(client.request('ping', reqId: id), throwsStateError);
      },
      timeout: const Timeout(Duration(seconds: 35)),
    );
  }

  test(
    'FFI and reference transport exchange signed requests and pushes with Java',
    () async {
      final native = applicationConnection();
      final reference = _reference();
      resetFixturePreferences();
      final proxy = await _TlsGate.start(port);
      final referenceProxy = await _TlsGate.start(port);
      addTearDown(proxy.close);
      addTearDown(referenceProxy.close);
      addTearDown(reference.dispose);
      addTearDown(native.dispose);
      expect(native, isA<NativeGrchatConnection>());
      await Future.wait([
        native.connect('127.0.0.1', proxy.port),
        reference.connect('127.0.0.1', referenceProxy.port),
      ]);
      final run = operationId().substring(0, 8);
      final sender = await _login(native, 'u$run');
      final peer = await _login(reference, 'v$run');
      final opened = await _call(native, sender, 'dm_open', {
        'nick': peer.nick,
      });
      final dm = opened['dm_id'] as String;
      for (final (source, account, destination) in [
        (native, sender, reference),
        (reference, peer, native),
      ]) {
        final received = destination.pushes
            .firstWhere(
              (msg) => msg['type'] == 'message_new' && msg['dm_id'] == dm,
            )
            .timeout(const Duration(seconds: 5));
        final payload = 'Привет из GRChat $run';
        final sent = await _call(source, account, 'message_send', {
          'dm_id': dm,
          'text': payload,
          'request_id': operationId(),
        });
        final push = await received;
        expect(push['text'], payload);
        expect(push['message_id'], sent['message_id']);
        expect(push['sig'], isA<String>());
      }
      for (final (client, account) in [(native, sender), (reference, peer)]) {
        final history = await _call(client, account, 'history', {
          'dm_id': dm,
          'limit': 50,
        });
        expect(history['messages'], hasLength(2));
      }

      final old = native.socketGeneration;
      final recovered = native.status.firstWhere(
        (s) => s == ConnStatus.connected,
      );
      proxy.cut();
      await recovered.timeout(const Duration(seconds: 8));
      expect(native.socketGeneration, greaterThan(old));
      final auth = AuthRepository(native)..session = sender;
      expect(await auth.ensureSession(), isTrue);
      final history = await _call(native, sender, 'history', {
        'dm_id': dm,
        'limit': 50,
      });
      expect(history['messages'], hasLength(2));
      final firstPage = await _call(native, sender, 'history', {
        'dm_id': dm,
        'limit': 1,
      });
      final messageId = firstPage['messages'][0]['message_id'] as String;
      final older = await _call(native, sender, 'history', {
        'dm_id': dm,
        'limit': 1,
        'before_id': messageId,
      });
      expect(older['messages'], hasLength(1));
      expect(older['messages'][0]['message_id'], isNot(messageId));
      final chats = ChatRepository(native, sender);
      final dialogs = await chats.dmList();
      final thread = dialogs.singleWhere((thread) => thread.id == dm);
      expect(thread.lastMessageId, messageId);
      expect(
        thread.members.any((member) => member.userId == peer.userId),
        isTrue,
      );
      final page = await chats.historyDm(dm, limit: 1, beforeId: messageId);
      expect(page.single.id, older['messages'][0]['message_id']);

      final sample = Uint8List.fromList(List.generate(270419, (i) => i % 251));
      final files = FileApi(native, sender, transfers: () => true);
      await files.upload(
        channelId: null,
        dmId: dm,
        filename: 'test.txt',
        bytes: sample,
        mime: 'text/plain',
      );
      final index = await _call(native, sender, 'history', {
        'dm_id': dm,
        'limit': 1,
      });
      final fileId =
          index['messages'][0]['attachments'][0]['file_id'] as String;
      for (final (client, account) in [(native, sender), (reference, peer)]) {
        final reader = FileApi(client, account, transfers: () => true);
        expect(
          sha256.convert(await reader.download(fileId)),
          sha256.convert(sample),
        );
      }
      await _resumeMedia(native, sender, dm, files);
      await _exerciseAttachments(
        reference,
        peer,
        referenceProxy,
        native,
        sender,
        dm,
      );
      await _exerciseAttachments(native, sender, proxy, reference, peer, dm);
      expect(sender.sessionId, isNotNull);
      await _call(native, sender, 'session_revoke', {
        'session_id': sender.sessionId,
      });
      expect(await auth.ensureSession(), isFalse);
      expect(auth.session, isNull);
      await native.dispose();
      await expectLater(
        native.request('ping'),
        throwsA(isA<NotConnectedException>()),
      );
    },
    timeout: const Timeout(Duration(seconds: 180)),
  );

  test(
    'real FRB rejects invalid input and closes an outstanding poll',
    () async {
      final primer = applicationConnection();
      try {
        await primer.connect('127.0.0.1', port);
      } finally {
        await primer.dispose();
      }
      final ca = await File(const String.fromEnvironment('GRCHAT_DEV_CA'))
          .readAsBytes();
      Future<Transport> open(String host) => openTransport(
        host: host,
        port: port,
        publicKey: serverSignPublicKeyHex,
        requireSigned: true,
        fixtureCaPem: ca,
        maxQueued: 16,
      );
      await expectLater(open('test.invalid'), throwsA(TransportFault.invalid));
      final transport = await open('127.0.0.1');
      try {
        while (true) {
          final batch = await transport.nextBatch().timeout(
            const Duration(seconds: 5),
          );
          expect(batch, isNotEmpty);
          if (batch.any((event) => event.kind == TransportKind.connected)) {
            break;
          }
        }
        final generation = transport.liveGeneration();
        expect(generation, 1);
        final plan = transport.splitHistory(generation: generation, limit: 5);
        try {
          expect(plan.advance()!.limit, 2);
          final older = plan.advance(ids: ['4', '5'])!;
          expect(older.limit, 3);
          expect(older.beforeId, '4');
          expect(plan.advance(ids: ['1', '2', '3']), isNull);
          expect(() => plan.advance(), throwsA(TransportFault.invalid));
        } finally {
          plan.dispose();
        }
        expect(
          () => transport.submit(
            generation: generation,
            verb: 'ping',
            fields: '{}',
            reqId: '__ka0',
          ),
          throwsA(TransportFault.invalid),
        );
        final ticket = transport.submit(
          generation: generation,
          verb: 'ping',
          fields: '{"v":7}',
        );
        final rejection = (await transport.nextBatch()).single;
        expect(rejection.ticket, ticket);
        expect(rejection.kind, TransportKind.rejected);
        expect(rejection.fault, TransportFault.invalid);
        final stale = transport.splitHistory(generation: generation, limit: 3);
        try {
          expect(stale.advance()!.limit, 1);
          final poll = transport.nextBatch();
          await Future.wait([transport.close(), transport.close()]);
          expect(await poll, isEmpty);
          expect(
            () => stale.advance(ids: ['old']),
            throwsA(TransportFault.offline),
          );
        } finally {
          stale.dispose();
        }
        expect(transport.liveGeneration(), 0);
        expect(
          () => transport.submit(
            generation: generation,
            verb: 'ping',
            fields: '{}',
          ),
          throwsA(TransportFault.offline),
        );
      } finally {
        await transport.close();
        transport.dispose();
        expect(transport.isDisposed, isTrue);
      }
    },
    timeout: const Timeout(Duration(seconds: 25)),
  );

  test(
    'transport sample with the same signed ping payload and caller IDs',
    () async {
      for (final implementation in ['dart', 'rust']) {
        final client = implementation == 'rust'
            ? applicationConnection()
            : _reference();
        try {
          await client.connect('127.0.0.1', port);
          final us = <int>[];
          for (var i = 0; i < 17; i++) {
            final timer = Stopwatch()..start();
            final result = await client.request('ping', reqId: 'sample$i');
            final elapsed = timer.elapsedMicroseconds;
            expect(result['type'], 'pong');
            expect(result['req_id'], 'sample$i');
            if (i > 1) us.add(elapsed);
          }
          us.sort();
          int percentile(double p) => us[(us.length * p).ceil() - 1];
          // No envelope, identifying fields, user data or credentials in logs.
          stdout.writeln(
            jsonEncode({
              'server': testId,
              'implementation': implementation,
              'n': us.length,
              'p50_us': percentile(.50),
              'p95_us': percentile(.95),
              'p99_us': percentile(.99),
              'rss_bytes': ProcessInfo.currentRss,
            }),
          );
        } finally {
          await client.dispose();
        }
      }
    },
  );
}

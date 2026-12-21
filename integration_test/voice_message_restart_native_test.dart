import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
const _run = String.fromEnvironment('GRCHAT_VOICE_RESTART_RUN');
const _phase = String.fromEnvironment('GRCHAT_VOICE_RESTART_PHASE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Launch twice with the same fixture and run ID. The prepare runner may
  // close completely before verify starts and signs in to the same account.
  test(
    'Voice note survives a Windows process restart ($_phase)',
    () async {
      expect(RegExp(r'^[a-f0-9]{12}$').hasMatch(_run), isTrue);
      expect(_phase, anyOf('prepare', 'verify'));
      final config = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final handoff = File('$_fixtureRoot/voice-restart-$_run.json');
      // Keep the fixture path as compact as the regular application cache.
      // The Windows Media Foundation URL resolver has a legacy path limit.
      final cache = Directory('$_fixtureRoot/a$_run');
      final receiverNick = 'restart_b_$_run';
      final recipient = ProviderContainer(
        overrides: [
          connectionProvider.overrideWith((ref) {
            final connection = GrchatConnection(
              devCaPath: config['ca'] as String,
            );
            ref.onDispose(connection.dispose);
            return connection;
          }),
          mediaDiskCacheProvider.overrideWithValue(
            MediaDiskCache(root: () async => cache),
          ),
        ],
      );
      addTearDown(recipient.dispose);
      await recipient
          .read(connectionProvider)
          .connect('127.0.0.1', ports['B'] as int);
      if (_phase == 'prepare') {
        expect(await handoff.exists(), isFalse);
        await _prepare(
          config,
          ports['A'] as int,
          recipient,
          receiverNick,
          handoff,
        );
      } else {
        await _verify(recipient, receiverNick, handoff, cache);
      }
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty || _run.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<void> _prepare(
  Map<String, dynamic> config,
  int senderPort,
  ProviderContainer recipient,
  String receiverNick,
  File handoff,
) async {
  final random = Random.secure();
  final password = base64UrlEncode(
    List.generate(24, (_) => random.nextInt(256)),
  );
  final email = '$receiverNick@feature-fixture.invalid';
  final auth = recipient.read(authRepositoryProvider);
  await auth.register(nick: receiverNick, email: email, password: password);
  final inbox = File(config['mail'] as String);
  final prefix = '$email\t';
  String? code;
  for (var attempt = 0; attempt < 100 && code == null; attempt++) {
    if (await inbox.exists()) {
      for (final line in await inbox.readAsLines()) {
        if (line.startsWith(prefix)) {
          code = line.substring(prefix.length).trim();
        }
      }
    }
    if (code == null) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
  if (code == null) throw StateError('Test inbox did not deliver the code');
  await auth.verifyEmail(email: email, code: code);
  final session = await auth.login(login: receiverNick, password: password);
  recipient.read(sessionProvider.notifier).set(session);

  final sender = await openMediaFixtureAccount(
    config,
    senderPort,
    'restart_a_$_run',
  );
  addTearDown(sender.dispose);
  final dm = await sender.read(chatRepositoryProvider).openDm(receiverNick);
  final capture = sender.read(mediaCaptureProvider.notifier);
  addTearDown(capture.cancel);
  await capture.startVoice('d:$dm');
  expect(sender.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
  await Future<void>.delayed(const Duration(seconds: 3));
  await capture.stop();
  expect(sender.read(mediaCaptureProvider).phase, MediaCapturePhase.preview);
  final draft = sender.read(mediaCaptureProvider).draft!;
  expect(draft.waveform, isNotEmpty);
  expect(draft.byteLength, greaterThan(1024));
  final pushed = recipient
      .read(connectionProvider)
      .pushes
      .firstWhere(
        (event) => event['type'] == 'message_new' && event['dm_id'] == dm,
      )
      .timeout(const Duration(seconds: 10));
  await sender
      .read(fileApiProvider)
      .uploadMedia(
        channelId: null,
        dmId: dm,
        file: draft.file,
        media: MediaMessageMetadata.voice(
          durationMs: draft.duration.inMilliseconds,
          waveform: draft.waveform,
        ),
        uploadId: 'c0d30000-0000-4000-8004-$_run',
      );
  final received = Message.fromJson(await pushed);
  expect(received.media?.waveform, draft.waveform);
  await capture.markSent(draft);
  expect(await draft.file.exists(), isFalse);
  // The handoff stays inside the disposable R3 fixture. It carries a test
  // password for a fresh login, with no session token or saved media.
  await handoff.writeAsString(
    jsonEncode({
      'prepare_pid': pid,
      'password': password,
      'account': session.userId,
      'dm': dm,
      'message': received.id,
      'bytes': draft.byteLength,
    }),
    flush: true,
  );
  // ignore: avoid_print
  print(
    'VOICE_RESTART_PREPARE pid=$pid committed_bytes=${draft.byteLength} '
    'duration_ms=${draft.duration.inMilliseconds}',
  );
}

Future<void> _verify(
  ProviderContainer recipient,
  String receiverNick,
  File handoff,
  Directory cache,
) async {
  expect(await cache.exists(), isFalse);
  final saved =
      jsonDecode(await handoff.readAsString()) as Map<String, dynamic>;
  await handoff.delete();
  final preparePid = saved['prepare_pid'] as int;
  expect(pid, isNot(preparePid));
  final session = await recipient
      .read(authRepositoryProvider)
      .login(login: receiverNick, password: saved['password'] as String);
  expect(session.userId == saved['account'], isTrue);
  recipient.read(sessionProvider.notifier).set(session);
  final history = await recipient
      .read(chatRepositoryProvider)
      .historyDm(saved['dm'] as String);
  final note = history.singleWhere((message) => message.id == saved['message']);
  expect(note.media?.kind, MediaMessageKind.voice);
  expect(note.mediaAttachment?.sizeBytes, saved['bytes']);
  expect(await cache.exists(), isFalse);

  addTearDown(() async {
    if (await cache.exists()) await cache.delete(recursive: true);
  });
  final playback = recipient.read(mediaPlaybackProvider.notifier);
  addTearDown(playback.stop);
  expect(recipient.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.idle);
  await playback.toggle(note);
  expect(
    recipient.read(mediaPlaybackProvider).phase,
    MediaPlaybackPhase.playing,
  );
  final mediaFiles = await cache
      .list(recursive: true)
      .where((entry) => entry is File && entry.path.endsWith('.m4a'))
      .cast<File>()
      .toList();
  final media = mediaFiles.single;
  expect(await media.length(), saved['bytes']);
  expect(
    (await sha256.bind(media.openRead()).first).toString(),
    note.media?.sha256,
  );
  var position = Duration.zero;
  for (
    var attempt = 0;
    attempt < 30 && position.inMilliseconds < 300;
    attempt++
  ) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    position = recipient.read(mediaPlaybackProvider).position;
  }
  expect(position.inMilliseconds, greaterThanOrEqualTo(300));
  // ignore: avoid_print
  print(
    'VOICE_RESTART_VERIFY prepare_pid=$preparePid pid=$pid tls_history=true '
    'sha_verified_bytes=${await media.length()} path_chars=${media.path.length} '
    'position_ms=${position.inMilliseconds}',
  );
}

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_edit.dart';
import 'package:grchat_client/src/media/media_playback.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Windows trims a real video note and delivers the derived clip to a second account',
    () async {
      final config = jsonDecode(
        await File('$_fixtureRoot/ready.json').readAsString(),
      ) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final nonce = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(
        config,
        ports['A'] as int,
        'polish_a_$nonce',
      );
      addTearDown(a.dispose);
      final peer = 'polish_b_$nonce';
      final b = await openMediaFixtureAccount(config, ports['B'] as int, peer);
      addTearDown(b.dispose);
      final dmId = await a.read(chatRepositoryProvider).openDm(peer);

      final capture = a.read(mediaCaptureProvider.notifier);
      addTearDown(capture.cancel);
      final cameras = await capture.videoCameras();
      expect(cameras, isNotEmpty);
      await capture.startVideo('d:$dmId', cameraId: cameras.first.id);
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
      await Future<void>.delayed(const Duration(milliseconds: 3500));
      await capture.stop();
      final state = a.read(mediaCaptureProvider);
      expect(state.phase, MediaCapturePhase.preview, reason: state.error);
      expect(state.videoPreview, isNull);
      final draft = state.draft!;
      expect(draft.duration, greaterThan(const Duration(seconds: 3)));
      final original = await _digest(draft.file);

      final editor = a.read(mediaEditorProvider);
      final frames = await editor.thumbnails(draft, count: 5);
      expect(frames.length, greaterThanOrEqualTo(3));
      final range = MediaEditRange(
        start: const Duration(milliseconds: 600),
        end: const Duration(milliseconds: 2350),
      );
      final output = await editor.prepare(draft, range);
      addTearDown(output.dispose);
      expect(output.file.path, isNot(draft.file.path));
      expect(await _digest(draft.file), original);
      final hash = await _digest(output.file);
      expect(hash, isNot(original));
      final bytes = await output.file.length();
      expect(output.metadata.durationMs, inInclusiveRange(1660, 1870));
      expect(output.metadata.thumbnail, isNotNull);

      final push = b
          .read(connectionProvider)
          .pushes
          .firstWhere(
            (event) => event['type'] == 'message_new' && event['dm_id'] == dmId,
          )
          .timeout(const Duration(seconds: 10));
      await a
          .read(fileApiProvider)
          .uploadMedia(
            channelId: null,
            dmId: dmId,
            file: output.file,
            media: output.metadata,
            uploadId: 'c0d30000-0000-4000-8022-${nonce.padLeft(12, '0')}',
          );
      final delivered = Message.fromJson(await push);
      expect(delivered.media?.sha256, hash);
      expect(delivered.media?.durationMs, output.metadata.durationMs);
      expect(delivered.mediaAttachment?.sizeBytes, bytes);
      expect(delivered.media?.thumbnail?.jpeg, output.metadata.thumbnail?.jpeg);
      final resultDuration = delivered.media!.durationMs;
      await output.dispose();
      await capture.markSent(draft);
      expect(await draft.file.exists(), isFalse);

      final history = await b.read(chatRepositoryProvider).historyDm(dmId);
      expect(history.single.id, delivered.id);
      final player = b.read(mediaPlaybackProvider.notifier);
      addTearDown(player.stop);
      await player.toggle(history.single);
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      var played = Duration.zero;
      for (
        var attempt = 0;
        attempt < 18 && played.inMilliseconds < 200;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        played = b.read(mediaPlaybackProvider).position;
      }
      expect(played.inMilliseconds, greaterThanOrEqualTo(200));
      // ignore: avoid_print
      print(
        'POLISH TRIM original=${draft.duration.inMilliseconds} ms '
        'final=$resultDuration ms $bytes bytes timeline=${frames.length} '
        'recipient=${played.inMilliseconds} ms verified SHA-256',
      );
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

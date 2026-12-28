import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_playback.dart';

import 'media_fixture.dart';

const _fixtureRoot = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Windows native voice recording reaches a second account and plays from history',
    () async {
      final ready = await File('$_fixtureRoot/ready.json').readAsString();
      final config = jsonDecode(ready) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(
        config,
        ports['A'] as int,
        'voice_a_$suffix',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(
        config,
        ports['B'] as int,
        'voice_b_$suffix',
      );
      addTearDown(b.dispose);

      final dmId = await a
          .read(chatRepositoryProvider)
          .openDm('voice_b_$suffix');
      final capture = a.read(mediaCaptureProvider.notifier);
      addTearDown(capture.cancel);
      await capture.startVoice('d:$dmId');
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await capture.pause();
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.paused);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await capture.resume();
      await Future<void>.delayed(const Duration(seconds: 2));
      await capture.stop();
      final draft = a.read(mediaCaptureProvider).draft;
      expect(draft, isNotNull);
      final recording = draft!;
      expect(recording.byteLength, greaterThan(1024));
      expect(recording.waveform, isNotEmpty);

      final aPlay = a.read(mediaPlaybackProvider.notifier);
      addTearDown(aPlay.stop);
      await aPlay.playPreview(
        id: 'preview',
        path: recording.file.path,
        durationMs: recording.duration.inMilliseconds,
      );
      expect(a.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      await aPlay.stop();

      final push = b
          .read(connectionProvider)
          .pushes
          .firstWhere(
            (event) => event['type'] == 'message_new' && event['dm_id'] == dmId,
          )
          .timeout(const Duration(seconds: 10));
      final api = a.read(fileApiProvider);
      expect(await api.supportsMedia(), isTrue);
      final metadata = MediaMessageMetadata.voice(
        durationMs: recording.duration.inMilliseconds,
        waveform: recording.waveform,
      );
      final uploadId = 'c0d30000-0000-4000-8000-${suffix.padLeft(12, '0')}';
      Future<void> upload() => api.uploadMedia(
        channelId: null,
        dmId: dmId,
        file: recording.file,
        media: metadata,
        uploadId: uploadId,
      );
      await upload();
      final received = Message.fromJson(await push);
      expect(received.media?.waveform, recording.waveform);
      expect(received.mediaAttachment?.sizeBytes, recording.byteLength);
      await upload();
      await capture.markSent(recording);
      expect(await recording.file.exists(), isFalse);

      final history = await b.read(chatRepositoryProvider).historyDm(dmId);
      expect(
        history.where((message) => message.id == received.id),
        hasLength(1),
      );
      final item = history.single;
      final player = b.read(mediaPlaybackProvider.notifier);
      addTearDown(player.stop);
      await player.toggle(item);
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      await player.pause();
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.paused);
      await player.seek(item.id, const Duration(milliseconds: 450));
      await player.speed(item.id, 1.5);
      await player.toggle(item);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final playback = b.read(mediaPlaybackProvider);
      expect(playback.position.inMilliseconds, greaterThan(450));
      expect(playback.rate, 1.5);

      await player.stop();
      final receiverConnection = b.read(connectionProvider);
      await receiverConnection.dispose();
      expect(receiverConnection.isOpen, isFalse);
      await player.toggle(item);
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      await player.stop();
      // ignore: avoid_print
      print('VOICE warm cache played with receiver transport closed');

      await capture.startVoice('d:$dmId');
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
      await capture.cancel();
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.idle);
      // ignore: avoid_print
      print(
        'VOICE ${recording.byteLength} bytes, '
        '${recording.duration.inMilliseconds} ms, '
        '${recording.waveform.length} peaks, recipient advanced to '
        '${playback.position.inMilliseconds} ms at ${playback.rate}x',
      );
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

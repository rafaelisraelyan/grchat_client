import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/media/media_edit_file.dart';
import 'package:grchat_client/src/media/media_edit_native.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/media/video_thumbnail_capture.dart';
import 'package:integration_test/integration_test.dart';

const _fixture = String.fromEnvironment('GRCHAT_MEDIA_EDIT_FIXTURE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Windows trim, real thumbnails and long-path native playback',
    () async {
      final root = await createMediaTemporaryDirectory();
      addTearDown(() => removeMediaTemporaryDirectory(root));
      final filename = 'media.mp4';
      final padding = 268 - root.path.length - filename.length - 2;
      final nested = await Directory('${root.path}\\${'x' * padding}').create();
      final original = await File('$_fixture/source.mp4')
          .copy('${nested.path}\\$filename');
      expect(original.path.length, 268);
      final originalDigest = await sha256.bind(original.openRead()).first;
      final alias = await NativeMediaFile.open(
        original,
        video: true,
        maxBytes: MediaMessageKind.video.maxBytes,
      );
      addTearDown(alias.release);
      expect(alias.file.path.length, lessThan(240));
      expect(await sha256.bind(alias.file.openRead()).first, originalDigest);

      final editedVideo = File('${root.path}\\cut.mp4');
      await editedVideo.create();
      final video = await trimNativeMedia(
        source: alias.file.path,
        destination: editedVideo.path,
        video: true,
        startMs: 600,
        endMs: 2900,
        width: 320,
        height: 240,
        maxDurationMs: MediaMessageKind.video.maxDurationMs,
      );
      expect(video.durationMs, closeTo(2300, 100));
      expect([video.width, video.height], [320, 240]);
      expect(await sha256.bind(original.openRead()).first, originalDigest);
      // ignore: avoid_print
      print(
        'MEDIA_EDIT video FFI verified ${video.durationMs} ms from a short alias',
      );

      final thumbnails = await extractVideoThumbnailTimeline(
        editedVideo,
        const [
          Duration(milliseconds: 300),
          Duration(milliseconds: 900),
          Duration(milliseconds: 1700),
        ],
      );
      expect(thumbnails, hasLength(3));
      final images = <List<int>>[];
      for (final thumbnail in thumbnails) {
        final codec = await ui.instantiateImageCodec(thumbnail.image.jpeg);
        final frame = await codec.getNextFrame();
        expect([frame.image.width, frame.image.height], [128, 128]);
        images.add(thumbnail.image.jpeg);
        frame.image.dispose();
        codec.dispose();
      }
      expect(images.first, isNot(images.last));

      final editedVoice = File('${root.path}\\cut.m4a');
      await editedVoice.create();
      final voice = await trimNativeMedia(
        // StorageFile also rejects the dot segment that dart:io accepts.
        source: File('$_fixture/./original.m4a').absolute.path,
        destination: editedVoice.path,
        video: false,
        startMs: 640,
        endMs: 2870,
        width: 0,
        height: 0,
        maxDurationMs: MediaMessageKind.voice.maxDurationMs,
      );
      expect(voice.durationMs, closeTo(2230, 100));
      expect(voice.waveform.length, inInclusiveRange(1, 96));
      expect(voice.waveform.any((value) => value > 0), isTrue);
      // ignore: avoid_print
      print('MEDIA_EDIT audio mixed path FFI verified ${voice.durationMs} ms');

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final playback = container.read(mediaPlaybackProvider.notifier);
      addTearDown(playback.stop);
      await playback.playPreview(
        id: 'editor',
        path: original.path,
        durationMs: 4000,
        kind: MediaMessageKind.video,
        startAt: const Duration(milliseconds: 400),
        endAt: const Duration(milliseconds: 1100),
        position: const Duration(milliseconds: 600),
        autoPlay: false,
      );
      final paused = container.read(mediaPlaybackProvider);
      expect(paused.phase, MediaPlaybackPhase.paused);
      expect(paused.position.inMilliseconds, 600);
      expect(paused.videoController?.value.isInitialized, isTrue);
      await playback.playPreview(
        id: 'editor',
        path: original.path,
        durationMs: 4000,
        kind: MediaMessageKind.video,
        startAt: const Duration(milliseconds: 400),
        endAt: const Duration(milliseconds: 1100),
        position: const Duration(milliseconds: 600),
      );
      expect(
        container.read(mediaPlaybackProvider).videoController,
        same(paused.videoController),
      );
      for (var attempt = 0; attempt < 20; attempt++) {
        if (container.read(mediaPlaybackProvider).phase ==
            MediaPlaybackPhase.complete) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final complete = container.read(mediaPlaybackProvider);
      expect(complete.phase, MediaPlaybackPhase.complete);
      expect(complete.position.inMilliseconds, 1100);
      await playback.stop();

      final longVoice = await editedVoice.copy('${nested.path}\\media.m4a');
      expect(longVoice.path.length, 268);
      await playback.playPreview(
        id: 'voice',
        path: longVoice.path,
        durationMs: voice.durationMs,
      );
      expect(
        container.read(mediaPlaybackProvider).phase,
        MediaPlaybackPhase.playing,
      );
      var voicePosition = Duration.zero;
      for (
        var attempt = 0;
        attempt < 20 && voicePosition.inMilliseconds < 200;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        voicePosition = container.read(mediaPlaybackProvider).position;
      }
      expect(voicePosition.inMilliseconds, greaterThanOrEqualTo(200));
      await playback.stop();
      await alias.release();
      expect(await alias.file.exists(), isFalse);
      expect(await original.exists(), isTrue);

      // ignore: avoid_print
      print(
        'MEDIA_EDIT Windows H264/AAC ${video.durationMs} ms ${video.width}x${video.height}, '
        'AAC ${voice.durationMs} ms ${voice.waveform.length} peaks, '
        '${thumbnails.length} different timestamp slots, '
        '${original.path.length}-character sources played, '
        'video stopped at ${complete.position.inMilliseconds} ms, '
        'audio advanced to ${voicePosition.inMilliseconds} ms',
      );
    },
    skip: !Platform.isWindows || _fixture.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

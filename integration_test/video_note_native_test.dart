import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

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
    'Windows camera and mic produce a video note that plays on a second account',
    () async {
      final ready = await File('$_fixtureRoot/ready.json').readAsString();
      final config = jsonDecode(ready) as Map<String, dynamic>;
      final ports = config['ports'] as Map<String, dynamic>;
      final suffix = Random.secure().nextInt(0xffffff).toRadixString(16);
      final a = await openMediaFixtureAccount(
        config,
        ports['A'] as int,
        'video_a_$suffix',
      );
      addTearDown(a.dispose);
      final b = await openMediaFixtureAccount(
        config,
        ports['B'] as int,
        'video_b_$suffix',
      );
      addTearDown(b.dispose);
      final dmId = await a
          .read(chatRepositoryProvider)
          .openDm('video_b_$suffix');
      final capture = a.read(mediaCaptureProvider.notifier);
      addTearDown(capture.cancel);
      final cameras = await capture.videoCameras();
      expect(
        cameras,
        isNotEmpty,
        reason: 'Connect a camera on the Windows fixture',
      );
      await capture.startVideo('d:$dmId', cameraId: cameras.first.id);
      var state = a.read(mediaCaptureProvider);
      expect(state.phase, MediaCapturePhase.recording, reason: state.error);
      expect(state.videoPreview?.size.isEmpty, isFalse);
      await Future<void>.delayed(const Duration(seconds: 2));
      await capture.pause();
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.paused);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await capture.resume();
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
      await Future<void>.delayed(const Duration(seconds: 2));
      await capture.pause();
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.paused);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      await capture.resume();
      await Future<void>.delayed(const Duration(milliseconds: 1450));
      await capture.stop();
      state = a.read(mediaCaptureProvider);
      expect(state.phase, MediaCapturePhase.preview, reason: state.error);
      expect(state.videoPreview, isNull);
      final draft = state.draft!;
      expect(draft.kind, MediaCaptureKind.video);
      expect(draft.byteLength, greaterThan(1024));
      expect(draft.width, greaterThan(0));
      expect(draft.height, greaterThan(0));
      final thumbnail = await draft.thumbnail;
      expect(thumbnail, isNotNull);
      expect(thumbnail!.jpeg.length, inInclusiveRange(1, 8192));
      final codec = await ui.instantiateImageCodec(thumbnail.jpeg);
      addTearDown(codec.dispose);
      final frame = await codec.getNextFrame();
      expect([frame.image.width, frame.image.height], [128, 128]);
      frame.image.dispose();

      final aPlayback = a.read(mediaPlaybackProvider.notifier);
      addTearDown(aPlayback.stop);
      await aPlayback.playPreview(
        id: 'preview',
        path: draft.file.path,
        durationMs: draft.duration.inMilliseconds,
        kind: MediaMessageKind.video,
      );
      expect(a.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      await aPlayback.stop();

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
            file: draft.file,
            media: MediaMessageMetadata.video(
              durationMs: draft.duration.inMilliseconds,
              width: draft.width!,
              height: draft.height!,
              thumbnail: thumbnail,
            ),
            uploadId: 'c0d30000-0000-4000-8001-${suffix.padLeft(12, '0')}',
          );
      final incoming = Message.fromJson(await push);
      expect(incoming.media?.kind, MediaMessageKind.video);
      expect(incoming.media?.width, draft.width);
      expect(incoming.media?.height, draft.height);
      expect(incoming.media?.thumbnail?.jpeg, thumbnail.jpeg);
      await capture.markSent(draft);
      expect(await draft.file.exists(), isFalse);

      final history = await b.read(chatRepositoryProvider).historyDm(dmId);
      expect(history.single.id, incoming.id);
      expect(history.single.media?.thumbnail?.jpeg, thumbnail.jpeg);
      final player = b.read(mediaPlaybackProvider.notifier);
      addTearDown(player.stop);
      await player.toggle(history.single);
      expect(b.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
      expect(
        b.read(mediaPlaybackProvider).videoController?.value.isInitialized,
        isTrue,
      );
      await player.toggleMute(incoming.id);
      expect(b.read(mediaPlaybackProvider).muted, isTrue);
      for (var attempt = 0; attempt < 12; attempt++) {
        if (b.read(mediaPlaybackProvider).position.inMilliseconds > 200) break;
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      final position = b.read(mediaPlaybackProvider).position.inMilliseconds;
      expect(position, greaterThan(200));
      // ignore: avoid_print
      print(
        'VIDEO ${draft.width}x${draft.height}, '
        '${draft.byteLength} bytes, ${draft.duration.inMilliseconds} ms, '
        '128x128 thumbnail ${thumbnail.jpeg.length} bytes in push and history, '
        'recipient advanced to $position ms',
      );

      await capture.startVideo('d:$dmId', cameraId: cameras.first.id);
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.recording);
      await capture.cancel();
      expect(a.read(mediaCaptureProvider).phase, MediaCapturePhase.idle);
    },
    skip: !Platform.isWindows || _fixtureRoot.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

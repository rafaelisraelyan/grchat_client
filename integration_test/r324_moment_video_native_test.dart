import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/media/moment_video.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_win/video_player_win_platform_interface.dart';

import '../test/profile/moment_video_peer.dart';

const _media = String.fromEnvironment('GRCHAT_REDESIGN_DEMO_MEDIA');

Future<bool> _readRange(Uri uri, {bool mustBeClosed = false}) async {
  if (uri.host != '127.0.0.1' || uri.scheme != 'http') {
    throw StateError('Expected loopback only');
  }
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set('Range', 'bytes=32-47');
    final response = await request.close();
    if (mustBeClosed) {
      fail('Revoked range socket still responded');
    }
    final count = await response.fold<int>(0, (n, b) => n + b.length);
    return response.statusCode == 206 &&
        count == 16 &&
        (response.headers.value('cache-control') ?? '').contains('no-store');
  } on SocketException {
    return false;
  } on HttpException {
    return false;
  } finally {
    client.close(force: true);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Windows story decoder releases URL, texture and seek after withdrawal',
    (tester) async {
      expect(_media, isNotEmpty);
      final bytes = await File('$_media/route.mp4').readAsBytes();
      expect(
        sha256.convert(bytes).toString(),
        'b80571d23d2e958b0ffc3709d65f3759fce6fdfbdd6051c2887af0433275f6d6',
      );
      final peer = MomentVideoPeer(bytes);
      final app = peer.scope();
      final observer = app.listen(
        momentVideoProvider,
        (_, _) {},
        fireImmediately: true,
      );
      final videos = observer.read();
      final repo = app.read(socialMomentsRepositoryProvider);
      final player = app.read(mediaPlaybackProvider.notifier);
      MediaPlaybackState state() => app.read(mediaPlaybackProvider);
      addTearDown(() async {
        await videos.close();
        observer.close();
        app.dispose();
        await peer.dispose();
      });
      final story = (await repo.page()).items.single;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: app,
          child: Consumer(
            builder: (_, ref, _) {
              final controller = ref
                  .watch(mediaPlaybackProvider)
                  .videoController;
              return controller == null
                  ? const SizedBox.shrink()
                  : VideoPlayer(controller);
            },
          ),
        ),
      );
      final clip = await videos.open(story);
      await player.setAttachmentVolume(clip.id, 0);
      expect(state().protectedSource, isTrue);
      final controller = state().videoController!;
      final id = nativePlayerId(controller);
      final platform = VideoPlayerWinPlatform.instance;
      expect(platform.getPlayerByTextureId(id), isNotNull);
      final source = Uri.parse(controller.dataSource);
      expect(await _readRange(source), isTrue);
      await tester.pump();
      expect(find.byType(VideoPlayer), findsOneWidget);
      expect(find.byType(Texture), findsOneWidget);
      expect(controller.value.size.isEmpty, isFalse);
      await clip.play();
      await tester.pump(const Duration(milliseconds: 280));
      expect(state().phase, MediaPlaybackPhase.playing);
      await clip.seek(const Duration(milliseconds: 350));
      final moved = await controller.position;
      expect(moved?.inMilliseconds ?? 0, greaterThan(0));
      peer.revoke();
      await clip.closed.timeout(const Duration(seconds: 6));
      await tester.pump();
      expect(find.byType(VideoPlayer), findsNothing);
      expect(find.byType(Texture), findsNothing);
      expect(state().videoController, isNull);
      expect(platform.getPlayerByTextureId(id), isNull);
      expect(await _readRange(source, mustBeClosed: true), isFalse);
      await expectLater(
        clip.seek(Duration.zero),
        throwsA(isA<MediaTransferCancelled>()),
      );
      await expectLater(clip.play(), throwsA(isA<MediaTransferCancelled>()));
      await expectLater(videos.open(story), throwsA(isA<GrchatException>()));
      expect(state().phase, MediaPlaybackPhase.idle);
      peer.allowed = true;
      final next = await videos.open(story);
      await player.setAttachmentVolume(next.id, 0);
      final second = nativePlayerId(state().videoController!);
      peer.allowed = false; // no push, explicit seek must re-authorize
      await expectLater(
        next.seek(Duration.zero),
        throwsA(isA<GrchatException>()),
      );
      await next.closed;
      await tester.pump();
      expect(state().videoController, isNull);
      expect(platform.getPlayerByTextureId(second), isNull);
      expect(find.byType(VideoPlayer), findsNothing);
      expect(find.byType(Texture), findsNothing);
      debugPrint(
        'MOMENT_VIDEO bytes=${bytes.length} positionMs=${moved!.inMilliseconds} '
        'authorizedRange=true staleRange=false decodersReleased=2 visibleFrames=0 '
        'reopenDenied=true seekDenied=true lostPushDenied=true',
      );
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/chat/widgets/social_moments_strip.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_win/video_player_win_platform_interface.dart';

import '../test/profile/moment_gallery_capture.dart' show MomentWire, control;
import '../test/profile/moment_video_peer.dart' show nativePlayerId;
import '../tool/redesign_demo_data.dart' show DemoConnection, DemoMoments;

const _media = String.fromEnvironment('GRCHAT_REDESIGN_DEMO_MEDIA');

Future<void> _until(
  WidgetTester t,
  bool Function() condition,
  String stage,
) async {
  final watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      fail('Timed out waiting for $stage');
    }
    await t.pump(const Duration(milliseconds: 40));
  }
  await t.pump();
}

Future<void> _tap(WidgetTester t, Finder button) async {
  await _until(t, () => button.evaluate().isNotEmpty, 'control');
  await Scrollable.ensureVisible(t.element(button), alignment: .5);
  await t.pump();
  expect(button.hitTestable(), findsOneWidget);
  await t.tap(button);
  await t.pump();
  await t.pump(const Duration(milliseconds: 330));
}

Future<bool> _closed(Uri source) async {
  expect(source.host, '127.0.0.1');
  expect(source.scheme, 'http');
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final req = await client.getUrl(source);
    req.followRedirects = false;
    req.headers.set('Range', 'bytes=8-24');
    final response = await req.close();
    await response.drain<void>();
    return false;
  } on SocketException {
    return true;
  } on HttpException {
    return true;
  } finally {
    client.close(force: true);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'explicit video warning, single decoder, authenticated seek and UI withdrawal',
    (tester) async {
      expect(_media, isNotEmpty);
      final video = await File('$_media/route.mp4').readAsBytes();
      final picture = await File('$_media/route.png').readAsBytes();
      expect(
        sha256.convert(video).toString(),
        'b80571d23d2e958b0ffc3709d65f3759fce6fdfbdd6051c2887af0433275f6d6',
      );
      expect(
        sha256.convert(picture).toString(),
        '08e6380f1870c71828a93406f899ee5e00447d426940224e22f594514f76565d',
      );
      final selected = Uint8List.fromList(video);
      final peer = MomentWire()..enableDemoMoments(image: picture);
      final app = ProviderContainer(
        overrides: [
          connectionProvider.overrideWithValue(peer),
          momentMediaPickerProvider.overrideWithValue((allowed) async {
            expect(allowed, isTrue);
            return (bytes: selected, mime: 'video/mp4');
          }),
        ],
      );
      app
          .read(sessionProvider.notifier)
          .set(
            Session(
              userId: DemoConnection.selfId,
              nick: DemoConnection.selfName,
              token: 'synthetic',
            ),
          );
      final platform = VideoPlayerWinPlatform.instance;
      MediaPlaybackState playback() => app.read(mediaPlaybackProvider);
      final decoder = app.read(mediaPlaybackProvider.notifier);
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: app,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: GrchatTheme.defaultTheme.darkTheme,
              home: const Scaffold(body: SocialMomentsStrip()),
            ),
          ),
        );
        await _tap(tester, control('create'));
        await _tap(tester, control('story'));
        await _tap(tester, control('media'));
        await _until(
          tester,
          () => find.byType(VideoPlayer).evaluate().isNotEmpty,
          'private preview',
        );
        expect(find.byType(Texture), findsOneWidget);
        expect(playback().phase, MediaPlaybackPhase.paused);
        expect(playback().protectedSource, isTrue);
        final preview = playback().videoController!;
        final previewId = nativePlayerId(preview);
        final previewSource = Uri.parse(preview.dataSource);
        expect(platform.getPlayerByTextureId(previewId), isNotNull);
        expect(preview.value.size.isEmpty, isFalse);
        await decoder.setAttachmentVolume(playback().id!, 0);

        await _tap(tester, control('publish'));
        expect(find.text(momentVideoMetadataWarning), findsOneWidget);
        await _tap(tester, find.text('Отмена'));
        expect(peer.sent('moment_begin'), isEmpty);
        expect(peer.sent('moment_put'), isEmpty);
        expect(find.byType(Texture), findsOneWidget);
        expect(playback().videoController, same(preview));
        await _tap(tester, control('publish'));
        expect(find.text(momentVideoMetadataWarning), findsOneWidget);
        await _tap(tester, find.text('Отправить MP4'));
        await _until(
          tester,
          () =>
              control('editor').evaluate().isEmpty &&
              platform.getPlayerByTextureId(previewId) == null &&
              selected.every((b) => b == 0),
          'preview release',
        );
        expect(
          peer.sent('moment_begin').single['original_video_confirmed'],
          isTrue,
        );
        expect(peer.sent('moment_begin').single['audience'], 'self');
        expect(peer.sent('moment_publish'), hasLength(1));
        expect(peer.sent('moment_put'), hasLength(3));
        expect(await _closed(previewSource), isTrue);
        expect(find.byType(Texture), findsNothing);
        final repo = app.read(socialMomentsRepositoryProvider);
        final story = (await repo.page()).items.singleWhere((e) => e.mine);
        await _until(
          tester,
          () => control('author.1').evaluate().isNotEmpty,
          'published story',
        );
        await _tap(tester, control('author.0'));
        await _until(
          tester,
          () => control('seek').evaluate().isNotEmpty,
          'viewer',
        );
        expect(find.byType(VideoPlayer), findsOneWidget);
        expect(find.byType(Texture), findsOneWidget);
        expect(playback().protectedSource, isTrue);
        expect(playback().phase, MediaPlaybackPhase.paused);
        final viewer = playback().videoController!;
        final viewerId = nativePlayerId(viewer);
        final viewerSource = Uri.parse(viewer.dataSource);
        expect(platform.getPlayerByTextureId(viewerId), isNotNull);
        expect(viewerSource != previewSource, isTrue);
        await decoder.setAttachmentVolume(playback().id!, 0);
        await _tap(tester, control('pause'));
        expect(playback().phase, MediaPlaybackPhase.playing);
        await _tap(tester, control('pause'));
        expect(playback().phase, MediaPlaybackPhase.paused);
        final checks = peer.sent('moment_get').length;
        await _tap(tester, control('seek'));
        await _until(
          tester,
          () =>
              peer.sent('moment_get').length > checks &&
              playback().position.inMilliseconds >= 800,
          'authorized seek',
        );
        final position = playback().position.inMilliseconds;
        await _tap(tester, control('pause'));
        expect(playback().phase, MediaPlaybackPhase.playing);

        // Simulate deletion by the author in a concurrent surface.
        await repo.remove(story);
        await _until(
          tester,
          () =>
              playback().videoController == null &&
              platform.getPlayerByTextureId(viewerId) == null,
          'withdrawal',
        );
        expect(find.byType(Texture), findsNothing);
        expect(find.byType(VideoPlayer), findsNothing);
        expect(control('seek'), findsNothing);
        expect(control('pause'), findsNothing);
        expect(find.textContaining('недоступна'), findsOneWidget);
        expect(await _closed(viewerSource), isTrue);
        await expectLater(repo.media(story), throwsA(isA<GrchatException>()));
        expect(playback().phase, MediaPlaybackPhase.idle);
        expect(tester.takeException(), isNull);
        debugPrint(
          'MOMENT_UI bytes=${video.length} rejectedUploads=0 acceptedUploads=1 '
          'chunks=3 seekMs=$position socketsClosed=2 decodersReleased=2 visibleFrames=0',
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await decoder.stop();
        app.dispose();
        await peer.dispose();
      }
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

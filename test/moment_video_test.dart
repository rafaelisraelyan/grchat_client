import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/social_moments.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/media/moment_video.dart';
import 'package:video_player/video_player.dart';

import 'profile/moment_video_peer.dart';

class _Decoder extends MediaPlayback {
  final opening = Completer<void>();
  Completer<void>? hold;
  Uint8List? held;
  int started = 0, stopped = 0, plays = 0, seeks = 0;
  @override
  MediaPlaybackState build() => const MediaPlaybackState();

  @override
  Future<void> openSecureAttachment(
    String id,
    Uint8List data, {
    required bool voice,
    bool Function()? permitted,
    Future<void>? revoked,
  }) async {
    expect(voice, isFalse);
    expect(permitted, isNotNull);
    expect(revoked, isNotNull);
    held = data;
    if (!opening.isCompleted) opening.complete();
    await hold?.future;
    if (!permitted!()) throw const MediaTransferCancelled();
    started++;
    state = MediaPlaybackState(
      id: id,
      protectedSource: true,
      phase: MediaPlaybackPhase.paused,
      videoController: VideoPlayerController.networkUrl(
        Uri.http('127.0.0.1:1', 'never-opened'),
      ),
    );
  }

  @override
  Future<void> stopMessage(String id) async {
    if (state.id != id) return;
    stopped++;
    final old = state.videoController;
    state = const MediaPlaybackState();
    await old?.dispose();
  }

  @override
  Future<void> toggleAttachment(String id) async {
    if (state.id != id) return;
    plays++;
    state = state.withChanges(phase: MediaPlaybackPhase.playing);
  }

  @override
  Future<void> seek(String id, Duration position) async {
    if (state.id == id) seeks++;
  }

  void finish() =>
      state = state.withChanges(phase: MediaPlaybackPhase.complete);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('revocable video', () {
    late MomentVideoPeer peer;
    late _Decoder player;
    late MomentVideoPlayback videos;
    late SocialMomentsRepository repo;
    late SocialMoment story;
    setUp(() async {
      peer = MomentVideoPeer(Uint8List.fromList(List.filled(230, 12)));
      player = _Decoder();
      final app = peer.scope(decoder: player);
      final observer = app.listen(
        momentVideoProvider,
        (_, _) {},
        fireImmediately: true,
      );
      videos = observer.read();
      repo = app.read(socialMomentsRepositoryProvider);
      addTearDown(() async {
        await videos.close();
        observer.close();
        app.dispose();
        await peer.dispose();
      });
      story = (await repo.page()).items.single;
    });

    test(
      'revocation while source opens prevents late decoder creation',
      () async {
        final ready = player.hold = Completer<void>();
        final opening = videos.open(story);
        await player.opening.future;
        peer.revoke();
        ready.complete();
        await expectLater(opening, throwsA(isA<MediaTransferCancelled>()));
        expect(player.started, 0);
        expect(player.held!.every((b) => b == 0), isTrue);
      },
    );
    test(
      'withdrawal stops playback and disables a second seek or open',
      () async {
        final clip = await videos.open(story);
        await clip.play();
        await clip.seek(const Duration(milliseconds: 400));
        expect((player.plays, player.seeks), (1, 1));
        peer.revoke();
        await clip.closed;
        expect(player.held!.every((b) => b == 0), isTrue);
        expect(player.stopped, 1);
        await expectLater(clip.play(), throwsA(isA<MediaTransferCancelled>()));
        await expectLater(
          clip.seek(Duration.zero),
          throwsA(isA<MediaTransferCancelled>()),
        );
        await expectLater(videos.open(story), throwsA(isA<GrchatException>()));
        expect((player.plays, player.seeks, player.started), (1, 1, 1));
      },
    );
    test(
      'removing a friendship stops a playing video with privacy false',
      () async {
        final clip = await videos.open(story);
        await clip.play();
        peer.events.add({'type': 'moments_changed', 'privacy': false});
        expect(clip.valid, isTrue);
        // social_decide.remove refreshes the relationship, not a reaction.
        peer.allowed = false;
        peer.events.add({'type': 'social_changed', 'privacy': false});
        expect(clip.valid, isFalse);
        await clip.closed.timeout(const Duration(seconds: 2));
        expect(player.held!.every((b) => b == 0), isTrue);
        expect(player.stopped, 1);
        await expectLater(
          clip.seek(Duration.zero),
          throwsA(isA<MediaTransferCancelled>()),
        );
        await expectLater(videos.open(story), throwsA(isA<GrchatException>()));
        expect((player.plays, player.seeks, player.started), (1, 0, 1));
      },
    );

    test('missing invalidation fails closed on seek', () async {
      final clip = await videos.open(story);
      peer.allowed = false;
      await expectLater(
        clip.seek(Duration.zero),
        throwsA(isA<GrchatException>()),
      );
      await clip.closed;
      expect((player.seeks, player.stopped), (0, 1));
    });
    test('completion and explicit close stop once and scrub memory', () async {
      final clip = await videos.open(story);
      player.finish();
      await clip.closed;
      await clip.close();
      expect(clip.valid, isFalse);
      expect(player.stopped, 1);
      expect(player.held!.every((b) => b == 0), isTrue);
    });
    test('older handle closing cannot stop a later playback', () async {
      final first = await videos.open(story);
      final next = await videos.open(story);
      await first.close();
      expect(next.valid, isTrue);
      expect(player.stopped, 1);
      await next.close();
      expect(player.stopped, 2);
    });
  }, skip: !Platform.isWindows);

  test('logout and next login close a watched video and invalidate the previous scope', () async {
    final peer = MomentVideoPeer(Uint8List.fromList(List.filled(230, 12)));
    final player = _Decoder();
    final app = peer.scope(decoder: player);
    final watcher = app.listen(
      momentVideoProvider,
      (_, _) {},
      fireImmediately: true,
    );
    final shelf = app.listen(
      socialMomentsProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(() async {
      await watcher.read().close();
      watcher.close();
      shelf.close();
      app.dispose();
      await peer.dispose();
    });
    final first = app.read(socialMomentsRepositoryProvider);
    final story = (await first.page()).items.single;
    final clip = await watcher.read().open(story);
    await clip.play();
    final bytes = player.held!;
    final reads = peer.chunks;
    app.read(sessionProvider.notifier).set(null);
    await app.pump();
    await clip.closed;
    expect(clip.valid, isFalse);
    expect(bytes.every((b) => b == 0), isTrue);
    expect((player.plays, player.stopped), (1, 1));
    expect(shelf.read().items, isEmpty);
    expect(shelf.read().available, isFalse);
    final signedOut = app.read(socialMomentsRepositoryProvider);
    expect(await signedOut.supported(), isFalse);
    await expectLater(signedOut.page(), throwsStateError);
    await expectLater(
      clip.seek(Duration.zero),
      throwsA(isA<MediaTransferCancelled>()),
    );
    expect(peer.chunks, reads);
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'second', nick: 'Second', token: 'synthetic'));
    await app.pump();
    final current = app.read(socialMomentsRepositoryProvider);
    expect(identical(current, first), isFalse);
    await expectLater(current.media(story), throwsA(isA<GrchatException>()));
    expect(peer.chunks, reads);
    final next = await watcher.read().open((await current.page()).items.single);
    await clip.close();
    expect(next.valid, isTrue);
    await next.close();
    expect((player.started, player.stopped), (2, 2));
  }, skip: !Platform.isWindows);

  test('unsupported protocol cannot create a temporary decoder', () async {
    final peer = MomentVideoPeer(Uint8List(20))..supported = false;
    final player = _Decoder();
    final app = peer.scope(decoder: player);
    addTearDown(peer.dispose);
    addTearDown(app.dispose);
    await expectLater(
      app.read(socialMomentsRepositoryProvider).page(),
      throwsA(isA<GrchatException>()),
    );
    expect(peer.chunks, 0);
    expect(player.started, 0);
  });
}

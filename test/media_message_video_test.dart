import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/channel_feed.dart';
import 'package:grchat_client/src/chat/widgets/media_message_video.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/media/video_thumbnail.dart';
import 'package:grchat_client/src/media/video_note_previews.dart';
import 'package:video_player/video_player.dart';

import 'find_action_hint.dart';

const _length = Duration(seconds: 8);

// First frame of a synthetic color chart, generated through Media Foundation
// and the Windows JPEG extractor at 128 by 128 pixels.
const _jpeg =
    '/9j/4AAQSkZJRgABAQEAAAAAAAD/2wBDAAkGBwgHBgkIBwgKCgkLDRYPDQwMDRsUFRAWIB0i'
    'IiAdHx8kKDQsJCYxJx8fLT0tMTU3Ojo6Iys/RD84QzQ5Ojf/2wBDAQoKCg0MDRoPDxo3JR8l'
    'Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzc3Nzf/wAAR'
    'CACAAIADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAA'
    'AgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkK'
    'FhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWG'
    'h4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl'
    '5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREA'
    'AgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYk'
    'NOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOE'
    'hYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk'
    '5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDlaKKK8U/WgooooAKKKKACiiigD0eiiivm'
    'z5EKKKKACiiigAooooA84ooor6Q+uCiiigAooooAKKKKAPR6KKK+bPkQooooAKKKKACiiigD'
    'ziiiivpD64KKKKACiiigAooooA9Hooor5s+RCiiigAooooAKKKKAPOKKKK+kPrgooooAKKKK'
    'ACiiigD0eiiivmz5EKKKKACiiigAooooA8Wooor+lT4kKKKKACiiigAooooA9GpaKK+cPkAo'
    'oooAKKKKACiiigDziiiivoz68KKKKACiiigAooooA9Hooor5w+QCiiigAooooAKKKKAPOKKK'
    'K+jPrwooooAKKKKACiiigD0eiiivnD5AKKKKACiiigAooooA84ooor6M+vCiiigAooooAKKK'
    'KAPR6KKK+cPkAooooAKKKKACiiigD//Z';

Message _note(String id, {String kind = 'video_note', String? jpeg}) =>
    Message.fromJson({
      'message_id': id,
      'author_id': 'peer',
      'author_nick': 'Друг',
      'created_at': '2026-12-09T12:00:00Z',
      'kind': kind,
      'attachments': [
        {
          'file_id': 'file-$id',
          'filename': 'video.mp4',
          'mime': 'video/mp4',
          'size_bytes': 42,
        },
      ],
      'media': {
        'v': 1,
        'kind': 'video_note',
        'duration_ms': 8000,
        'width': 480,
        'height': 480,
        'sha256': '0' * 64,
        'thumbnail_jpeg': ?jpeg,
      },
    });

class _Video extends VideoPlayerController {
  _Video(this.id, this.actions, {this.valid = true})
    : super.file(File('note.mp4'));

  final String id;
  final List<String> actions;
  final bool valid;

  @override
  Future<void> initialize() async {
    actions.add('load $id');
    if (valid) {
      value = const VideoPlayerValue(
        duration: _length,
        size: Size(480, 360),
        isInitialized: true,
      );
    }
  }

  @override
  Future<void> play() async {
    actions.add('play $id');
    value = value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    actions.add('pause $id');
    value = value.copyWith(isPlaying: false);
  }

  @override
  Future<void> seekTo(Duration position) async {
    value = value.copyWith(position: position);
  }

  @override
  Future<void> setVolume(double volume) async {
    actions.add('volume $id $volume');
    value = value.copyWith(volume: volume);
  }

  @override
  Future<void> dispose() async {
    actions.add('dispose $id');
    await super.dispose();
  }
}

class _Voice implements AudioPlayer {
  _Voice(this.actions);

  final List<String> actions;

  @override
  Stream<void> get onPlayerComplete => const Stream.empty();

  @override
  Stream<Duration> get onPositionChanged => const Stream.empty();

  @override
  Future<void> setReleaseMode(ReleaseMode releaseMode) async {}

  @override
  Future<void> setSource(Source source) async => actions.add('load voice');

  @override
  Future<void> resume() async => actions.add('play voice');

  @override
  Future<void> dispose() async => actions.add('dispose voice');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback extends MediaPlayback {
  _Playback(this.video);

  final VideoPlayerController video;
  final opened = <String>[];
  final stopped = <String>[];
  final seeks = <({String id, Duration position})>[];

  @override
  MediaPlaybackState build() => const MediaPlaybackState();

  @override
  Future<void> toggle(Message message) async {
    opened.add(message.id);
    state = MediaPlaybackState(
      id: message.id,
      kind: MediaMessageKind.video,
      phase: MediaPlaybackPhase.playing,
      position: const Duration(seconds: 2),
      duration: _length,
      videoController: video,
    );
  }

  @override
  Future<void> toggleMute(String id) async =>
      state = state.withChanges(muted: !state.muted);

  @override
  Future<void> pause() async =>
      state = state.withChanges(phase: MediaPlaybackPhase.paused);

  @override
  Future<void> seek(String id, Duration position) async {
    if (state.id != id) return;
    seeks.add((id: id, position: position));
    await video.seekTo(position);
    state = state.withChanges(position: position);
  }

  void finish() =>
      state = state.withChanges(phase: MediaPlaybackPhase.complete);

  void fail() => state = state.withChanges(
    phase: MediaPlaybackPhase.failed,
    clearVideo: true,
  );

  @override
  Future<void> stopMessage(String id) async {
    stopped.add(id);
    if (ref.mounted && state.id == id) state = const MediaPlaybackState();
  }
}

void main() {
  test('circular dial cardinal points and north seam', () {
    expect(circularSeekFraction(const Offset(0, -1), null), 0);
    expect(circularSeekFraction(const Offset(1, 0), null), .25);
    expect(circularSeekFraction(const Offset(0, 1), null), .5);
    expect(circularSeekFraction(const Offset(-1, 0), null), .75);
    expect(circularSeekFraction(const Offset(.01, -1), .98), 1);
    expect(circularSeekFraction(const Offset(-.01, -1), .02), 0);
  });
  test(
    'explicit preview seeks and stops at the range in one decoder',
    () async {
      final actions = <String>[];
      final player = _Video('range', actions);
      final container = ProviderContainer(
        overrides: [
          mediaVideoPlayerFactoryProvider.overrideWithValue((_) => player),
        ],
      );
      addTearDown(container.dispose);
      final playback = container.read(mediaPlaybackProvider.notifier);
      addTearDown(playback.stop);
      Future<void> preview({required Duration position, required bool play}) =>
          playback.playPreview(
            id: 'editor',
            path: 'virtual.mp4',
            durationMs: _length.inMilliseconds,
            kind: MediaMessageKind.video,
            startAt: const Duration(seconds: 2),
            endAt: const Duration(seconds: 3),
            position: position,
            autoPlay: play,
          );

      await preview(position: const Duration(milliseconds: 2200), play: false);
      expect(
        container.read(mediaPlaybackProvider).phase,
        MediaPlaybackPhase.paused,
      );
      expect(player.value.position.inMilliseconds, 2200);
      expect(actions, ['load range']);

      await preview(position: const Duration(milliseconds: 2750), play: true);
      expect(player.value.position.inMilliseconds, 2750);
      expect(actions, ['load range', 'play range']);
      final finished = Completer<void>();
      final monitor = container.listen(mediaPlaybackProvider, (_, state) {
        if (state.phase == MediaPlaybackPhase.complete &&
            !finished.isCompleted) {
          finished.complete();
        }
      });
      addTearDown(monitor.close);
      await finished.future.timeout(const Duration(seconds: 3));
      expect(
        container.read(mediaPlaybackProvider).phase,
        MediaPlaybackPhase.complete,
      );
      expect(
        container.read(mediaPlaybackProvider).position.inMilliseconds,
        3000,
      );
      expect(actions, ['load range', 'play range', 'pause range']);
    },
  );

  test(
    'optional JPEG is bounded and invalid metadata keeps the video playable',
    () {
      final good = _note('valid', jpeg: _jpeg).media!;
      expect(good.thumbnail?.jpeg, base64Decode(_jpeg));
      expect(good.toOfferJson('0' * 64)['thumbnail_jpeg'], _jpeg);

      final wrongSize = base64Decode(_jpeg);
      final frame = wrongSize.indexOf(0xc0);
      expect(wrongSize[frame - 1], 0xff);
      wrongSize[frame + 7] = 129;
      for (final corrupt in [
        'invalid!',
        'A' * 11000,
        base64Encode(wrongSize),
      ]) {
        final media = _note('corrupt', jpeg: corrupt).media!;
        expect(media.valid, isTrue);
        expect(media.thumbnail, isNull);
      }
      expect(VideoNoteThumbnail.fromBytes(wrongSize), isNull);
      expect(_note('older').media?.thumbnail, isNull);
    },
  );

  test(
    'failed video releases its controller and allows retry in the same slot',
    () async {
      final actions = <String>[];
      final video = [
        _Video('invalid', actions, valid: false),
        _Video('retry', actions),
        _Video('other', actions),
      ];
      var credit = 0;
      final container = ProviderContainer(
        overrides: [
          mediaVideoPlayerFactoryProvider.overrideWithValue(
            (_) => video[credit++],
          ),
          mediaAudioPlayerFactoryProvider.overrideWithValue(
            () => _Voice(actions),
          ),
        ],
      );
      addTearDown(container.dispose);
      final controller = container.read(mediaPlaybackProvider.notifier);
      Future<void> open(String id) => controller.playPreview(
        id: id,
        path: 'virtual.mp4',
        durationMs: _length.inMilliseconds,
        kind: MediaMessageKind.video,
      );
      await open('draft');
      expect(
        container.read(mediaPlaybackProvider).phase,
        MediaPlaybackPhase.failed,
      );
      expect(container.read(mediaPlaybackProvider).videoController, isNull);
      expect(actions, ['load invalid', 'dispose invalid']);

      await open('draft');
      expect(
        container.read(mediaPlaybackProvider).videoController,
        same(video[1]),
      );
      await controller.toggleMute('draft');
      expect(container.read(mediaPlaybackProvider).muted, isTrue);
      await controller.seek('draft', const Duration(seconds: 3));
      expect(container.read(mediaPlaybackProvider).position.inSeconds, 3);

      await open('other');
      expect(
        container.read(mediaPlaybackProvider).videoController,
        same(video.last),
      );
      expect(actions, [
        'load invalid',
        'dispose invalid',
        'load retry',
        'play retry',
        'volume retry 0.0',
        'pause retry',
        'dispose retry',
        'load other',
        'play other',
      ]);
      await controller.playPreview(
        id: 'voice',
        path: 'virtual.m4a',
        durationMs: _length.inMilliseconds,
      );
      expect(container.read(mediaPlaybackProvider).videoController, isNull);
      expect(actions.skip(9), [
        'pause other',
        'dispose other',
        'load voice',
        'play voice',
      ]);
      await controller.stop();
      expect(actions.last, 'dispose voice');
    },
  );

  testWidgets(
    'video notes expand on play, retain pause and return after end or switch',
    (tester) async {
      final video = _Video('widget', []);
      await video.initialize();
      addTearDown(video.dispose);
      final playback = _Playback(video);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [mediaPlaybackProvider.overrideWith(() => playback)],
          child: MaterialApp(
            theme: grchatLight,
            home: Scaffold(
              body: SizedBox(
                width: 254,
                child: ListView(
                  children: [
                    MessageGroup(
                      messages: [_note('dm', jpeg: _jpeg)],
                      myId: 'local',
                    ),
                    PostCard(
                      message: _note('post', kind: 'post'),
                      canModerate: false,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final circles = find.byKey(const ValueKey('video-note-circle'));
      expect(find.byType(VideoNoteMessageBubble), findsNWidgets(2));
      expect(find.byType(CircularVideoViewport), findsNothing);
      final thumbnail = find.byKey(const ValueKey('video-note-thumbnail'));
      expect(thumbnail, findsOneWidget);
      expect(tester.widget<Image>(thumbnail).image, isA<MemoryImage>());
      expect(playback.opened, isEmpty);
      final collapsed = tester.getSize(circles.first);
      expect(collapsed.width, 160);
      expect(findActionHint('Развернуть видео'), findsNothing);

      Future<void> waitForResize() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pump();
      }

      await tester.tap(findActionHint('Воспроизвести видеосообщение').first);
      await waitForResize();
      expect(playback.opened, ['dm']);
      expect(find.byType(CircularVideoViewport), findsOneWidget);
      expect(thumbnail, findsNothing);
      final expanded = tester.getSize(circles.first);
      expect(expanded.width, greaterThan(collapsed.width));
      expect(expanded.width, lessThanOrEqualTo(254));
      final pause = findActionHint('Приостановить видеосообщение');
      expect(tester.getCenter(pause), tester.getCenter(circles.first));
      await tester.tap(findActionHint('Выключить звук'));
      await tester.pump();
      expect(findActionHint('Включить звук'), findsOneWidget);
      await tester.tap(pause);
      await tester.pump();
      expect(findActionHint('Воспроизвести видеосообщение'), findsNWidgets(2));
      expect(tester.getSize(circles.first), expanded);
      expect(find.text('0:02 / 0:08'), findsOneWidget);

      await tester.tap(findActionHint('Воспроизвести видеосообщение').last);
      await waitForResize();
      expect(playback.opened, ['dm', 'post']);
      expect(tester.getSize(circles.first), collapsed);
      expect(find.byType(CircularVideoViewport), findsOneWidget);
      playback.finish();
      await waitForResize();
      expect(find.byType(CircularVideoViewport), findsNothing);
      expect(thumbnail, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(playback.stopped, contains('dm'));
    },
  );

  Future<_Playback> mountNote(
    WidgetTester tester, {
    bool reduced = false,
  }) async {
    final video = _Video('controls', []);
    await video.initialize();
    addTearDown(video.dispose);
    final playback = _Playback(video);
    final note = _note('controls');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [mediaPlaybackProvider.overrideWith(() => playback)],
        child: MaterialApp(
          theme: grchatDark,
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                size: const Size(800, 600),
                disableAnimations: reduced,
              ),
              child: Center(
                child: VideoNoteMessageBubble(
                  message: note,
                  metadata: note.media!,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return playback;
  }

  final ring = find.byKey(const ValueKey('timeline.ring'));
  final surface = find.byKey(const ValueKey('timeline.center'));
  testWidgets('QA A04 repeated hover does not reopen or seek', (t) async {
    final p = await mountNote(t);
    await t.tap(surface);
    await t.pumpAndSettle();
    final video = t.element(find.byType(CircularVideoViewport));
    final center = t.getCenter(ring);
    final gesture = await t.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    for (var i = 0; i < 8; i++) {
      await gesture.moveTo(center);
      await t.pump(const Duration(milliseconds: 35));
      await gesture.moveTo(Offset.zero);
      await t.pump(const Duration(milliseconds: 35));
    }
    await t.pumpAndSettle();
    await gesture.removePointer();
    expect(p.opened, ['controls']);
    expect(p.seeks, isEmpty);
    expect(p.stopped, isEmpty);
    expect(t.element(find.byType(CircularVideoViewport)), same(video));
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
  void expectEdge(WidgetTester tester) {
    final bounds = Offset.zero & tester.getSize(ring);
    expect(
      tester.renderObject(ring),
      paints
        ..arc(rect: bounds.deflate(2), strokeWidth: 4)
        ..arc(rect: bounds.deflate(2), strokeWidth: 2),
    );
    expect(tester.renderObject(ring), isNot(paints..circle()));
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
  }

  void expectDial(WidgetTester tester) {
    final radius = tester.getSize(ring).width / 2 - 10;
    expect(
      tester.renderObject(ring),
      paints
        ..circle(radius: radius)
        ..circle(radius: radius)
        ..arc(strokeWidth: 6)
        ..arc(strokeWidth: 4)
        ..circle(radius: 7)
        ..circle(radius: 5.2),
    );
  }

  testWidgets(
    'hover anywhere reveals dial, outside scrub keeps capture until release',
    (tester) async {
      final playback = await mountNote(tester);
      await tester.tap(surface);
      await tester.pumpAndSettle();
      expectEdge(tester);
      final original = tester.element(find.byType(CircularVideoViewport));
      final bounds = tester.getRect(ring);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: bounds.center);
      await tester.pumpAndSettle();
      expectDial(tester);
      expect(playback.seeks, isEmpty);
      await mouse.down(bounds.centerRight - const Offset(10, 0));
      await mouse.moveTo(bounds.bottomCenter + const Offset(0, 40));
      await tester.pumpAndSettle();
      expectDial(tester);
      expect(playback.seeks.last.position, const Duration(seconds: 4));
      await mouse.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.renderObject(ring), paints..circle());
      await tester.pumpAndSettle();
      expectEdge(tester);
      expect(
        tester.element(find.byType(CircularVideoViewport)),
        same(original),
      );
      expect(playback.opened, ['controls']);
      expect(playback.stopped, isEmpty);
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'reduced motion, touch surface and cancelled seek stay independent',
    (tester) async {
      final playback = await mountNote(tester, reduced: true);
      await tester.tap(surface);
      await tester.pumpAndSettle();
      expectEdge(tester);
      final bounds = tester.getRect(ring);
      final touch = await tester.startGesture(
        bounds.bottomCenter - const Offset(0, 8),
      );
      await tester.pump();
      expectDial(tester);
      await touch.moveTo(bounds.centerLeft - const Offset(30, 0));
      await tester.pump();
      expect(playback.seeks.last.position, const Duration(seconds: 6));
      await touch.cancel();
      await tester.pump();
      expectEdge(tester);
      await tester.tapAt(bounds.center + const Offset(28, 12));
      await tester.pump();
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(playback.seeks, hasLength(2));
      await tester.tap(surface);
      await tester.pump();
      await tester.tapAt(bounds.centerRight - const Offset(8, 0));
      await tester.pump();
      expect(playback.seeks.last.position, const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('keyboard toggles and retries without losing seek semantics', (
    tester,
  ) async {
    final playback = await mountNote(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expectDial(tester);
    expect(find.bySemanticsLabel('Перемотка видеосообщения'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pump();
    expect(playback.seeks.last.position, Duration.zero);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(playback.seeks.last.position, _length);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    playback.fail();
    await tester.pumpAndSettle();
    expect(ring, findsNothing);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    expect(
      findActionHint('Повторить воспроизведение видеосообщения'),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(playback.opened, ['controls', 'controls']);
    expectDial(tester);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('active video keeps a seek control for pointer and keyboard', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final video = _Video('widget', []);
    await video.initialize();
    addTearDown(video.dispose);
    final playback = _Playback(video);
    final notes = [_note('first'), _note('second')];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [mediaPlaybackProvider.overrideWith(() => playback)],
        child: MaterialApp(
          theme: grchatLight,
          home: Scaffold(
            body: Align(
              alignment: AlignmentDirectional.topStart,
              child: SizedBox(
                width: 254,
                child: ListView(
                  children: [
                    for (final note in notes)
                      VideoNoteMessageBubble(
                        key: ValueKey(note.id),
                        message: note,
                        metadata: note.media!,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final firstSeek = find.descendant(
      of: find.byKey(const ValueKey('first')),
      matching: find.byKey(const ValueKey('timeline.ring')),
    );
    expect(firstSeek, findsNothing);
    await tester.tap(findActionHint('Воспроизвести видеосообщение').first);
    await tester.pumpAndSettle();
    expect(firstSeek, findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final midpoint =
        tester.getRect(firstSeek).bottomCenter - const Offset(0, 10);
    await mouse.addPointer(location: midpoint);
    await mouse.down(midpoint);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(playback.seeks, hasLength(1));
    final mousePosition = playback.seeks.single.position;
    expect(mousePosition.inMilliseconds, closeTo(4000, 100));
    expect(video.value.position, mousePosition);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(playback.seeks, hasLength(2));
    expect(playback.seeks.last.position, greaterThan(mousePosition));
    expect(playback.seeks.map((request) => request.id), everyElement('first'));
    expect(find.byType(CircularVideoViewport), findsOneWidget);
    expect(
      tester
          .widget<CircularVideoViewport>(find.byType(CircularVideoViewport))
          .controller,
      same(video),
    );

    await tester.binding.setSurfaceSize(const Size(520, 195));
    await tester.pumpAndSettle();
    await tester.ensureVisible(firstSeek);
    await tester.pumpAndSettle();
    final edge = tester.getRect(firstSeek).centerRight - const Offset(10, 0);
    await mouse.down(edge);
    await mouse.moveBy(const Offset(0, 20));
    await mouse.moveBy(const Offset(0, 20));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(playback.seeks.length, greaterThan(2));
    await mouse.removePointer();
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(const Size(800, 600));
    await tester.pumpAndSettle();
    final next = find.descendant(
      of: find.byKey(const ValueKey('second')),
      matching: findActionHint('Воспроизвести видеосообщение'),
    );
    await tester.ensureVisible(next);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(firstSeek, findsNothing);
    expect(find.byKey(const ValueKey('timeline.ring')), findsOneWidget);
    expect(find.byType(CircularVideoViewport), findsOneWidget);
    expect(playback.opened, ['first', 'second']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('warm preview loops only within the visible scroll viewport', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final frames = [base64Decode(_jpeg), base64Decode(_jpeg)];
    final opened = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          videoNotePreviewLoaderProvider.overrideWithValue((message, _) async {
            opened.add(message.id);
            return frames;
          }),
        ],
        child: MaterialApp(
          theme: grchatLight,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                height: 245,
                width: 270,
                child: ListView(
                  controller: scroll,
                  children: [
                    VideoNoteMessageBubble(
                      message: _note('visible'),
                      metadata: _note('visible').media!,
                    ),
                    const SizedBox(height: 120),
                    VideoNoteMessageBubble(
                      message: _note('below'),
                      metadata: _note('below').media!,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(opened, ['visible']);
    final preview = find.byKey(const ValueKey('video-note-preview'));
    expect(preview, findsOneWidget);
    final first = tester.widget<Image>(preview).image;
    await tester.pump(videoNoteFrameInterval);
    final next = tester.widget<Image>(preview).image;
    expect(next, isNot(first));
    await tester.pump(videoNoteFrameInterval);
    expect(tester.widget<Image>(preview).image, first);

    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    expect(opened, ['visible', 'below']);
    expect(preview, findsOneWidget);
    expect(
      find
          .ancestor(of: preview, matching: find.byType(VideoNoteMessageBubble))
          .evaluate()
          .map(
            (element) => (element.widget as VideoNoteMessageBubble).message.id,
          ),
      ['below'],
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(preview, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(opened, ['visible', 'below', 'below']);
    expect(preview, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}

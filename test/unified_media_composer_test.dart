import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/broadcast_composer.dart';
import 'package:grchat_client/src/chat/widgets/chat_view.dart';
import 'package:grchat_client/src/chat/widgets/media_composer.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/media_capture_backend.dart';
import 'package:grchat_client/src/media/media_capture_video.dart';
import 'package:grchat_client/src/media/media_edit.dart';
import 'package:grchat_client/src/media/media_playback.dart';

import 'find_action_hint.dart';

class _Home extends HomeState {
  _Home(this.scope);

  final Scope scope;
  final sent = <String>[];

  @override
  HomeData build() => HomeData(scope: scope, loading: false);

  @override
  void sendTyping(bool typing) {}

  void open(Scope next) => state = state.copyWith(scope: next);

  @override
  Future<void> send(String text) async => sent.add(text);
}

class _Capture implements MediaCaptureBackend {
  final operations = <String>[];
  late File output;
  var isRecordingPaused = false;

  @override
  bool get supported => true;

  @override
  Future<void> start(File target) async {
    output = target;
    output.writeAsBytesSync([1, 2, 3]);
    operations.add('start');
  }

  @override
  Future<void> pause() async {
    isRecordingPaused = true;
    operations.add('pause');
  }

  @override
  Future<void> resume() async {
    isRecordingPaused = false;
    operations.add('resume');
  }

  @override
  Future<String?> stop() async {
    operations.add('finish');
    return output.path;
  }

  @override
  Future<void> cancel() async => operations.add('cancel');

  @override
  Future<void> dispose() async => operations.add('dispose');

  @override
  Future<bool> isPaused() async => isRecordingPaused;

  @override
  Stream<double> amplitude(Duration interval) => const Stream.empty();

  @override
  Stream<void> get paused => const Stream.empty();

  @override
  Stream<String?> get interruptions => const Stream.empty();
}

class _VideoCapture extends _Capture implements MediaVideoCaptureBackend {
  @override
  MediaCaptureVideoPreview? get preview => MediaCaptureVideoPreview(
    size: const Size(640, 480),
    cameraLabel: 'Тестовая камера',
    build: () =>
        const ColoredBox(key: ValueKey('live-camera'), color: Colors.teal),
  );

  @override
  Future<List<MediaCaptureCamera>> cameras() async =>
      throw StateError('Starting video must not open a camera chooser.');

  @override
  void requestCancellation() {}

  @override
  Future<MediaVideoMetadata> inspect(File file) async =>
      const MediaVideoMetadata(
        width: 640,
        height: 480,
        duration: Duration(seconds: 4),
      );
}

typedef _PreviewCall = ({
  bool autoPlay,
  Duration? start,
  Duration? end,
  Duration? position,
  MediaCaptureDraft? draft,
});

class _Playback extends MediaPlayback {
  final calls = <_PreviewCall>[];

  @override
  Future<void> stop() async => state = const MediaPlaybackState();

  @override
  Future<void> stopMessage(String id) async {
    if (state.id == id) await stop();
  }

  @override
  Future<void> pause() async =>
      state = state.withChanges(phase: MediaPlaybackPhase.paused);

  @override
  Future<void> playPreview({
    required String id,
    required String path,
    required int durationMs,
    MediaMessageKind kind = MediaMessageKind.voice,
    MediaCaptureDraft? draft,
    Duration? startAt,
    Duration? endAt,
    Duration? position,
    bool autoPlay = true,
  }) async {
    calls.add((
      autoPlay: autoPlay,
      start: startAt,
      end: endAt,
      position: position,
      draft: draft,
    ));
    state = MediaPlaybackState(
      id: id,
      phase: autoPlay ? MediaPlaybackPhase.playing : MediaPlaybackPhase.paused,
      position: position ?? Duration.zero,
      duration: Duration(milliseconds: durationMs),
      kind: kind,
    );
  }
}

class _Edit implements MediaEditor {
  final sendRanges = <MediaEditRange>[];
  bool exportAvailable = false;
  int released = 0;

  @override
  bool supports(MediaCaptureKind kind) => true;

  @override
  Future<List<MediaEditThumbnail>> thumbnails(
    MediaCaptureDraft draft, {
    int count = 6,
  }) async => [];

  @override
  Future<MediaEditExport> prepare(
    MediaCaptureDraft draft,
    MediaEditRange range,
  ) async {
    sendRanges.add(range);
    if (!exportAvailable) throw StateError('Test export unavailable.');
    final lease = draft.retainFile();
    return MediaEditExport(
      file: draft.file,
      metadata: draft.kind == MediaCaptureKind.video
          ? MediaMessageMetadata.video(
              durationMs: range.duration.inMilliseconds,
              width: draft.width!,
              height: draft.height!,
            )
          : MediaMessageMetadata.voice(
              durationMs: range.duration.inMilliseconds,
              waveform: draft.waveform,
            ),
      onDispose: () async {
        released++;
        lease.release();
      },
    );
  }
}

class _Upload implements FileApi {
  final calls = <({String? channel, String id, int durationMs})>[];

  @override
  Future<void> uploadMedia({
    required String? channelId,
    required String? dmId,
    required File file,
    required MediaMessageMetadata media,
    required String uploadId,
    String text = '',
    void Function(double progress)? onProgress,
    MediaTransferCancellation? cancellation,
  }) async {
    calls.add((channel: channelId, id: uploadId, durationMs: media.durationMs));
    onProgress?.call(0.5);
    if (calls.length == 1) throw StateError('Temporary upload error.');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Fixture {
  _Fixture(Scope scope, Directory temp) : home = _Home(scope) {
    container = ProviderContainer(
      overrides: [
        homeStateProvider.overrideWith(() => home),
        mediaComposerSupportedProvider.overrideWith((_) async => true),
        mediaCaptureBackendFactoryProvider.overrideWithValue(() => voice),
        mediaVideoCaptureBackendFactoryProvider.overrideWithValue((_) => video),
        mediaCaptureTempDirectoryProvider.overrideWithValue(() async => temp),
        mediaVideoThumbnailExtractorProvider.overrideWithValue(
          (_) async => null,
        ),
        mediaPlaybackProvider.overrideWith(() => playback),
        mediaEditorProvider.overrideWithValue(editor),
        fileApiProvider.overrideWithValue(upload),
      ],
    );
  }

  final _Home home;
  final voice = _Capture();
  final video = _VideoCapture();
  final playback = _Playback();
  final editor = _Edit();
  final upload = _Upload();
  late final ProviderContainer container;

  Widget app(Widget child) => UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: grchatDark,
      home: Scaffold(body: child),
    ),
  );

  Future<void> act(
    WidgetTester tester,
    MediaCapturePhase target,
    Future<void> Function() event,
  ) async {
    await event();
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (container.read(mediaCaptureProvider).phase == target) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(container.read(mediaCaptureProvider).phase, target);
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await act(tester, MediaCapturePhase.idle, () async {
      unawaited(container.read(mediaCaptureProvider.notifier).cancel());
    });
    container.dispose();
  }
}

const _chat = ChatView(onToggleMembers: _ignore, onInvite: _ignore);
void _ignore() {}

void main() {
  late Directory temp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('grchat-polish-composer-');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  testWidgets('cancelling a video retake restores the original file and trim', (
    tester,
  ) async {
    final scope = DmScope(DmThread(id: 'dm', isGroup: true, members: []), 'me');
    final fixture = _Fixture(scope, temp);
    await tester.pumpWidget(fixture.app(_chat));
    await tester.pumpAndSettle();
    await tester.tap(findActionHint('Переключиться на видеокружочек'));
    await tester.pump();
    await fixture.act(
      tester,
      MediaCapturePhase.recording,
      () => tester.tap(findActionHint('Записать видеокружочек')),
    );
    await fixture.act(
      tester,
      MediaCapturePhase.preview,
      () => tester.tap(findActionHint('Завершить запись')),
    );
    final original = fixture.container.read(mediaCaptureProvider).draft!;
    final trim = find.byType(RangeSlider);
    final bounds = tester.getRect(trim);
    await tester.dragFrom(
      Offset(bounds.left + 9, bounds.center.dy),
      const Offset(45, 0),
    );
    await tester.pumpAndSettle();
    final selected = tester.widget<RangeSlider>(trim).values;
    expect(selected.start, greaterThan(0));

    await fixture.act(
      tester,
      MediaCapturePhase.recording,
      () => tester.tap(findActionHint('Перезаписать')),
    );
    final interrupted = fixture.video.output;
    expect(original.file.existsSync(), isTrue);
    await fixture.act(
      tester,
      MediaCapturePhase.preview,
      () => tester.tap(findActionHint('Отменить запись')),
    );
    expect(fixture.container.read(mediaCaptureProvider).draft, same(original));
    expect(tester.widget<RangeSlider>(trim).values, selected);
    expect(interrupted.existsSync(), isFalse);

    await fixture.act(
      tester,
      MediaCapturePhase.recording,
      () => tester.tap(findActionHint('Перезаписать')),
    );
    final abandoned = fixture.video.output;
    await fixture.act(tester, MediaCapturePhase.preview, () async {
      fixture.home.open(
        DmScope(DmThread(id: 'other', isGroup: true, members: []), 'me'),
      );
    });
    expect(fixture.container.read(mediaCaptureProvider).draft, same(original));
    expect(abandoned.existsSync(), isFalse);
    fixture.home.open(scope);
    await tester.pumpAndSettle();
    expect(tester.widget<RangeSlider>(trim).values, selected);
    await fixture.close(tester);
    expect(original.file.existsSync(), isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets(
    'DM keeps a text draft through voice pause, Escape finish and discard',
    (tester) async {
      final scope = DmScope(
        DmThread(id: 'dm', isGroup: true, members: []),
        'me',
      );
      final fixture = _Fixture(scope, temp);
      await tester.pumpWidget(fixture.app(_chat));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Текстовый черновик');
      await tester.pump();
      expect(findActionHint('Прикрепить файл'), findsOneWidget);
      expect(findActionHint('Отправить'), findsOneWidget);
      await fixture.act(
        tester,
        MediaCapturePhase.recording,
        () => tester.tap(findActionHint('Записать голосовое сообщение')),
      );
      expect(find.byType(TextField), findsNothing);
      expect(findActionHint('Завершить запись'), findsOneWidget);
      await fixture.act(
        tester,
        MediaCapturePhase.paused,
        () => tester.tap(findActionHint('Поставить запись на паузу')),
      );
      expect(findActionHint('Продолжить запись'), findsOneWidget);
      expect(findActionHint('Завершить запись'), findsOneWidget);
      await fixture.act(
        tester,
        MediaCapturePhase.preview,
        () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
      );
      expect(fixture.voice.operations, ['start', 'pause', 'finish', 'dispose']);
      expect(findActionHint('Отправить голосовое сообщение'), findsOneWidget);
      expect(fixture.editor.sendRanges, isEmpty);

      await tester.tap(findActionHint('Прослушать запись'));
      await tester.pump();
      expect(fixture.playback.calls.single.autoPlay, isTrue);
      fixture.home.open(
        DmScope(DmThread(id: 'other', isGroup: true, members: []), 'me'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Текстовый черновик'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Другой диалог');
      fixture.home.open(scope);
      await tester.pumpAndSettle();
      expect(find.text('Другой диалог'), findsNothing);
      await tester.tap(findActionHint('Отправить голосовое сообщение'));
      await tester.pumpAndSettle();
      expect(fixture.editor.sendRanges, hasLength(1));
      expect(
        find.textContaining('Не удалось подготовить запись'),
        findsOneWidget,
      );
      await fixture.act(
        tester,
        MediaCapturePhase.idle,
        () => tester.tap(findActionHint('Удалить запись')),
      );
      expect(find.text('Текстовый черновик'), findsOneWidget);
      await tester.tap(find.byType(TextField));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(fixture.home.sent, isEmpty, reason: 'No active session');
      expect(find.text('Текстовый черновик'), findsOneWidget);
      fixture.container
          .read(sessionProvider.notifier)
          .set(Session(userId: 'me', nick: 'Fixture', token: 'test-only'));
      await tester.pump();
      await tester.tap(find.byType(TextField));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(seconds: 3));
      expect(fixture.home.sent, ['Текстовый черновик']);
      await fixture.close(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'narrow broadcast starts video directly and keeps seek separate from trim',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 620));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scope = ChannelScope(
        null,
        Channel(id: 'broadcast', name: 'Тема', type: 'broadcast'),
      );
      final fixture = _Fixture(scope, temp);
      final published = <String>[];
      await tester.pumpWidget(
        fixture.app(
          BroadcastComposer(
            scope: scope,
            accountId: 'owner',
            onPublish: (value, _) async => published.add(value),
            onQueue: _ignore,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Черновик публикации');
      await tester.pump();
      await tester.tap(findActionHint('Действия публикации'));
      await tester.pumpAndSettle();
      expect(find.text('Очередь публикаций'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(findActionHint('Переключиться на видеокружочек'));
      await tester.pump();
      expect(findActionHint('Записать голосовое сообщение'), findsNothing);
      final composer = find.byType(TextField);
      final composerBounds = tester.getRect(composer);
      await fixture.act(
        tester,
        MediaCapturePhase.recording,
        () => tester.tap(findActionHint('Записать видеокружочек')),
      );
      expect(fixture.video.operations, ['start']);
      expect(find.byKey(const ValueKey('live-camera')), findsOneWidget);
      expect(tester.getRect(composer), composerBounds);
      expect(composer.hitTestable(), findsNothing);
      await fixture.act(
        tester,
        MediaCapturePhase.preview,
        () => tester.tap(findActionHint('Завершить запись')),
      );
      expect(find.byKey(const ValueKey('live-camera')), findsNothing);
      final trim = find.byType(RangeSlider);
      final seek = find.byType(Slider);
      final bounds = tester.getRect(trim);
      await tester.dragFrom(
        Offset(bounds.left + 9, bounds.center.dy),
        const Offset(45, 0),
      );
      await tester.pumpAndSettle();
      final selected = tester.widget<RangeSlider>(trim).values;
      expect(selected.start, greaterThan(0));
      expect(selected.end, 4000);
      expect(fixture.playback.calls.last.start!.inMilliseconds, selected.start);
      expect(fixture.playback.calls.last.autoPlay, isFalse);

      await tester.tapAt(tester.getCenter(seek));
      await tester.pumpAndSettle();
      expect(tester.widget<RangeSlider>(trim).values, selected);
      final lastSeek = fixture.playback.calls.last;
      expect(lastSeek.position! > lastSeek.start!, isTrue);
      expect(lastSeek.position! < lastSeek.end!, isTrue);
      expect(lastSeek.autoPlay, isFalse);

      await tester.tap(findActionHint('Просмотреть запись'));
      await tester.pumpAndSettle();
      expect(fixture.playback.calls.last.position, lastSeek.position);
      expect(fixture.playback.calls.last.autoPlay, isTrue);
      expect(tester.takeException(), isNull);

      await fixture.act(
        tester,
        MediaCapturePhase.recording,
        () => tester.tap(findActionHint('Перезаписать')),
      );
      expect(
        fixture.video.operations.where((operation) => operation == 'start'),
        hasLength(2),
      );
      await fixture.act(
        tester,
        MediaCapturePhase.preview,
        () => tester.tap(findActionHint('Отменить запись')),
      );
      expect(tester.widget<RangeSlider>(trim).values, selected);
      await fixture.act(
        tester,
        MediaCapturePhase.idle,
        () => tester.tap(findActionHint('Удалить запись')),
      );
      expect(find.text('Черновик публикации'), findsOneWidget);
      await tester.tap(findActionHint('Действия публикации'));
      await tester.pumpAndSettle();
      expect(find.text('Очередь публикаций'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(TextField));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(published, isEmpty);
      await tester.enterText(find.byType(TextField), 'Черновик публикации');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(published, ['Черновик публикации']);
      await fixture.close(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'a failed trimmed upload survives closing and reopening the editor',
    (tester) async {
      final scope = ChannelScope(
        null,
        Channel(id: 'broadcast', name: 'Тема', type: 'broadcast'),
      );
      final fixture = _Fixture(scope, temp);
      fixture.editor.exportAvailable = true;
      await tester.pumpWidget(
        fixture.app(
          BroadcastComposer(
            scope: scope,
            accountId: 'owner',
            onPublish: (_, _) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(findActionHint('Переключиться на видеокружочек'));
      await tester.pump();
      await fixture.act(
        tester,
        MediaCapturePhase.recording,
        () => tester.tap(findActionHint('Записать видеокружочек')),
      );
      await fixture.act(
        tester,
        MediaCapturePhase.preview,
        () => tester.tap(findActionHint('Завершить запись')),
      );
      final trim = find.byType(RangeSlider);
      final bounds = tester.getRect(trim);
      await tester.dragFrom(
        Offset(bounds.left + 9, bounds.center.dy),
        const Offset(45, 0),
      );
      await tester.pumpAndSettle();
      final updatedBounds = tester.getRect(trim);
      await tester.dragFrom(
        Offset(updatedBounds.right - 9, updatedBounds.center.dy),
        const Offset(-45, 0),
      );
      await tester.pumpAndSettle();
      final selected = tester.widget<RangeSlider>(trim).values;
      expect(selected.start, greaterThan(0));
      expect(selected.end, lessThan(4000));
      final send = findActionHint('Отправить видеокружочек');
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Запись можно отправить снова'),
        findsOneWidget,
      );
      expect(tester.widget<RangeSlider>(trim).values, selected);
      expect(
        fixture.editor.sendRanges.single.duration.inMilliseconds,
        selected.end - selected.start,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        fixture.app(
          BroadcastComposer(
            scope: scope,
            accountId: 'owner',
            onPublish: (_, _) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<RangeSlider>(trim).values, selected);
      expect(tester.widget<RangeSlider>(trim).onChanged, isNull);
      await fixture.act(tester, MediaCapturePhase.idle, () => tester.tap(send));
      expect(fixture.editor.sendRanges, hasLength(1));
      expect(fixture.upload.calls, hasLength(2));
      expect(fixture.upload.calls.first, fixture.upload.calls.last);
      expect(fixture.upload.calls.last.channel, scope.channel.id);
      await fixture.close(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'discard of a failed full export can finish while its editor is mounted',
    (tester) async {
      final scope = DmScope(
        DmThread(id: 'dm', isGroup: true, members: []),
        'me',
      );
      final fixture = _Fixture(scope, temp);
      fixture.editor.exportAvailable = true;
      await tester.pumpWidget(fixture.app(_chat));
      await tester.pumpAndSettle();
      await tester.tap(findActionHint('Переключиться на видеокружочек'));
      await tester.pump();
      await fixture.act(
        tester,
        MediaCapturePhase.recording,
        () => tester.tap(findActionHint('Записать видеокружочек')),
      );
      await fixture.act(
        tester,
        MediaCapturePhase.preview,
        () => tester.tap(findActionHint('Завершить запись')),
      );
      await tester.tap(findActionHint('Отправить видеокружочек'));
      await tester.pumpAndSettle();
      expect(fixture.upload.calls, hasLength(1));
      expect(fixture.editor.released, 1);
      await fixture.act(
        tester,
        MediaCapturePhase.idle,
        () async => unawaited(
          fixture.container.read(mediaCaptureProvider.notifier).cancel(),
        ),
      );
      await fixture.close(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'losing broadcast edit permission ends a take without changing the scope key',
    (tester) async {
      ChannelScope scope(String role) => ChannelScope(
        null,
        Channel(id: 'broadcast', name: 'Тема', type: 'broadcast', role: role),
      );
      final fixture = _Fixture(scope('editor'), temp);
      await tester.pumpWidget(fixture.app(_chat));
      await tester.pumpAndSettle();
      await tester.tap(findActionHint('Переключиться на видеокружочек'));
      await tester.pump();
      await fixture.act(
        tester,
        MediaCapturePhase.recording,
        () => tester.tap(findActionHint('Записать видеокружочек')),
      );
      await fixture.act(tester, MediaCapturePhase.preview, () async {
        fixture.home.open(scope('member'));
      });
      expect(fixture.video.operations, ['start', 'finish', 'dispose']);
      expect(findActionHint('Отправить видеокружочек'), findsNothing);
      await fixture.close(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

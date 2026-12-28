import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/file_activity.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/desktop/shell/desktop_shell.dart';
import 'package:grchat_client/src/desktop/shell/native_caption.dart';
import 'package:grchat_client/src/desktop/shell/player_panel.dart';
import 'package:grchat_client/src/desktop/shell/shell_activity.dart';
import 'package:grchat_client/src/desktop/shell/update_panel.dart';
import 'package:grchat_client/src/media/media_capture.dart';
import 'package:grchat_client/src/media/player/global_player.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/update/update_activity.dart';
import 'package:grchat_client/src/update/update_service.dart';
import 'package:grchat_client/src/widgets/connection_banner.dart';

const _frame = (height: 38.0, reserved: 146.0);
const _result = <String, Object>{
  'version': 1,
  'active': true,
  'heightDp': 38.0,
  'clientWidthDp': 1040,
  'controlsLeftDp': 894,
  'controlsRightDp': 1040,
};
const _regions = (
  end: 80.0,
  centerStart: 210.0,
  centerEnd: 480.0,
  dark: false,
  background: 0xffabcdef,
);
const _call = (kind: ShellCall.direct, title: 'Лена', ringing: false);
const _files = (
  pending: 1,
  visible: 1,
  direction: FileDirection.download,
  percent: 64,
);
const _note = (message: 'Обновление доступно', critical: false);
final _package = UpdateInfo(
  version: '4.0.2',
  tag: 'v4.0.2',
  url: 'https://example.invalid/demo.zip',
  sizeBytes: 5242880,
  prerelease: false,
  notes: 'Исправлена навигация',
);
Finder _key(String key) => find.byKey(ValueKey(key));

class _PendingHttp implements HttpClient {
  final started = Completer<void>();
  final closed = Completer<void>();
  final release = Completer<HttpClientRequest>();
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    started.complete();
    return release.future;
  }

  @override
  void close({bool force = false}) {
    if (force && !closed.isCompleted) closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QuitUpdate extends UpdateCenter {
  void offer() =>
      state = UpdateUiState(status: UpdateStatus.available, info: _package);
}

class _Updates extends UpdateCenter {
  int downloads = 0;
  int installs = 0;

  @override
  UpdateUiState build() => const UpdateUiState();

  void show(UpdateStatus status) => state = UpdateUiState(
    status: status,
    info: status == UpdateStatus.idle ? null : _package,
    progress: status == UpdateStatus.downloading ? .52 : null,
  );

  @override
  Future<void> download() async {
    downloads++;
    show(UpdateStatus.downloading);
  }

  @override
  Future<void> install() async {
    installs++;
  }
}

class _Home extends HomeState {
  @override
  HomeData build() => const HomeData(loading: false);
}

class _Queue extends GlobalPlayer {
  void present() {
    state = GlobalPlayerState(
      queue: state.queue,
      index: 0,
      phase: MediaPlaybackPhase.paused,
      position: const Duration(seconds: 92),
      duration: const Duration(seconds: 204),
    );
  }
}

class _NoPlayer extends GlobalPlayer {
  @override
  GlobalPlayerState build() => const GlobalPlayerState();
}

Future<void> _pumpShell(
  WidgetTester t,
  ProviderContainer app,
  NativeCaption caption, {
  Size size = const Size(1024, 720),
  bool reduced = false,
  double scale = 1,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final nav = GlobalKey<NavigatorState>();
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: app,
      child: MaterialApp(
        theme: grchatDark,
        navigatorKey: nav,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            textScaler: TextScaler.linear(scale),
          ),
          child: DesktopShell(caption: caption, navigator: nav, child: child!),
        ),
        home: Scaffold(
          body: ListView(
            children: [
              const ConnectionBanner(),
              Builder(
                builder: (context) =>
                    Text('Высота ${MediaQuery.sizeOf(context).height.round()}'),
              ),
              const TextField(key: ValueKey('draft')),
            ],
          ),
        ),
      ),
    ),
  );
  await t.pump();
  addTearDown(() {
    caption.dispose();
    app.dispose();
  });
}

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      'Shell volume keeps the bridge, follows focus and releases the overlay reduced=$reduced',
      (t) async {
        final native = NativeCaption()..value = _frame;
        final app = ProviderContainer(
          overrides: [
            updateCenterProvider.overrideWith(_Updates.new),
            homeStateProvider.overrideWith(_Home.new),
            globalPlayerProvider.overrideWith(_Queue.new),
            connStatusProvider.overrideWith(
              (_) => Stream.value(ConnStatus.connected),
            ),
          ],
        );
        app
            .read(sessionProvider.notifier)
            .set(Session(userId: 'local', nick: 'Demo', token: ''));
        await _pumpShell(
          t,
          app,
          native,
          size: const Size(1280, 720),
          reduced: reduced,
        );
        final player = app.read(globalPlayerProvider.notifier) as _Queue;
        expect(player.enqueueLocal(File('Blue Hours.wav')), isTrue);
        player.present();
        await t.pumpAndSettle();
        final speaker = _key('shell.media.volume');
        final overlay = _key('shell.volume.popup');
        final slider = _key('shell.volume.slider');
        expect(speaker.hitTestable(), findsOneWidget);
        expect(overlay, findsNothing);
        final title = t.getRect(_key('shell.status'));
        final pointer = await t.createGesture(kind: PointerDeviceKind.mouse);
        await pointer.addPointer(location: const Offset(5, 300));
        addTearDown(pointer.removePointer);
        final origin = t.getCenter(speaker);
        await pointer.moveTo(origin);
        await t.pumpAndSettle();
        expect(overlay, findsOneWidget);
        final rect = t.getRect(overlay);
        expect(rect.width, 48);
        expect(rect.top - t.getBottomLeft(speaker).dy, closeTo(13, 1));
        await pointer.moveTo(Offset(rect.center.dx, rect.top - 7));
        await t.pump(const Duration(milliseconds: 330));
        expect(overlay, findsOneWidget);
        expect(t.getRect(_key('shell.status')), title);
        expect(slider.hitTestable(), findsOneWidget);
        await pointer.down(rect.center);
        await pointer.moveTo(rect.bottomCenter - const Offset(0, 30));
        await pointer.moveTo(rect.bottomRight + const Offset(80, 0));
        await t.pump(const Duration(milliseconds: 390));
        expect(overlay, findsOneWidget);
        await pointer.up();
        await t.pump(const Duration(milliseconds: 119));
        expect(overlay, findsOneWidget);
        await pointer.moveTo(origin);
        await t.pumpAndSettle();
        await pointer.moveTo(const Offset(20, 300));
        await t.pump(const Duration(milliseconds: 125));
        await t.pumpAndSettle();
        expect(overlay, findsNothing);
        t.widget<IconButton>(speaker).focusNode!.requestFocus();
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await t.pumpAndSettle();
        expect(overlay, findsOneWidget);
        final original = app.read(globalPlayerProvider).volume;
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        expect(
          app.read(globalPlayerProvider).volume,
          closeTo(original - .05, .001),
        );
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(overlay, findsNothing);
        // The drag outside the track ended at its lower bound. Verify
        // restoration at a deliberately non-default audible level.
        await player.setVolume(.37);
        await t.pumpAndSettle();
        final before = app.read(globalPlayerProvider).volume;
        expect(before, .37);
        await t.tap(speaker);
        await t.pumpAndSettle();
        expect(overlay, findsOneWidget);
        expect(app.read(globalPlayerProvider).volume, before);
        await t.tapAt(const Offset(10, 300));
        await t.pumpAndSettle();
        expect(overlay, findsNothing);
        await pointer.moveTo(origin);
        await pointer.down(origin);
        await pointer.up();
        await t.pumpAndSettle();
        expect(app.read(globalPlayerProvider).volume, 0);
        await pointer.down(origin);
        await pointer.up();
        await t.pumpAndSettle();
        expect(app.read(globalPlayerProvider).volume, before);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 320));
        expect(t.takeException(), isNull);
      },
    );
  }

  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'caption bounds reject malformed geometry and preserve native fallback',
    () {
      expect(parseCaptionFrame(_result), _frame);
      expect(parseCaptionFrame({'version': 1, 'active': false}), systemFrame);
      for (final (name, value) in <(String, Object)>[
        ('active', 1),
        ('version', 2),
        ('heightDp', 42),
        ('heightDp', double.nan),
        ('controlsLeftDp', 1040),
        ('controlsLeftDp', -1),
        ('clientWidthDp', 900),
        ('controlsRightDp', double.infinity),
        ('controlsRightDp', 800),
      ]) {
        expect(
          parseCaptionFrame({..._result, name: value}),
          isNull,
          reason: name,
        );
      }
    },
  );

  test('hit-test layout reserves a drag gap and a stable native caption at all sizes', () {
    for (final width in [400.0, 401.0, 560.0, 720.0, 1024.0, 1600.0]) {
      for (final reserved in [138.0, 146.0, 151.5, 184.0]) {
        for (final scale in [1.0, 1.5, 2.0]) {
          final layout = captionLayout(
            width: width,
            reserved: reserved,
            statusWidth: 450,
            updateWidth: 110 * scale,
          );
          expect(layout.usable + reserved, width);
          expect(layout.centerWidth, greaterThanOrEqualTo(72));
          expect(layout.update, greaterThanOrEqualTo(36));
          expect(
            layout.centerStart + layout.centerWidth + layout.update + 6,
            lessThanOrEqualTo(layout.usable),
          );
          expect(
            layout.usable - layout.update - layout.centerWidth - 44,
            greaterThanOrEqualTo(38),
          );
        }
      }
    }
    expect(
      captionLayout(
        width: 400,
        reserved: 142,
        statusWidth: 0,
        updateWidth: 0,
      ).update,
      0,
    );
  });

  test(
    'native caption serializes coalesced edits and restores DWM on stop',
    () async {
      const channel = MethodChannel('grchat/test-caption');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <Map>[];
      final gate = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'configureTitleBar');
        calls.add(call.arguments as Map);
        if (calls.length == 1) await gate.future;
        return _result;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final native = NativeCaption(channel: channel);
      addTearDown(native.dispose);
      final start = native.start();
      await Future<void>.delayed(Duration.zero);
      final r1 = native.configure(_regions);
      final r2 = native.configure((
        end: 110.0,
        centerStart: 320.0,
        centerEnd: 448.0,
        dark: true,
        background: 0x00112233,
      ));
      gate.complete();
      await Future.wait([start, r1, r2]);
      expect(native.value, _frame);
      expect(calls, hasLength(2));
      expect(calls.last['interactiveEndDp'], 110);
      expect(calls.last['captionColor'], 0xff112233);
      await native.stop();
      expect(native.value, systemFrame);
      expect(calls.last['enabled'], false);
      await native.configure(_regions);
      expect(calls, hasLength(3));
    },
  );

  test(
    'unavailable runner and malformed reply leave a usable system window',
    () async {
      const channel = MethodChannel('grchat/test-caption-fallback');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final old = NativeCaption(channel: channel);
      await old.start();
      expect(old.value, systemFrame);
      old.dispose();
      final toggles = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        toggles.add(call.arguments['enabled'] as bool);
        return {..._result, 'heightDp': 80};
      });
      final invalid = NativeCaption(channel: channel);
      await invalid.start();
      await Future<void>.delayed(Duration.zero);
      expect(invalid.value, systemFrame);
      expect(toggles, [true, false]);
      invalid.dispose();
    },
  );

  test('only system events compete for the caption, in order', () {
    final offline = selectShellActivity(
      connection: ConnStatus.offline,
      restored: true,
      conversation: _call,
      media: true,
      files: _files,
      notice: _note,
    );
    expect(offline.process, ShellProcess.offline);
    expect(offline.hasMedia, isTrue);
    expect(offline.files, 1);
    expect(
      selectShellActivity(
        connection: ConnStatus.connecting,
        conversation: _call,
      ).process,
      ShellProcess.reconnecting,
    );
    expect(
      selectShellActivity(restored: true, conversation: _call).process,
      ShellProcess.restored,
    );
    expect(
      selectShellActivity(
        notice: (message: 'Ошибка', critical: true),
        conversation: _call,
      ).process,
      ShellProcess.critical,
    );
    expect(
      selectShellActivity(conversation: _call, media: true).process,
      ShellProcess.call,
    );
    expect(
      selectShellActivity(media: true, files: _files).process,
      ShellProcess.player,
    );
    expect(
      selectShellActivity(files: _files, notice: _note).label,
      'Загрузка файла · 64%',
    );
    expect(selectShellActivity(notice: _note).process, ShellProcess.notice);
    expect(selectShellActivity().process, ShellProcess.none);
  });

  test('restart guard covers any call, preview, recording, draft and private transfer', () {
    RestartBlocker? guard({
      bool call = false,
      bool draft = false,
      bool busy = false,
      MediaCapturePhase phase = MediaCapturePhase.idle,
    }) => restartBlocker(
      conversation: call,
      hasDraft: draft,
      capture: phase,
      files: busy,
    );
    expect(guard(), isNull);
    expect(guard(phase: MediaCapturePhase.failed), isNull);
    for (final phase in MediaCapturePhase.values.where(
      (v) => v != MediaCapturePhase.idle && v != MediaCapturePhase.failed,
    )) {
      expect(guard(phase: phase), RestartBlocker.recording);
    }
    expect(guard(call: true, busy: true), RestartBlocker.conversation);
    expect(guard(draft: true), RestartBlocker.recording);
    expect(guard(busy: true), RestartBlocker.transfer);
  });

  test('file activity is synchronous, coalesces, conceals private metadata and frees on errors', () async {
    final files = FileActivity();
    final events = <FileActivityState>[];
    final sub = files.changes.listen(events.add);
    final stop = Completer<void>();
    final hidden = files.privateTransfer(() => stop.future);
    expect(files.busy, isTrue);
    expect(files.current.visible, 0);
    final done = Completer<void>();
    late void Function(double) lateTick;
    final visible = files.track<void>(FileDirection.download, (tick) async {
      lateTick = tick;
      tick(.34);
      tick(.345);
      tick(double.nan);
      tick(.64);
      await done.future;
      throw StateError('cancelled');
    });
    expect(files.current.percent, 64);
    expect(files.current.pending, 2);
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(1));
    expect(events.single.visible, 1);
    done.complete();
    await expectLater(visible, throwsStateError);
    lateTick(.9);
    expect(files.current.percent, isNull);
    expect(files.current.pending, 1);
    expect(files.busy, isTrue);
    stop.complete();
    await hidden;
    expect(files.busy, isFalse);
    await sub.cancel();
    await files.dispose();
  });

  test(
    'an open still image blocks restart through asynchronous cleanup',
    () async {
      final files = FileActivity();
      final pending = Completer<void>();
      var releases = 0;
      final release = files.retainPreview(() {
        releases++;
        return pending.future;
      });
      expect(files.busy, isTrue);
      expect(files.previewing, isTrue);
      expect(files.current.visible, 0);
      expect(
        restartBlocker(
          conversation: false,
          capture: MediaCapturePhase.idle,
          hasDraft: false,
          files: files.busy,
          preview: files.previewing,
        ),
        RestartBlocker.preview,
      );
      final first = release();
      expect(release(), same(first));
      await Future<void>.delayed(Duration.zero);
      expect(files.previewing, isTrue);
      pending.complete();
      await first;
      expect(files.busy, isFalse);
      expect(files.previewing, isFalse);
      expect(releases, 1);
      await files.dispose();
    },
  );

  test('release notes drop control characters and never split a Unicode code point', () {
    expect(UpdateCenter.releaseNotes(' A\u202E\u0000B\nC '), 'AB\nC');
    expect(UpdateCenter.releaseNotes(['unexpected']), isEmpty);
    final notes = UpdateCenter.releaseNotes('🚀' * 6000);
    expect(notes.runes.length, 4096);
    expect(notes.endsWith('…'), isTrue);
    expect(notes.contains('\uFFFD'), isFalse);
    expect(playerTime(3661), '1:01:01');
    expect(playerTime(-99), '0:00');
  });
  test(
    'quitting waits for only its own interrupted update directory',
    () async {
      final folder = await Directory.systemTemp.createTemp('gr-update-close-');
      addTearDown(() => folder.delete(recursive: true));
      final sibling = await Directory.fromUri(
        folder.uri.resolve('grchat_updSibling/'),
      ).create();
      final backup = await File.fromUri(sibling.uri.resolve('apply.log'))
          .writeAsString('keep');
      final app = ProviderContainer(
        overrides: [updateCenterProvider.overrideWith(_QuitUpdate.new)],
      );
      addTearDown(app.dispose);
      final update = app.read(updateCenterProvider.notifier) as _QuitUpdate;
      update.offer();
      final client = _PendingHttp();
      await IOOverrides.runZoned(
        () => HttpOverrides.runZoned(() async {
          final download = update.download();
          await client.started.future.timeout(const Duration(seconds: 5));
          expect(await folder.list().length, 2);
          var done = false;
          final shutdown = update.shutdown().then((_) {
            done = true;
          });
          await client.closed.future;
          await Future<void>.delayed(Duration.zero);
          expect(done, isFalse);
          client.release.completeError(const SocketException('interrupted'));
          await Future.wait([shutdown, download]);
          await update.shutdown();
          await update.download();
          expect(done, isTrue);
          expect(await folder.list().length, 1);
          expect(await backup.readAsString(), 'keep');
        }, createHttpClient: (_) => client),
        getSystemTempDirectory: () => folder,
      );
    },
    skip: !UpdateCenter.supportsInstall,
  );

  testWidgets(
    'update checks start once, never overlap, retry later and stop cleanly',
    (t) async {
      final first = Completer<void>();
      var calls = 0;
      final poller = UpdatePoller(() async {
        calls++;
        if (calls == 1) await first.future;
        if (calls == 2) throw const SocketException('simulated');
      });
      poller.start();
      poller.start();
      expect(calls, 1);
      expect(UpdatePoller.interval, const Duration(minutes: 25));
      await t.pump(const Duration(minutes: 25));
      expect(calls, 1);
      first.complete();
      await t.pump();
      await t.pump(const Duration(minutes: 25));
      expect(calls, 2);
      await t.pump(const Duration(minutes: 25));
      expect(calls, 3);
      poller.dispose();
      await t.pump(const Duration(hours: 2));
      expect(calls, 3);
    },
  );

  testWidgets(
    'DWM fallback preserves navigator, draft, usable height and no extra controls',
    (t) async {
      final native = NativeCaption()..value = _frame;
      final app = ProviderContainer();
      await _pumpShell(t, app, native);
      expect(find.text('Высота 682'), findsOneWidget);
      expect(_key('shell.caption'), findsOneWidget);
      expect(_key('shell.status'), findsNothing);
      expect(_key('shell.update'), findsNothing);
      await t.enterText(_key('draft'), 'не потерять');
      native.value = systemFrame;
      await t.pump();
      expect(find.text('Высота 720'), findsOneWidget);
      expect(_key('shell.caption'), findsNothing);
      expect(find.text('не потерять'), findsOneWidget);
      native.value = _frame;
      await t.pump();
      expect(find.text('не потерять'), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'updater grows left on hover and keyboard focus without moving DWM',
    (t) async {
      final native = NativeCaption()..value = _frame;
      final app = ProviderContainer(
        overrides: [
          updateCenterProvider.overrideWith(_Updates.new),
          updateChannelProvider.overrideWith(
            (_) async => UpdateChannel.release,
          ),
        ],
      );
      final updates = app.read(updateCenterProvider.notifier) as _Updates;
      updates.show(UpdateStatus.available);
      await _pumpShell(t, app, native);
      final button = _key('shell.update');
      final initial = t.getRect(button);
      expect(initial.width, 36);
      expect(initial.right, lessThanOrEqualTo(1024 - _frame.reserved));
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(initial.center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      final moving = t.getRect(button);
      expect(moving.width, greaterThan(36));
      expect(moving.width, lessThan(110));
      expect(moving.right, initial.right);
      await t.pump(const Duration(milliseconds: 200));
      expect(t.getRect(button).width, 110);
      expect(find.text('Обновить'), findsOneWidget);
      await mouse.moveTo(Offset.zero);
      await t.pumpAndSettle();
      expect(t.getRect(button), initial);
      await t.tap(_key('draft'));
      await t.pumpAndSettle();
      final editor = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.f6);
      await t.pumpAndSettle();
      expect(t.getRect(button).right, initial.right);
      expect(find.text('Обновить'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(editor));
      expect(t.getRect(button), initial);
      await t.sendKeyEvent(LogicalKeyboardKey.f6);
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.byType(UpdatePanel), findsOneWidget);
      expect(find.text('Исправлена навигация'), findsOneWidget);
      expect(updates.downloads, 0);
      expect(updates.installs, 0);
      await t.tap(find.text('Позже'));
      await t.pumpAndSettle();
      expect(find.byType(UpdatePanel), findsNothing);
      expect(updates.installs, 0);
      updates.show(UpdateStatus.idle);
      await t.pump();
      expect(button, findsNothing);
    },
  );

  for (final (width, height, scale) in [
    (1280.0, 720.0, 1.0),
    (400.0, 600.0, 2.0),
  ]) {
    testWidgets(
      'media strip opens a real queue and preserves draft at $width × $scale',
      (t) async {
        final native = NativeCaption()..value = _frame;
        final app = ProviderContainer(
          overrides: [
            updateCenterProvider.overrideWith(_Updates.new),
            homeStateProvider.overrideWith(_Home.new),
            globalPlayerProvider.overrideWith(_Queue.new),
            connStatusProvider.overrideWith(
              (_) => Stream.value(ConnStatus.connected),
            ),
          ],
        );
        app
            .read(sessionProvider.notifier)
            .set(Session(userId: 'local', nick: 'Demo', token: ''));
        await _pumpShell(
          t,
          app,
          native,
          size: Size(width, height),
          scale: scale,
        );
        await t.enterText(_key('draft'), 'Черновик');
        final player = app.read(globalPlayerProvider.notifier) as _Queue;
        expect(player.enqueueLocal(File('Blue Hours.wav')), isTrue);
        expect(player.enqueueLocal(File('Поезд.flac')), isTrue);
        player.present();
        await t.pumpAndSettle();
        expect(app.read(shellActivityProvider).process, ShellProcess.player);
        final queue = _key('shell.media.queue');
        if (width > 800) {
          expect(_key('shell.media.play').hitTestable(), findsOneWidget);
          final title = t.getRect(find.text('Blue Hours.wav'));
          final progress = t.getRect(find.byType(LinearProgressIndicator));
          expect(title.bottom, lessThanOrEqualTo(progress.top));
        }
        expect(queue.hitTestable(), findsOneWidget);
        await t.tap(queue);
        await t.pumpAndSettle();
        expect(_key('player.panel'), findsOneWidget);
        expect(_key('player.close').hitTestable(), findsOneWidget);
        for (final name in [
          'player.add',
          'player.close',
          'player.seek',
          'player.toggle',
        ]) {
          final rect = t.getRect(_key(name));
          expect(rect.width, greaterThanOrEqualTo(44), reason: name);
          expect(rect.height, greaterThanOrEqualTo(44), reason: name);
        }
        if (width > 800) {
          expect(_key('player.toggle').hitTestable(), findsOneWidget);
          t.view.physicalSize = const Size(400, 600);
          await t.pumpAndSettle();
          expect(_key('player.panel'), findsOneWidget);
        }
        await t.tap(_key('player.close'));
        await t.pumpAndSettle();
        expect(_key('player.panel'), findsNothing);
        expect(find.text('Черновик'), findsOneWidget);
        expect(app.read(globalPlayerProvider).queue, hasLength(2));
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'small window with 200% text retains update, retry and draft targets',
    (t) async {
      final native = NativeCaption()..value = _frame;
      final states = StreamController<ConnStatus>.broadcast();
      final app = ProviderContainer(
        overrides: [
          updateCenterProvider.overrideWith(_Updates.new),
          globalPlayerProvider.overrideWith(_NoPlayer.new),
          connStatusProvider.overrideWith((_) => states.stream),
        ],
      );
      app
          .read(sessionProvider.notifier)
          .set(Session(userId: 'local', nick: 'Demo', token: ''));
      (app.read(updateCenterProvider.notifier) as _Updates).show(
        UpdateStatus.available,
      );
      await _pumpShell(
        t,
        app,
        native,
        size: const Size(400, 600),
        scale: 2,
        reduced: true,
      );
      app.read(shellNoticeProvider.notifier).show('Загружаем настройки');
      await t.pump();
      expect(find.text('Загружаем настройки'), findsOneWidget);
      states.add(ConnStatus.offline);
      await t.pump();
      await t.pump();
      expect(find.text('Нет соединения'), findsOneWidget);
      expect(find.text('Соединение потеряно. Переподключаемся…'), findsNothing);
      final button = _key('shell.update');
      final status = _key('shell.status');
      final compact = t.getRect(button);
      final center = t.getRect(status);
      expect(compact.width, 36);
      expect(center.right, lessThanOrEqualTo(compact.left));
      expect(compact.right, lessThanOrEqualTo(400 - _frame.reserved));
      expect(_key('draft'), findsOneWidget);
      states.add(ConnStatus.connecting);
      await t.pump();
      await t.pump();
      expect(find.text('Переподключение…'), findsOneWidget);
      states.add(ConnStatus.connected);
      await t.pump();
      await t.pump();
      expect(find.text('Соединение восстановлено'), findsOneWidget);
      await t.pump(const Duration(milliseconds: 3050));
      await t.pump();
      expect(find.text('Загружаем настройки'), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      expect(status, findsNothing);
      expect(t.takeException(), isNull);
      await states.close();
    },
  );

  testWidgets(
    'separate update confirmation stays disabled while the user is busy',
    (t) async {
      final native = NativeCaption()..value = _frame;
      final app = ProviderContainer(
        overrides: [
          updateCenterProvider.overrideWith(_Updates.new),
          restartActivityProvider.overrideWith(
            (ref) => RestartBlocker.conversation,
          ),
          updateChannelProvider.overrideWith(
            (_) async => UpdateChannel.release,
          ),
        ],
      );
      final updates = app.read(updateCenterProvider.notifier) as _Updates;
      updates.show(UpdateStatus.available);
      await _pumpShell(t, app, native, size: const Size(400, 600), scale: 2);
      await t.tap(_key('shell.update'));
      await t.pumpAndSettle();
      if (UpdateCenter.supportsInstall) {
        await t.tap(_key('updater.download'));
        await t.pump();
        expect(updates.downloads, 1);
        expect(find.textContaining('52%'), findsWidgets);
        await t.tap(find.text('Отменить загрузку'));
        await t.pumpAndSettle();
        expect(app.read(updateCenterProvider).status, UpdateStatus.available);
      }
      updates.show(UpdateStatus.ready);
      await t.pump();
      await t.pump();
      expect(find.text(RestartBlocker.conversation.hint), findsOneWidget);
      if (UpdateCenter.supportsInstall) {
        expect(
          t.widget<FilledButton>(_key('updater.install')).onPressed,
          isNull,
        );
      }
      expect(updates.installs, 0);
      await t.tap(find.text('Позже'));
      await t.pumpAndSettle();
      expect(updates.installs, 0);
      await t.pump(const Duration(seconds: 5));
      expect(t.takeException(), isNull);
    },
  );
}

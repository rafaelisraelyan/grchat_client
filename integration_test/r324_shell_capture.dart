part of 'redesign_walkthrough_test.dart';

/// Synthetic updater, never fetches a real release or runs an installer.
/// The frame inset is deterministic here. Native DWM is exercised separately.
class _ShellUpdates extends UpdateCenter {
  final package = UpdateInfo(
    version: '4.0.2',
    tag: 'v4.0.2',
    url: 'https://example.invalid/update.zip',
    sizeBytes: 28730982,
    prerelease: false,
    notes: 'Исправили положение окна при переходе между мониторами. В плеере теперь можно менять порядок записей.',
  );
  @override
  UpdateUiState build() => const UpdateUiState();
  void set(UpdateStatus status) => state = status == UpdateStatus.idle
      ? const UpdateUiState()
      : UpdateUiState(
          status: status,
          info: package,
          progress: status == UpdateStatus.downloading ? .52 : null,
        );
  @override
  Future<void> check() async => set(UpdateStatus.available);
  @override
  Future<void> checkInBackground() async =>
      throw StateError('Unexpected background request');
  @override
  Future<void> download() async => set(UpdateStatus.downloading);
  @override
  Future<void> install() async => throw StateError('Unexpected restart');
}

class _ShellPlayer extends GlobalPlayer {
  void seed() {
    // Real selection, ordering and queue. Presentation of progress is injected.
    // No files are read, no audio device is opened in this visual matrix.
    for (final name in [
      'Blue Hours.wav',
      'Ночной поезд.flac',
      'Северный ветер.mp3',
    ]) {
      if (!enqueueLocal(File(name))) {
        throw StateError('Synthetic track rejected');
      }
    }
    state = GlobalPlayerState(
      queue: state.queue,
      index: 0,
      phase: MediaPlaybackPhase.playing,
      position: const Duration(seconds: 102),
      duration: const Duration(seconds: 208),
      volume: .68,
    );
  }
}

Future<void> _shellMatrix(
  WidgetTester t,
  AtlasEvidence cap,
  ProviderContainer app,
  HomeData data,
  StreamController<ConnStatus> link,
) async {
  final home = app.read(homeStateProvider.notifier);
  final updates = app.read(updateCenterProvider.notifier) as _ShellUpdates;
  final appearance = app.read(appearanceProvider.notifier);
  Finder key(String tag) => find.byKey(ValueKey(tag));
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  Future<void> size(double width, double height, {double scale = 1}) async {
    t.platformDispatcher.textScaleFactorTestValue = scale;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, height);
    await _settle(t);
    expect(t.takeException(), isNull);
    expect(t.getSize(key('shell.caption')), Size(width, 38));
  }

  Future<void> frame(String tag, {bool light = false}) async {
    await _settle(t);
    expect(t.takeException(), isNull);
    await cap.save(tag, light ? 'light' : 'dark');
  }

  await size(900, 720);
  link.add(ConnStatus.offline);
  await frame('shell-offline');
  link.add(ConnStatus.connecting);
  await frame('tablet-rooms');
  expect(find.text('Переподключение…'), findsOneWidget);
  link.add(ConnStatus.connected);
  await frame('shell-restored');
  expect(find.text('Соединение восстановлено'), findsOneWidget);
  await t.pump(const Duration(seconds: 4));
  await size(1280, 720);
  await home.selectDm(data.dms.firstWhere((dm) => dm.id == 'lena'));
  await frame('dm');
  expect(key('shell.update'), findsNothing);
  expect(key('shell.status'), findsNothing);
  final field = find
      .descendant(of: find.byType(ChatView), matching: find.byType(TextField))
      .first;
  await t.enterText(field, 'Встретимся у причала');
  final edit = t.widget<TextField>(field).controller;
  await updates.check();
  await t.pump(const Duration(seconds: 5));
  await size(400, 600);
  await frame('mobile-chat');
  expect(key('chat.header'), findsOneWidget);
  expect(find.text('GRChat'), findsNothing);
  expect(key('chat.more').hitTestable(), findsOneWidget);
  expect(t.getSize(key('chat.back')).shortestSide, greaterThanOrEqualTo(44));
  expect(t.getSize(key('shell.update')).width, 36);
  expect(t.getTopRight(key('shell.update')).dx, lessThanOrEqualTo(254));
  await size(400, 600, scale: 2);
  await frame('shell-small-200');
  expect(t.getSize(field).width, greaterThan(320));
  expect(t.widget<TextField>(field).focusNode?.hasFocus, isTrue);
  await t.tap(key('chat.more'));
  await frame('compact-chat-actions');
  expect(find.text('Настройки приложения'), findsOneWidget);
  expect(find.text('Поиск'), findsOneWidget);
  await t.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(t);
  expect(t.widget<TextField>(field).controller, same(edit));
  // A settled chat remains pixel-identical before and after the motion
  // change. Sample the live transition separately without substituting it
  // for the original mobile-chat baseline.
  await size(400, 600);
  await t.tap(key('chat.back'));
  await frame('narrow-list');
  final dm = key('dm.row.lena');
  await t.ensureVisible(dm);
  await t.tap(dm);
  await t.pump();
  await t.pump(const Duration(milliseconds: 48));
  expect(key('chat.header'), findsOneWidget);
  await cap.save('narrow-return-motion', 'dark');
  await frame('narrow-return-rest');
  expect(t.widget<TextField>(field).controller, same(edit));
  expect(edit?.text, 'Встретимся у причала');
  expect(t.takeException(), isNull);
  await appearance.select(GrchatTheme.light);
  await size(1440, 900);
  await frame('shell-update-idle', light: true);
  final pointer = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
  await pointer.addPointer(location: Offset.zero);
  final button = key('shell.update');
  final start = t.getRect(button);
  await pointer.moveTo(start.center);
  await t.pump();
  await t.pump(const Duration(milliseconds: 220));
  final expanded = t.getRect(button);
  expect(expanded.right, start.right);
  expect(expanded.left, lessThan(start.left));
  expect(expanded.right, lessThanOrEqualTo(1440 - 146));
  await cap.save('desktop-light', 'light');
  await pointer.removePointer();
  await t.pumpAndSettle();
  await t.tap(button);
  await frame('shell-release-notes', light: true);
  expect(key('updater.panel'), findsOneWidget);
  await t.tap(key('updater.download'));
  await frame('shell-update-progress', light: true);
  updates.set(UpdateStatus.ready);
  final finish = Completer<void>();
  final transfer = windowFiles.track(FileDirection.download, (report) {
    report(.64);
    return finish.future;
  });
  try {
    await frame('shell-update-busy', light: true);
    expect(t.widget<FilledButton>(key('updater.install')).onPressed, isNull);
    await t.tap(find.text('Позже'));
    updates.set(UpdateStatus.idle);
    await appearance.select(GrchatTheme.defaultTheme);
    await size(1280, 720);
    await frame('shell-files');
    expect(app.read(shellActivityProvider).process, ShellProcess.files);
    final player = app.read(globalPlayerProvider.notifier) as _ShellPlayer;
    player.seed();
    await frame('media-strip');
    expect(app.read(shellActivityProvider).process, ShellProcess.player);
    expect(key('shell.media.play').hitTestable(), findsOneWidget);
    expect(key('shell.media.queue').hitTestable(), findsOneWidget);
    await t.tap(key('shell.media.queue'));
    await frame('media-queue');
    expect(key('player.toggle').hitTestable(), findsOneWidget);
    await t.tap(key('player.close'));
    await _settle(t);
    expect(t.widget<TextField>(field).controller, same(edit));
    expect(edit?.text, 'Встретимся у причала');
    final first = app.read(globalPlayerProvider).current;
    await home.selectDm(data.dms.firstWhere((dm) => dm.id == 'team'));
    await frame('shell-player-other-chat');
    expect(app.read(globalPlayerProvider).current, same(first));
    final calls = app.read(callStateProvider.notifier);
    await calls.startCall(peerNick: 'Лена', video: false);
    calls.setMinimized(true);
    await frame('shell-in-call');
    expect(app.read(shellActivityProvider).process, ShellProcess.call);
    expect(app.read(globalPlayerProvider).queue, hasLength(3));
    await calls.hangup();
    await _settle(t);
    expect(
      app.read(globalPlayerProvider).phase,
      isNot(MediaPlaybackPhase.playing),
    );
    await size(400, 600, scale: 2);
    await t.tap(key('shell.media.queue'));
    await frame('shell-queue-200');
    await t.tap(key('player.close'));
    await _settle(t);
    await player.stop();
  } finally {
    finish.complete();
    await transfer;
  }
  await size(1280, 720);
  final all = find.descendant(
    of: find.byType(CommunityRail),
    matching: find.text('Все'),
  );
  await t.tap(all);
  await _settle(t);
  final social = find.byWidgetPredicate(
    (w) => w is IconButton && w.tooltip == 'Ваше пространство',
  );
  await t.tap(social);
  await frame('social-home');
  expect(key('social.density').hitTestable(), findsOneWidget);
  expect(key('moments.strip'), findsOneWidget);
  await t.tap(key('social.center.bell'));
  await frame('social-center');
  await t.tap(key('social.center.close'));
  await _settle(t);
  await t.tap(key('social.more'));
  await _settle(t);
  await t.tap(find.text('Настройки ленты'));
  await frame('social-preferences');
  await t.tap(key('social.preferences.close'));
  await _settle(t);
  await t.tap(key('moments.create'));
  await _settle(t);
  await t.enterText(key('moments.text'), 'Сегодня работаю над новым проектом');
  await frame('moments-compose');
  await t.tap(key('moments.close'));
  await _settle(t);
  await t.tap(key('moments.author.0'));
  await _settle(t);
  if (key('moments.pause').evaluate().isEmpty) {
    await t.tap(key('moments.next'));
    await _settle(t);
  }
  expect(key('moments.pause'), findsOneWidget);
  await t.tap(key('moments.pause'));
  await frame('moments-view');
  await t.tap(key('moments.exit'));
  await _settle(t);
  expect(key('social.header'), findsOneWidget);
  await size(400, 600);
  await frame('social-phone');
  expect(find.text('GRChat'), findsNothing);
  expect(key('social.more').hitTestable(), findsOneWidget);
  expect(findActionHint('Открыть навигацию'), findsNothing);
  await size(400, 600, scale: 2);
  await frame('social-phone-200');
  await t.tap(key('social.more'));
  await frame('social-phone-menu');
  await t.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(t);
  await appearance.select(GrchatTheme.light);
  await size(1280, 720);
  await t.tap(key('social.density'));
  await frame('social-light', light: true);
  await size(320, 600, scale: 2);
  await frame('social-compact-320', light: true);
  await t.tap(key('social.center.bell'));
  await frame('social-center-320', light: true);
  await t.tap(key('social.center.close'));
  await _settle(t);
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import 'src/app/appearance.dart';
import 'src/app/isolated_startup.dart';
import 'src/app/providers.dart';
import 'src/app/theme.dart';
import 'src/auth/auth_screen.dart';
import 'src/chat/home_screen.dart';
import 'src/desktop/autostart.dart';
import 'src/desktop/desktop.dart';
import 'src/desktop/desktop_log.dart';
import 'src/desktop/tray_backend.dart';
import 'src/desktop/window.dart';
import 'src/desktop/shell/desktop_shell.dart';
import 'src/desktop/shell/native_caption.dart';
import 'src/update/update_service.dart';
import 'src/notify/notify.dart';
import 'src/call/call_state.dart';
import 'src/call/group_call.dart';
import 'src/media/media_capture.dart';
import 'src/media/media_playback.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (isDesktop) {
    try {
      await windowManager.ensureInitialized();
      if (Platform.isWindows && !isolatedStartupCheck) {
        try {
          const window = MethodChannel('grchat/window');
          await window.invokeMethod<bool>('restorePlacement');
        } on MissingPluginException {
          // Older Windows runners use their default placement.
        } on PlatformException {
          // Placement failure must not disable the tray or title.
        }
      }
      await windowManager.setPreventClose(!isolatedStartupCheck);
      await windowManager.setTitle('GRChat');
    } catch (_) {}
  }
  final caption = Platform.isWindows && !isolatedStartupCheck
      ? NativeCaption()
      : null;
  await caption?.start();
  final isolated = isolatedStartupConnection();
  final preferences = await loadAppearancePreferences();
  runApp(
    ProviderScope(
      overrides: [
        appearancePreferencesProvider.overrideWithValue(preferences),
        if (isolated != null)
          connectionProvider.overrideWith((ref) {
            ref.onDispose(isolated.dispose);
            return isolated;
          }),
      ],
      child: GrchatApp(
        enableDesktopIntegrations: !isolatedStartupCheck,
        caption: caption,
      ),
    ),
  );
  if (isolatedStartupCheck && Platform.isWindows) {
    await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
    await windowManager.setTitle('GRChat · isolated startup');
  }
}

class GrchatApp extends ConsumerStatefulWidget {
  const GrchatApp({
    super.key,
    this.enableDesktopIntegrations = true,
    this.caption,
  });

  final NativeCaption? caption;

  final bool enableDesktopIntegrations;

  @override
  ConsumerState<GrchatApp> createState() => _GrchatAppState();
}

class _GrchatAppState extends ConsumerState<GrchatApp>
    with WindowListener, WidgetsBindingObserver {
  TrayBackend? _tray;
  UpdatePoller? _updates;
  GlobalKey<NavigatorState>? _navigator;
  Object? _navigatorAccount;
  var _desktopReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (isDesktop && widget.enableDesktopIntegrations) {
      windowManager.addListener(this);
      _initDesktop();
      if (UpdateCenter.supportsInstall &&
          widget.caption != null &&
          !isolatedStartupCheck) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _updates = UpdatePoller(
            () => ref.read(updateCenterProvider.notifier).checkInBackground(),
          )..start();
        });
      }
    }
  }

  Future<void> _initDesktop() async {
    if (_desktopReady) return;
    _desktopReady = true;
    Autostart.setup();
    try {
      await ref.read(notifyBackendProvider).init();
    } catch (_) {}
    DesktopKit.notify = ref.read(notifyBackendProvider);
    if (!mounted) return;
    _tray = TrayBackend(
      onShow: () => focusWindow(),
      onToggleAutostart: () async {
        await Autostart.toggle();
        await _tray?.refreshMenu();
      },
      isAutostartOn: () => Autostart.isOn(),
      autostartSupported: Autostart.supported,
      onToggleNotifications: () async {
        final b = ref.read(notifyBackendProvider);
        await b.setEnabled(!await b.enabled());
        await _tray?.refreshMenu();
      },
      isNotificationsOn: () => ref.read(notifyBackendProvider).enabled(),
      onQuit: () {
        DesktopLog.write('app: quit requested');
        () async {
          _updates?.dispose();
          await ref.read(updateCenterProvider.notifier).shutdown();
          if (!mounted) return;
          await _releaseMessageMedia(discard: true);
          try {
            await ref
                .read(connectionProvider)
                .dispose()
                .timeout(const Duration(seconds: 2));
          } catch (_) {}
          try {
            await _tray?.disposeTray();
          } catch (_) {}
          // destroyWindow() is fire-and-forget by design (see window.dart).
          await destroyWindow();
          DesktopLog.write('app: quit exiting');
          exit(0);
        }();
      },
    );
    await _tray!.init();
    DesktopKit.tray = _tray;
    DesktopLog.write(
      'desktop: tray=${_tray!.status} notify=${DesktopKit.notify?.status}',
    );
  }

  @override
  void dispose() {
    _updates?.dispose();
    widget.caption?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (isDesktop && widget.enableDesktopIntegrations) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void didChangeMetrics() => Tooltip.dismissAllToolTips();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) Tooltip.dismissAllToolTips();
  }

  @override
  void onWindowBlur() => Tooltip.dismissAllToolTips();

  @override
  void onWindowClose() async {
    // Logged out (auth screen): real quit. Logged in: hide to tray.
    if (ref.read(sessionProvider) == null) {
      _updates?.dispose();
      await ref.read(updateCenterProvider.notifier).shutdown();
      if (!mounted) return;
      await _releaseMessageMedia(discard: true);
      await destroyWindow();
    } else {
      await _releaseMessageMedia(discard: false);
      await hideWindow();
    }
  }

  Future<void> _releaseMessageMedia({required bool discard}) async {
    final playback = ref.read(mediaPlaybackProvider.notifier);
    final capture = ref.read(mediaCaptureProvider.notifier);
    if (discard) {
      // The Windows player keeps the preview file open until it is disposed.
      try {
        await playback.stop();
      } finally {
        await capture.cancel();
      }
      return;
    }
    await Future.wait([playback.stop(), capture.finishWhenLeaving()]);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionProvider.select((session) => session?.userId), (
      before,
      after,
    ) {
      if (before != null && before != after) {
        unawaited(_releaseMessageMedia(discard: true));
      }
    });
    ref.listen(callStateProvider.select((call) => call != null), (
      before,
      active,
    ) {
      if (active && before != true) {
        unawaited(ref.read(mediaPlaybackProvider.notifier).pause());
      }
    });
    ref.listen(groupCallProvider.select((call) => call != null), (
      before,
      active,
    ) {
      if (active && before != true) {
        unawaited(ref.read(mediaPlaybackProvider.notifier).pause());
      }
    });
    final (preset, active) = ref.watch(
      customAppearanceProvider.select(
        (library) => (library.preset, library.active),
      ),
    );
    final account = ref.watch(
      sessionProvider.select((session) => session?.userId),
    );
    final caption = widget.caption;
    if (caption != null &&
        (_navigator == null || account != _navigatorAccount)) {
      // A new account must never inherit the previous route or overlay stack.
      _navigatorAccount = account;
      _navigator = GlobalKey<NavigatorState>();
    }
    final navigator = caption == null ? null : _navigator;
    return MaterialApp(
      key: ValueKey(account),
      navigatorKey: navigator,
      title: 'grchat',
      debugShowCheckedModeBanner: false,
      theme: grchatLight,
      darkTheme: active == null ? preset.darkTheme : buildCustomTheme(active),
      themeMode: active == null ? preset.mode : ThemeMode.dark,
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => Listener(
        onPointerSignal: (_) => Tooltip.dismissAllToolTips(),
        child: caption == null || navigator == null || child == null
            ? child
            : DesktopShell(
                caption: caption,
                navigator: navigator,
                child: child,
              ),
      ),
      home: const _Root(),
    );
  }
}

class _Root extends ConsumerWidget {
  const _Root();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    if (session == null) return const AuthScreen();
    return const HomeScreen();
  }
}

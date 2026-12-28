import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

import 'window.dart';

/// Flutter can report a null lifecycle on a focused first Windows frame.
/// Trust that window only after all three native observations agree.
class MotionWindow extends StatefulWidget {
  const MotionWindow({super.key, required this.child});
  final Widget child;

  static bool active(BuildContext context) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return false;
    }
    final signal = context.getInheritedWidgetOfExactType<_WindowSignal>();
    return signal?.active.value ?? lifecycle == AppLifecycleState.resumed;
  }

  @override
  State<MotionWindow> createState() => _MotionWindowState();
}

class _WindowSignal extends InheritedWidget {
  const _WindowSignal(this.active, {required super.child});
  final ValueListenable<bool> active;

  @override
  bool updateShouldNotify(_WindowSignal oldWidget) =>
      oldWidget.active != active;
}

class _MotionWindowState extends State<MotionWindow>
    with WidgetsBindingObserver, WindowListener {
  final _active = ValueNotifier(false);
  int _revision = 0;
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    if (!isDesktop) return;
    WidgetsBinding.instance.addObserver(this);
    windowManager.addListener(this);
    final revision = _revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && revision == _revision) _check(retry: true);
    });
  }

  void _inactive() {
    _revision++;
    _retry?.cancel();
    _active.value = false;
  }

  Future<void> _check({bool retry = false}) async {
    _retry?.cancel();
    final revision = ++_revision;
    var active = false;
    try {
      active =
          await windowManager.isVisible() &&
          !await windowManager.isMinimized() &&
          await windowManager.isFocused();
    } on PlatformException {
      // Unknown visibility must not authorize a capture.
    } on MissingPluginException {
      // Some embedders don't have this plugin.
    }
    if (!mounted || revision != _revision) return;
    _active.value = active;
    if (retry && !active) {
      // First presentation may follow the first rasterized frame.
      _retry = Timer(const Duration(milliseconds: 180), _check);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check(retry: true);
    } else {
      _inactive();
    }
  }

  @override
  void onWindowBlur() => _inactive();
  @override
  void onWindowMinimize() => _inactive();
  @override
  void onWindowClose() => _inactive();
  @override
  void onWindowFocus() => _check(retry: true);
  @override
  void onWindowRestore() => _check(retry: true);

  @override
  void dispose() {
    _revision++;
    _retry?.cancel();
    if (isDesktop) {
      windowManager.removeListener(this);
      WidgetsBinding.instance.removeObserver(this);
    }
    _active.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      isDesktop ? _WindowSignal(_active, child: widget.child) : widget.child;
}

/// Cancel synchronously even if the hidden window will paint no more frames.
mixin MotionActivity<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  ValueListenable<bool>? _window;
  void cancelMotion();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context
        .dependOnInheritedWidgetOfExactType<_WindowSignal>()
        ?.active;
    if (next == _window) return;
    _window?.removeListener(_changed);
    _window = next;
    next?.addListener(_changed);
    if (!MotionWindow.active(context)) cancelMotion();
  }

  void _changed() {
    if (_window?.value == false) cancelMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) cancelMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _window?.removeListener(_changed);
    super.dispose();
  }
}

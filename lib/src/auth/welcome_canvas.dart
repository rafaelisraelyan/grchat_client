import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../app/theme.dart';
import '../desktop/window.dart' show isDesktop;
import '../widgets/avatar.dart';

part 'welcome_composition.dart';

/// The left-hand auth panel presents a silent, synthetic loop. All animation
/// stays inside this repaint boundary, away from the sign-in form.
class WelcomeCanvas extends StatefulWidget {
  const WelcomeCanvas({super.key});

  static const canvasKey = ValueKey('welcome-canvas');
  static const conversationKey = ValueKey('welcome-conversation');
  static const typingKey = ValueKey('welcome-typing');
  static const voiceKey = ValueKey('welcome-voice');
  static const callKey = ValueKey('welcome-call');
  static const videoKey = ValueKey('welcome-video');
  static const roomKey = ValueKey('welcome-room');
  static const reactionKey = ValueKey('welcome-reaction');
  static const replyKey = ValueKey('welcome-reply');
  static const postKey = ValueKey('welcome-post');
  static const cycleDuration = Duration(seconds: 24);

  @override
  State<WelcomeCanvas> createState() => _WelcomeCanvasState();
}

class _WelcomeCanvasState extends State<WelcomeCanvas>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        WindowListener {
  static const _restingFrame = .205;
  late final AnimationController _timeline;
  AppLifecycleState? _lifecycle;
  bool _windowFocused = true;
  bool _desktopStateKnown = false;
  int _desktopStateRevision = 0;
  bool _minimized = false;
  bool _reduceMotion = false;
  bool _tickerEnabled = true;

  @override
  void initState() {
    super.initState();
    _timeline = AnimationController(
      vsync: this,
      duration: WelcomeCanvas.cycleDuration,
      value: _restingFrame,
    );
    final binding = WidgetsBinding.instance;
    _lifecycle = binding.lifecycleState;
    binding.addObserver(this);
    if (isDesktop) {
      windowManager.addListener(this);
      if (_lifecycle == null) unawaited(_readInitialWindowState());
    }
  }

  Future<void> _readInitialWindowState() async {
    final revision = _desktopStateRevision;
    try {
      final focused = await windowManager.isFocused();
      final minimized = await windowManager.isMinimized();
      if (!mounted || revision != _desktopStateRevision) return;
      _desktopStateKnown = true;
      _windowFocused = focused;
      _minimized = minimized;
      _updateClock();
    } on Exception {
      // The window events or Flutter lifecycle can still activate the clock.
    }
  }

  void _recordDesktopEvent() {
    _desktopStateRevision++;
    _desktopStateKnown = true;
    _updateClock();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _updateClock();
  }

  void _updateClock() {
    if (_reduceMotion) {
      _timeline.stop();
      _timeline.value = _restingFrame;
      return;
    }
    // Desktop embedders can open a focused first window before publishing a
    // Flutter lifecycle state. Use its confirmed native state until then.
    final active =
        (_lifecycle == AppLifecycleState.resumed ||
            (_lifecycle == null && _desktopStateKnown)) &&
        _windowFocused &&
        !_minimized &&
        _tickerEnabled;
    if (active && !_timeline.isAnimating) {
      _timeline.repeat();
    } else if (!active && _timeline.isAnimating) {
      _timeline.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    _updateClock();
  }

  @override
  void onWindowBlur() {
    _windowFocused = false;
    _recordDesktopEvent();
  }

  @override
  void onWindowFocus() {
    _windowFocused = true;
    _recordDesktopEvent();
  }

  @override
  void onWindowMinimize() {
    _minimized = true;
    _recordDesktopEvent();
  }

  @override
  void onWindowRestore() {
    _minimized = false;
    _recordDesktopEvent();
  }

  @override
  void dispose() {
    if (isDesktop) windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
    _timeline.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    key: WelcomeCanvas.canvasKey,
    child: IgnorePointer(
      child: ExcludeSemantics(child: _LivingWelcome(_timeline)),
    ),
  );
}

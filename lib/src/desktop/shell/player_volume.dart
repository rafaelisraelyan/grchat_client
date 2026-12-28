import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../media/player/global_player.dart';
import '../../widgets/atlas_motion.dart';

/// Anchored to the mini-player, in the shell's overlay. The overlay moves
/// with its target, never changes the native drag region or the title width.
class PlayerVolume extends ConsumerStatefulWidget {
  const PlayerVolume({super.key});
  @override
  ConsumerState<PlayerVolume> createState() => _PlayerVolumeState();
}

class _PlayerVolumeState extends ConsumerState<PlayerVolume>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _link = LayerLink();
  final _portal = OverlayPortalController();
  final _button = FocusNode(debugLabel: 'Mini player volume');
  final _slider = FocusNode(debugLabel: 'Music volume');
  late final _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 190),
    reverseDuration: const Duration(milliseconds: 160),
  )..addStatusListener(_finish);
  late final _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
  );
  Timer? _timer;
  bool _off = false;
  bool _held = false;
  bool _inside = false;
  bool _touch = false;
  bool _returning = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _off = AtlasMotion.disabled(context);
    if (_off && _slide.isAnimating) {
      final target = _slide.status == AnimationStatus.reverse ? 0.0 : 1.0;
      _slide.value = target;
      _fade.value = target;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _close();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _button.dispose();
    _slider.dispose();
    _slide.dispose();
    _fade.dispose();
    super.dispose();
  }

  void _finish(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _slide.isDismissed && _portal.isShowing) _portal.hide();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _open() {
    _timer?.cancel();
    if (!_portal.isShowing) _portal.show();
    if (_off) {
      _slide.value = 1;
      _fade.value = 1;
    } else {
      _slide.forward();
      _fade.forward();
    }
  }

  void _close() {
    _timer?.cancel();
    _held = false;
    _inside = false;
    if (!_portal.isShowing) return;
    if (_off) {
      _slide.value = 0;
      _fade.value = 0;
      _portal.hide();
    } else {
      _slide.reverse();
      _fade.reverse();
      if (_slide.isDismissed) _portal.hide();
    }
  }

  void _leave() {
    _inside = false;
    _timer?.cancel();
    if (_held) return;
    _timer = Timer(const Duration(milliseconds: 120), () {
      if (mounted && !_inside && !_held) _close();
    });
  }

  void _focus(bool focused) {
    if (focused) {
      if (!_returning &&
          FocusManager.instance.highlightMode ==
              FocusHighlightMode.traditional) {
        _open();
      }
      _returning = false;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !_button.hasFocus &&
            !_slider.hasFocus &&
            !_inside &&
            !_held) {
          _close();
        }
      });
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && _portal.isShowing) {
      if (_slider.hasFocus) {
        _returning = true;
        _button.requestFocus();
      }
      _close();
      return KeyEventResult.handled;
    }
    final direction =
        key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowRight
        ? 1
        : key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowLeft
        ? -1
        : 0;
    if (direction == 0) return KeyEventResult.ignored;
    _open();
    final value = ref.read(globalPlayerProvider).volume;
    unawaited(
      ref
          .read(globalPlayerProvider.notifier)
          .setVolume(value + direction * .05),
    );
    return KeyEventResult.handled;
  }

  Widget _region(Widget child) => MouseRegion(
    onEnter: (_) {
      _inside = true;
      _open();
    },
    onExit: (_) => _leave(),
    child: TapRegion(
      groupId: _link,
      onTapOutside: (_) => _close(),
      child: Focus(
        skipTraversal: true,
        canRequestFocus: false,
        onFocusChange: _focus,
        onKeyEvent: _key,
        child: child,
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final volume = ref.watch(globalPlayerProvider.select((p) => p.volume));
    final player = ref.read(globalPlayerProvider.notifier);
    final colors = GrchatColors.of(context);
    final label = volume == 0 ? 'Включить звук' : 'Выключить звук';
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) {
        final available = MediaQuery.sizeOf(context).height;
        final height = math.min(166.0, math.max(76.0, available - 78));
        return Align(
          alignment: Alignment.topLeft,
          child: CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomCenter,
            followerAnchor: Alignment.topCenter,
            offset: const Offset(0, -3),
            child: _region(
              SizedBox(
                width: 48,
                height: height + 16,
                child: Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: FadeTransition(
                    opacity: _fade.drive(CurveTween(curve: AtlasMotion.ease)),
                    child: AnimatedBuilder(
                      animation: _slide,
                      builder: (context, item) {
                        final t = AtlasMotion.out.transform(_slide.value);
                        return Transform.translate(
                          offset: Offset(0, -6 * (1 - t)),
                          child: Transform.scale(
                            scale: .96 + .04 * t,
                            alignment: Alignment.topCenter,
                            child: item,
                          ),
                        );
                      },
                      child: Material(
                        key: const ValueKey('shell.volume.popup'),
                        color: colors.surfaceElevated,
                        elevation: 6,
                        shape: RoundedRectangleBorder(
                          side: BorderSide(color: colors.borderSubtle),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Column(
                          children: [
                            SizedBox(
                              height: 32,
                              width: 39,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '${(volume * 100).round()}%',
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: RotatedBox(
                                quarterTurns: 3,
                                child: Semantics(
                                  label: 'Громкость плеера',
                                  child: Listener(
                                    onPointerDown: (_) {
                                      _held = true;
                                      _timer?.cancel();
                                    },
                                    onPointerUp: (_) {
                                      _held = false;
                                      if (!_inside && !_touch) _leave();
                                    },
                                    onPointerCancel: (_) {
                                      _held = false;
                                      _leave();
                                    },
                                    child: Slider(
                                      key: const ValueKey(
                                        'shell.volume.slider',
                                      ),
                                      focusNode: _slider,
                                      value: volume,
                                      activeColor: colors.accent,
                                      onChanged: player.setVolume,
                                      semanticFormatterCallback: (v) =>
                                          '${(v * 100).round()}%',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: CompositedTransformTarget(
        link: _link,
        child: _region(
          SizedBox.square(
            dimension: 36,
            child: Listener(
              onPointerDown: (event) =>
                  _touch = event.kind == PointerDeviceKind.touch,
              child: IconButton(
                key: const ValueKey('shell.media.volume'),
                focusNode: _button,
                iconSize: 18,
                padding: EdgeInsets.zero,
                tooltip: '$label · ${(volume * 100).round()}%',
                color: colors.textSecondary,
                onPressed: () {
                  if (_touch) {
                    _touch = false;
                    _open();
                  } else {
                    unawaited(player.toggleMute());
                  }
                },
                icon: Icon(
                  volume == 0
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_outlined,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

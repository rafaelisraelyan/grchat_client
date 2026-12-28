import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

/// GRChat Web 34. WAAPI keyframe stops refer to eased progress. CSS
/// keyframes and reactions instead ease each segment separately.
abstract final class AtlasMotion {
  static const out = Cubic(.20, .80, .20, 1);
  static const touch = Cubic(.22, 1.35, .40, 1);
  static const ease = Cubic(.25, .10, .25, 1);
  static const easeOut = Cubic(0, 0, .58, 1);
  static const easeInOut = Cubic(.42, 0, .58, 1);
  static const closeGap = Cubic(.37, 0, .20, 1);

  static bool disabled(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      !TickerMode.valuesOf(context).enabled;

  /// Keep the native Material menu route's focus, semantics and positioning.
  static AnimationStyle menu(BuildContext context) => disabled(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(
          duration: Duration(milliseconds: 145),
          curve: out,
          reverseCurve: Curves.easeIn,
        );

  static Duration duration(BuildContext context, int milliseconds) =>
      disabled(context) ? Duration.zero : Duration(milliseconds: milliseconds);

  static double mix(double a, double b, double t) => a + (b - a) * t;
  static double sample(
    double t,
    List<(double, double)> stops, {
    Curve curve = Curves.linear,
  }) {
    if (t <= stops.first.$1) return stops.first.$2;
    for (int i = 1; i < stops.length; i++) {
      final (end, y) = stops[i];
      if (t <= end) {
        final (start, x) = stops[i - 1];
        return mix(x, y, curve.transform((t - start) / (end - start)));
      }
    }
    return stops.last.$2;
  }
}

/// Animates the existing element in place. There is deliberately no outgoing
/// copy of the previous chat, texture, controller or focusable subtree.
class AtlasEnter extends StatefulWidget {
  const AtlasEnter({
    super.key,
    required this.child,
    this.trigger,
    this.onMount = true,
    this.enabled = true,
    this.ms = 185,
    this.offset = Offset.zero,
    this.alpha = .42,
    this.scale = 1,
    this.scaleY,
    this.peak,
    this.peakAt = .55,
    this.angle = 0,
    this.alignment = Alignment.center,
    this.curve = AtlasMotion.out,
    this.boundary = false,
    this.skipDuringPanel = false,
    this.delay = 0,
  });
  final Widget child;
  final Object? trigger;
  final bool onMount, enabled, boundary, skipDuringPanel;
  final int ms, delay;
  final Offset offset;
  final double alpha, scale, peakAt, angle;
  final double? scaleY, peak;
  final Alignment alignment;
  final Curve curve;

  @override
  State<AtlasEnter> createState() => _AtlasEnterState();
}

class _PanelMotion extends InheritedWidget {
  const _PanelMotion(this.progress, {required super.child});
  final Animation<double> progress;
  @override
  bool updateShouldNotify(_PanelMotion oldWidget) =>
      oldWidget.progress != progress;
}

class _AtlasEnterState extends State<AtlasEnter>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(vsync: this, value: 1);
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AtlasMotion.disabled(context) || !_ready && widget.onMount) _start();
    _ready = true;
  }

  @override
  void didUpdateWidget(AtlasEnter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger != oldWidget.trigger ||
        !widget.enabled && !_animation.isCompleted) {
      _start();
    }
  }

  void _start() {
    final parent = widget.skipDuringPanel
        ? context.getInheritedWidgetOfExactType<_PanelMotion>()
        : null;
    // A real navigation event can unmute TickerMode and update the
    // trigger in one build. didUpdateWidget runs before the dependency
    // callback, so the previous frame's disabled flag is stale here.
    if (AtlasMotion.disabled(context) ||
        !widget.enabled ||
        parent != null && !parent.progress.isCompleted) {
      if (!_animation.isCompleted) _animation.value = 1;
      return;
    }
    _animation.duration = Duration(milliseconds: widget.ms + widget.delay);
    _animation.forward(from: 0);
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = AnimatedBuilder(
      animation: _animation,
      child: widget.child,
      builder: (context, child) {
        final clock = _animation.value;
        final t = clock == 1
            ? 1.0
            : widget.curve.transform(
                ((clock * (widget.ms + widget.delay) - widget.delay) /
                        widget.ms)
                    .clamp(0, 1),
              );
        final scale = widget.peak == null
            ? AtlasMotion.mix(widget.scale, 1, t)
            : t < widget.peakAt
            ? AtlasMotion.mix(widget.scale, widget.peak!, t / widget.peakAt)
            : AtlasMotion.mix(
                widget.peak!,
                1,
                (t - widget.peakAt) / (1 - widget.peakAt),
              );
        final matrix = Matrix4.identity();
        if (t != 1) {
          matrix.translateByDouble(
            widget.offset.dx * (1 - t),
            widget.offset.dy * (1 - t),
            0,
            1,
          );
          if (widget.angle != 0) {
            matrix.rotateZ(widget.angle * (1 - t) * math.pi / 180);
          }
          final sy = widget.scaleY == null
              ? scale
              : AtlasMotion.mix(widget.scaleY!, 1, t);
          matrix.scaleByDouble(scale, sy, 1, 1);
        }
        return Opacity(
          opacity: AtlasMotion.mix(widget.alpha, 1, t).clamp(0, 1),
          alwaysIncludeSemantics: true,
          child: Transform(
            transform: matrix,
            alignment: widget.alignment,
            transformHitTests: false,
            child: child,
          ),
        );
      },
    );
    return widget.boundary ? _PanelMotion(_animation, child: child) : child;
  }
}

/// Put the region around the actual tap target and move only marked parts.
/// Listening to raw pointer state leaves InkWell, drag and scroll in charge.
class AtlasInteraction extends StatefulWidget {
  const AtlasInteraction({super.key, required this.child});
  final Widget child;
  @override
  State<AtlasInteraction> createState() => _AtlasInteractionState();
}

class _Interaction extends InheritedWidget {
  const _Interaction(this.hover, this.down, {required super.child});
  final bool hover, down;
  @override
  bool updateShouldNotify(_Interaction oldWidget) =>
      oldWidget.hover != hover || oldWidget.down != down;
}

class _AtlasInteractionState extends State<AtlasInteraction> {
  bool _hover = false;
  int? _pressed;
  Offset? _origin;
  void _end(int pointer) {
    if (pointer == _pressed) {
      setState(() {
        _pressed = null;
        _origin = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final off = AtlasMotion.disabled(context);
    return MouseRegion(
      hitTestBehavior: HitTestBehavior.deferToChild,
      onEnter: (e) {
        if (!_hover && e.kind == PointerDeviceKind.mouse) {
          setState(() => _hover = true);
        }
      },
      onExit: (e) {
        if (_hover || _pressed != null) {
          setState(() {
            _hover = false;
            _pressed = null;
            _origin = null;
          });
        }
      },
      child: Listener(
        behavior: HitTestBehavior.deferToChild,
        onPointerDown: (e) {
          if (e.buttons == 1 && _pressed == null) {
            setState(() {
              _pressed = e.pointer;
              _origin = e.position;
            });
          }
        },
        onPointerMove: (e) {
          if (e.pointer == _pressed &&
              (e.position - _origin!).distanceSquared > 144) {
            _end(e.pointer);
          }
        },
        onPointerCancel: (e) => _end(e.pointer),
        onPointerUp: (e) => _end(e.pointer),
        child: _Interaction(
          !off && _hover,
          !off && _pressed != null,
          child: widget.child,
        ),
      ),
    );
  }
}

class AtlasPart extends StatelessWidget {
  const AtlasPart({
    super.key,
    required this.child,
    this.scale = 1,
    this.offset = Offset.zero,
    this.angle = 0,
    this.press = 1,
    this.ms = 220,
    this.alignment = Alignment.center,
    this.curve = AtlasMotion.out,
  });
  final Widget child;
  final double scale, angle, press;
  final int ms;
  final Offset offset;
  final Alignment alignment;
  final Curve curve;
  @override
  Widget build(BuildContext context) {
    final state = context.dependOnInheritedWidgetOfExactType<_Interaction>();
    final pressed = state?.down == true;
    final hover = state?.hover == true;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: hover ? 1.0 : 0.0),
      duration: AtlasMotion.duration(context, ms),
      curve: curve,
      builder: (context, t, child) {
        final matrix = Matrix4.identity();
        if (t != 0) {
          matrix.translateByDouble(offset.dx * t, offset.dy * t, 0, 1);
          if (angle != 0) matrix.rotateZ(angle * t * math.pi / 180);
          final s = AtlasMotion.mix(1, scale, t);
          matrix.scaleByDouble(s, s, 1, 1);
        }
        return Transform(
          alignment: alignment,
          transformHitTests: false,
          transform: matrix,
          child: child,
        );
      },
      child: press == 1
          ? child
          : AnimatedScale(
              scale: pressed ? press : 1,
              curve: pressed ? AtlasMotion.ease : AtlasMotion.touch,
              duration: AtlasMotion.duration(context, pressed ? 75 : 145),
              child: child,
            ),
    );
  }
}

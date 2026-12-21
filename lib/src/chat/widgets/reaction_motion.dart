import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../desktop/motion_window.dart';
import '../../widgets/atlas_motion.dart';
import '../post_repository.dart';

typedef _Target = (String, PostReaction);

/// An effect belongs to a single visible feed. Start captures the old chip for
/// removal. The returned callback is only run after the server's update.
class ReactionStage extends StatefulWidget {
  const ReactionStage({super.key, required this.scope, required this.child});
  final Object scope;
  final Widget child;

  static VoidCallback? prepare(
    BuildContext context,
    String id,
    PostReaction choice, {
    required bool remove,
  }) {
    final state = context.findAncestorStateOfType<_ReactionStageState>();
    if (state == null || state._disabled || !MotionWindow.active(context)) {
      return null;
    }
    final token = ++state._ticket;
    final target = (id, choice);
    final before = state._center(target);
    return () {
      if (!state.mounted || token != state._ticket) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!state.mounted ||
            !context.mounted ||
            token != state._ticket ||
            state._disabled) {
          return;
        }
        final center = remove ? before : state._center(target);
        if (center == null) return;
        state._play(target, center, remove);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    };
  }

  @override
  State<ReactionStage> createState() => _ReactionStageState();
}

class _ReactionStageState extends State<ReactionStage>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        MotionActivity {
  final _labels = <_Target, _ReactionLabelState>{};
  late final _clock = AnimationController(vsync: this, value: 1)
    ..addStatusListener(_status);
  int _ticket = 0;
  bool _disabled = true;
  double _distance = 0;
  Size? _size;
  _Burst? _burst;

  void _status(AnimationStatus status) {
    if (status == AnimationStatus.completed) _finish();
  }

  void _finish() {
    final old = _burst;
    _burst = null;
    old?.glyph?.dispose();
  }

  void _cancel() {
    _ticket++;
    _distance = 0;
    if (_burst == null) return;
    _finish();
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _burst == null) _clock.value = 1;
      });
    } else {
      _clock.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disabled = AtlasMotion.disabled(context);
    if (_disabled) _cancel();
  }

  @override
  void didUpdateWidget(ReactionStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope) _cancel();
  }

  @override
  void cancelMotion() => _cancel();

  @override
  void dispose() {
    _finish();
    _clock.dispose();
    super.dispose();
  }

  Offset? _center(_Target key) {
    final label = _labels[key];
    if (label == null || !label.mounted) return null;
    final box = label.context.findRenderObject();
    final root = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        root is! RenderBox ||
        !root.hasSize) {
      return null;
    }
    final center = box.localToGlobal(
      Offset(
        math.min(box.size.height / 2, box.size.width / 2),
        box.size.height / 2,
      ),
      ancestor: root,
    );
    return root.size.contains(center) ? center : null;
  }

  void _play(_Target key, Offset center, bool remove) {
    _finish();
    final burst = _Burst(key, center, remove, _size!.width <= 600);
    _burst = burst;
    _distance = 0;
    _clock.duration = Duration(milliseconds: remove ? 220 : 850);
    _clock.forward(from: 0);
    _labels[key]?._animate(burst, this);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (_size != box.biggest) {
        _size = box.biggest;
        _cancel();
      }
      return NotificationListener<ScrollUpdateNotification>(
        onNotification: (note) {
          _distance += (note.scrollDelta ?? 0).abs();
          if (_distance > 1) _cancel();
          return false;
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(foregroundPainter: _ReactionPainter(this)),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// The label is measured only on a real interaction. Keep the one accessible
/// text of the Material chip while animating its two parts independently.
class ReactionLabel extends StatefulWidget {
  const ReactionLabel({
    super.key,
    required this.id,
    required this.choice,
    required this.count,
  });
  final String id;
  final PostReaction choice;
  final int count;
  _Target get _target => (id, choice);
  @override
  State<ReactionLabel> createState() => _ReactionLabelState();
}

class _ReactionLabelState extends State<ReactionLabel> {
  _ReactionStageState? _host;
  _Burst? _active;
  void _unlink(_Target key) {
    if (_host?._labels[key] == this) _host?._labels.remove(key);
    _active = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _unlink(widget._target);
    _host = context.findAncestorStateOfType<_ReactionStageState>();
    _host?._labels[widget._target] = this;
  }

  @override
  void didUpdateWidget(ReactionLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._target != oldWidget._target) {
      _unlink(oldWidget._target);
      _host?._labels[widget._target] = this;
    }
  }

  @override
  void dispose() {
    _unlink(widget._target);
    super.dispose();
  }

  void _animate(_Burst burst, _ReactionStageState host) {
    if (mounted && host == _host) setState(() => _active = burst);
  }

  @override
  Widget build(BuildContext context) {
    final symbol = widget.choice.emoji;
    final count = widget.count;
    final label = Text('$symbol $count');
    final burst = _active;
    final host = _host;
    if (burst == null || host == null || host._burst != burst) return label;
    return AnimatedBuilder(
      animation: host._clock,
      builder: (context, _) {
        if (host._burst != burst) return label;
        final p = host._clock.value;
        final opacity = burst.remove
            ? 1.0
            : AtlasMotion.sample(p, const [
                (0, 1),
                (.14, .22),
                (.80, .22),
                (.94, 1),
              ]);
        final scale = burst.remove
            ? AtlasMotion.sample(p, const [(0, .75), (.72, 1.10), (1, 1)])
            : AtlasMotion.sample(p, const [
                (0, 1),
                (.14, .68),
                (.80, .68),
                (.94, 1.26),
                (1, 1),
              ]);
        final q = burst.remove ? p : (p * 850 / 220).clamp(0.0, 1.0);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Opacity(opacity: 0, alwaysIncludeSemantics: true, child: label),
            Positioned.fill(
              child: ExcludeSemantics(
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Transform.scale(
                        scale: scale,
                        child: Opacity(opacity: opacity, child: Text(symbol)),
                      ),
                      Transform.scale(
                        scale: AtlasMotion.sample(q, const [
                          (0, .78),
                          (.6, 1.16),
                          (1, 1),
                        ]),
                        child: Opacity(
                          opacity: .5 + .5 * q,
                          child: Text(' $count'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Burst {
  _Burst(this.key, this.source, this.remove, this.narrow) {
    if (!remove &&
        (key.$2 == PostReaction.fire || key.$2 == PostReaction.love)) {
      return;
    }
    glyph = TextPainter(
      text: TextSpan(
        text: key.$2.emoji,
        style: TextStyle(fontSize: side, height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
  }
  final _Target key;
  final Offset source;
  final bool remove, narrow;
  double get side => narrow ? 51 : 58;
  TextPainter? glyph;
  Color get color => switch (key.$2) {
    PostReaction.love => const Color(0xffff4976),
    PostReaction.fire => const Color(0xffff8737),
    PostReaction.celebrate => const Color(0xff9a78ff),
    PostReaction.eyes => const Color(0xff63cfed),
    _ => const Color(0xffffc651),
  };
}

class _ReactionPainter extends CustomPainter {
  _ReactionPainter(this.host) : super(repaint: host._clock);
  final _ReactionStageState host;
  @override
  bool shouldRepaint(_ReactionPainter oldDelegate) => host != oldDelegate.host;
  @override
  void paint(Canvas canvas, Size size) {
    final effect = host._burst;
    if (effect == null || size.isEmpty) return;
    final p = host._clock.value;
    final source = effect.source;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (effect.remove) {
      final q = AtlasMotion.out.transform((p * 220 / 215).clamp(0, 1));
      _icon(
        canvas,
        effect,
        source - Offset(0, 13 * q),
        -17 * q,
        16 * (1 - .88 * q),
        16 * (1 - .88 * q),
        1 - q,
        p,
      );
      canvas.restore();
      return;
    }
    final padX = math.min(64.0, size.width / 2);
    final padY = math.min(51.0, size.height / 2);
    final lift = effect.narrow ? 54.0 : 63.0;
    final target = Offset(
      source.dx.clamp(padX, size.width - padX),
      (source.dy + (source.dy - lift < padY ? lift : -lift)).clamp(
        padY,
        size.height - padY,
      ),
    );
    final poses = switch (effect.key.$2) {
      PostReaction.love => const <(double, double, double, double)>[
        (.24, -7, 1.1, 1.1),
        (.37, 0, .92, .92),
        (.5, 4, 1.15, 1.15),
        (.66, 0, .98, .98),
      ],
      PostReaction.fire => const <(double, double, double, double)>[
        (.21, -6, .93, 1.15),
        (.34, 6, 1.04, .94),
        (.49, -4, .95, 1.12),
        (.66, 3, 1, 1),
      ],
      PostReaction.like => const <(double, double, double, double)>[
        (.19, -24, .9, .9),
        (.32, 12, 1.14, 1.14),
        (.46, -10, 1, 1),
        (.59, 6, 1.08, 1.08),
        (.69, 0, 1, 1),
      ],
      _ => const <(double, double, double, double)>[
        (.22, -12, 1.1, 1.1),
        (.4, 9, .97, .99),
        (.56, -6, 1.08, 1.08),
        (.69, 0, 1, 1),
      ],
    };
    final start = poses.first.$1;
    final span = p < start
        ? const Cubic(.15, .7, .25, 1).transform(p / start)
        : p <= .73
        ? 1.0
        : 1 -
              const Cubic(
                .58,
                0,
                .80,
                .42,
              ).transform(((p - .73) / .27).clamp(0, 1));
    final center = Offset.lerp(source, target, span)!;
    double part(
      double startValue,
      double endValue,
      double Function((double, double, double, double)) field,
    ) {
      return AtlasMotion.sample(
        p,
        [
          (0, startValue),
          for (final pose in poses) (pose.$1, field(pose)),
          (.73, endValue),
          (1, startValue),
        ],
        curve: p < start
            ? const Cubic(.15, .7, .25, 1)
            : p > .73
            ? const Cubic(.58, 0, .8, .42)
            : AtlasMotion.easeInOut,
      );
    }

    final side = effect.side;
    _sparkles(canvas, effect, target, p * 850);
    _icon(
      canvas,
      effect,
      center,
      part(0, 0, (v) => v.$2),
      side * part(16 / side, 1, (v) => v.$3),
      side * part(16 / side, 1, (v) => v.$4),
      1,
      p,
    );
    canvas.restore();
  }

  void _sparkles(Canvas canvas, _Burst effect, Offset center, double ms) {
    final q = ((ms - 60) / 530).clamp(0.0, 1.0);
    final tint = effect.color;
    final radius =
        44 * AtlasMotion.sample(q, const [(0, .35), (.44, 1), (1, 1.2)]);
    final glow = AtlasMotion.sample(q, const [(0, 0), (.44, .34), (1, 0)]);
    if (glow > 0) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              tint.withValues(alpha: glow),
              tint.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }
    final count = switch (effect.key.$2) {
      PostReaction.fire => 16,
      PostReaction.celebrate => 18,
      _ => 11,
    };
    final brush = Paint();
    for (int i = 0; i < count; i++) {
      final t = (ms - 100 - (i * 53 % 186)) / (370 + (i * 91 % 136));
      if (t <= 0 || t >= 1) continue;
      final a = i * 2.39996;
      final r = 20 + 30 * AtlasMotion.easeOut.transform(t);
      final pt = effect.key.$2 == PostReaction.fire
          ? center +
                Offset(math.cos(a) * (12 + t * 21), 9 - 49 * t - (i % 4) * 4)
          : center + Offset(math.cos(a), math.sin(a)) * r;
      final b = math.sin(t * math.pi);
      brush.color =
          (i.isEven
                  ? tint
                  : i % 3 == 0
                  ? const Color(0xffffdf7c)
                  : const Color(0xff77e4d7))
              .withValues(alpha: b);
      canvas.save();
      canvas.translate(pt.dx, pt.dy);
      canvas.rotate(a + t * 3);
      if (effect.key.$2 == PostReaction.celebrate) {
        canvas.drawRect(
          Rect.fromCenter(center: Offset.zero, width: 3 * b, height: 8 * b),
          brush,
        );
      } else if (effect.key.$2 == PostReaction.love && i.isEven) {
        canvas.scale(7 * b);
        canvas.drawPath(_heart, brush);
      } else if (i % 3 == 0) {
        canvas.scale(b);
        canvas.drawPath(
          Path()
            ..moveTo(0, -5)
            ..lineTo(1, -1)
            ..lineTo(4, 0)
            ..lineTo(1, 1)
            ..lineTo(0, 5)
            ..lineTo(-1, 1)
            ..lineTo(-4, 0)
            ..lineTo(-1, -1)
            ..close(),
          brush,
        );
      } else {
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset.zero,
            width: 3 * b,
            height: (effect.key.$2 == PostReaction.like ? 10 : 5) * b,
          ),
          brush,
        );
      }
      canvas.restore();
    }
  }

  static final _heart = Path()
    ..moveTo(0, .43)
    ..cubicTo(-.09, .34, -.48, .13, -.48, -.14)
    ..cubicTo(-.48, -.43, -.17, -.55, 0, -.30)
    ..cubicTo(.17, -.55, .48, -.43, .48, -.14)
    ..cubicTo(.48, .13, .09, .34, 0, .43)
    ..close();
  void _icon(
    Canvas canvas,
    _Burst effect,
    Offset center,
    double angle,
    double sx,
    double sy,
    double alpha,
    double p,
  ) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angle * math.pi / 180);
    canvas.scale(sx, sy);
    final glyph = effect.glyph;
    if (glyph != null) {
      if (alpha < 1) {
        canvas.saveLayer(
          const Rect.fromLTWH(-1, -1, 2, 2),
          Paint()..color = Colors.white.withValues(alpha: alpha),
        );
      }
      canvas.scale(1 / effect.side);
      glyph.paint(canvas, Offset(-glyph.width / 2, -glyph.height / 2));
      if (alpha < 1) canvas.restore();
    } else if (effect.key.$2 == PostReaction.love) {
      canvas.drawPath(
        _heart,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xffff7294), Color(0xffee234a), Color(0xffbc143e)],
          ).createShader(_heart.getBounds()),
      );
      canvas.drawArc(
        const Rect.fromLTWH(-.38, -.34, .27, .25),
        3.3,
        1.32,
        false,
        Paint()
          ..color = const Color(0xaaffffff)
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = .05,
      );
    } else {
      for (int i = 0; i < 2; i++) {
        final d = .09 * math.sin(2 * math.pi * p * 850 / (i == 0 ? 240 : 187));
        if (i == 1) {
          canvas.translate(.02, .23);
          canvas.scale(.52, .46);
        }
        final flame = Path()
          ..moveTo(.01, .46)
          ..cubicTo(-.42, .46, -.49, .12, -.27, -.21 + d)
          ..quadraticBezierTo(-.27, -.05, -.17, -.02)
          ..quadraticBezierTo(.02, -.26, -.09 + d, -.5)
          ..quadraticBezierTo(.26, -.36 + d, .22, .02)
          ..quadraticBezierTo(.31, -.02, .31, -.14 + d)
          ..cubicTo(.52, .14, .37, .45, .01, .46)
          ..close();
        canvas.drawPath(
          flame,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: i == 0
                  ? const [Color(0xffffba28), Color(0xffff4431)]
                  : const [Color(0xfffff4a8), Color(0xffffb022)],
            ).createShader(flame.getBounds()),
        );
      }
    }
    canvas.restore();
  }
}

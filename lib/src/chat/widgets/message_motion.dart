import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../desktop/motion_window.dart';
import '../../widgets/atlas_motion.dart';
import '../message_arrivals.dart';

/// One clock per open conversation. The receipts are available only for the
/// layout of the new rows. They never accompany paginated history.
class MessageMotion extends StatefulWidget {
  const MessageMotion({
    super.key,
    required this.scope,
    required this.arrivals,
    required this.receipts,
    required this.accent,
    required this.child,
  });
  final Object? scope;
  final MessageArrivals receipts;
  final Map<String, MessageArrival> arrivals;
  final Widget child;
  final Color accent;
  @override
  State<MessageMotion> createState() => _MessageMotionState();
}

class _MessageMotionState extends State<MessageMotion>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        MotionActivity {
  @override
  void cancelMotion() => _cancel();

  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 429),
    value: 1,
  )..addListener(_checkReceipt);
  final _slot = GlobalKey();
  final _mic = GlobalKey();
  int _epoch = 0;
  bool _off = true;
  Map<String, MessageArrival>? _started;
  bool _local = false;
  Map<String, MessageArrival> _queue = const {};
  Offset? _from;
  Offset? _to;
  Offset? _next;
  double get _ms => 429 * _clock.value;
  double _flightStart = 0;
  double get _flightMs => _ms - _flightStart;
  String? _candidate;
  int _revision = -1;

  void _checkReceipt() {
    final id = _candidate;
    if (id == null || _local || _off) return;
    // The existing animation tick bounds the late-receipt window. No timer,
    // extra frame, storage wait, replay or second entrance for the bubble.
    if (_ms > 120) {
      _candidate = null;
      return;
    }
    if (widget.receipts.takeReceipt(_revision, id)) {
      _local = true;
      _flightStart = _ms;
      _candidate = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _off = AtlasMotion.disabled(context);
    if (_off) _cancel();
  }

  @override
  void didUpdateWidget(MessageMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scope != oldWidget.scope) _cancel();
  }

  void _cancel() {
    _epoch++;
    _queue = const {};
    _local = false;
    _candidate = null;
    _from = _to = _next = null;
    if (!_clock.isCompleted) _clock.value = 1;
  }

  Rect? _bounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    return box.localToGlobal(
          Offset.zero,
          ancestor: context.findRenderObject(),
        ) &
        box.size;
  }

  void _start() {
    final epoch = ++_epoch;
    _queue = widget.arrivals;
    _candidate = null;
    _revision = widget.receipts.revision;
    _flightStart = 0;
    _local = _queue.values.any((item) => item.last);
    // Measure the previous button before the cleared draft restores the mic.
    _from = (_bounds(_slot) ?? _bounds(_mic))?.center;
    _next = _to = null;
    _clock.forward(from: 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || epoch != _epoch) return;
      _queue = const {};
      _next = (_bounds(_slot) ?? _bounds(_mic))?.center;
      _from ??= _next;
    });
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!identical(_started, widget.arrivals)) {
      _started = widget.arrivals;
      if (!_off && MotionWindow.active(context) && widget.arrivals.isNotEmpty) {
        _start();
      }
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        IgnorePointer(
          child: ExcludeSemantics(
            child: AnimatedBuilder(
              animation: _clock,
              builder: (context, _) {
                final origin = _from;
                final target = _to;
                if (origin == null ||
                    target == null ||
                    _flightMs >= 300 ||
                    !_local) {
                  return const SizedBox.shrink();
                }
                final p = AtlasMotion.out.transform(
                  (_flightMs / 245).clamp(0, 1),
                );
                final dx = (target.dx - origin.dx - 10).clamp(-36.0, 12.0);
                final dy = (target.dy - origin.dy - 12).clamp(-98.0, -48.0);
                final point =
                    origin +
                    Offset(
                      AtlasMotion.sample(p, [
                        (0, 0),
                        (.32, 4),
                        (.72, .55 * dx),
                        (1, dx),
                      ]),
                      AtlasMotion.sample(p, [
                        (0, 0),
                        (.32, -24),
                        (.72, .76 * dy),
                        (1, dy),
                      ]),
                    );
                final a = AtlasMotion.sample(p, const [
                  (0, -12),
                  (.32, -69),
                  (.72, -104),
                  (1, -115),
                ]);
                final s = AtlasMotion.sample(p, const [
                  (0, 1),
                  (.32, 1.03),
                  (.72, .84),
                  (1, .38),
                ]);
                final ring = _next ?? origin;
                final q = AtlasMotion.out.transform(_flightMs / 300);
                final radius = 18 + q * 10;
                return Stack(
                  children: [
                    Positioned(
                      left: ring.dx - radius,
                      top: ring.dy - radius,
                      width: radius * 2,
                      height: radius * 2,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            width: 2,
                            color: widget.accent.withValues(
                              alpha: .64 * (1 - q),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (p < 1)
                      Positioned(
                        left: point.dx - 10,
                        top: point.dy - 10,
                        child: Opacity(
                          opacity: AtlasMotion.sample(p, const [
                            (0, 1),
                            (.32, 1),
                            (.72, .94),
                            (1, 0),
                          ]),
                          child: Transform.rotate(
                            angle: a * math.pi / 180,
                            child: Transform.scale(
                              scale: s,
                              child: Icon(
                                Icons.send,
                                key: const ValueKey('atlas.flight'),
                                color: widget.accent,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// The action stays in the same focus/gesture tree even during the bounce.
class SendMotionSlot extends StatelessWidget {
  const SendMotionSlot({
    super.key,
    required this.child,
    this.microphone = false,
  });
  final Widget child;
  final bool microphone;
  @override
  Widget build(BuildContext context) {
    final host = context.findAncestorStateOfType<_MessageMotionState>();
    if (host == null) return child;
    return AnimatedBuilder(
      key: microphone ? host._mic : host._slot,
      animation: host._clock,
      child: child,
      builder: (context, item) {
        final ms = host._flightMs;
        final active = host._local && ms < 300;
        final slot = active
            ? AtlasMotion.sample(AtlasMotion.out.transform(ms / 300), const [
                (0, 1),
                (.23, .86),
                (.62, 1.055),
                (1, 1),
              ])
            : 1.0;
        final q = active
            ? AtlasMotion.out.transform(((ms - 90) / 165).clamp(0, 1))
            : 1.0;
        return Transform.scale(
          scale: slot,
          transformHitTests: false,
          child: Opacity(
            alwaysIncludeSemantics: true,
            opacity: q,
            child: Transform(
              transformHitTests: false,
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..rotateZ((q - 1) * 25 * math.pi / 180)
                ..scaleByDouble(.5 + .5 * q, .5 + .5 * q, 1, 1),
              child: item,
            ),
          ),
        );
      },
    );
  }
}

/// An idle row has neither a ticker nor a listener. The layout and viewport
/// marker always see the final dimensions, including when a group grows.
class ArrivalBubble extends SingleChildRenderObjectWidget {
  const ArrivalBubble({
    super.key,
    required this.id,
    required this.mine,
    required super.child,
  });
  final String? id;
  final bool mine;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _BubbleBox()..bind(context, id, mine);
  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderProxyBox renderObject,
  ) => (renderObject as _BubbleBox).bind(context, id, mine);
}

class _BubbleBox extends RenderProxyBox {
  _MessageMotionState? _host;
  MessageArrival? _item;
  int _epoch = -1;
  String? _id;
  bool _mine = false;

  void bind(BuildContext context, String? id, bool mine) {
    if (id == _id) return;
    _release();
    _id = id;
    if (id == null) return;
    final host = context.findAncestorStateOfType<_MessageMotionState>();
    final item = host?._queue[id];
    if (host == null || item == null) return;
    _host = host;
    _mine = mine;
    _epoch = host._epoch;
    _item = item;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
    host._clock.addListener(_tick);
    if (mine && (item.last || !host._local && host._queue.keys.last == id)) {
      if (!item.last) host._candidate = id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!attached ||
            !hasSize ||
            _host != host ||
            _epoch != host._epoch ||
            !host.mounted) {
          return;
        }
        host._to = localToGlobal(
          size.bottomRight(Offset.zero),
          ancestor: host.context.findRenderObject(),
        );
      });
    }
  }

  void _release() {
    if (_host == null) return;
    _host?._clock.removeListener(_tick);
    _host = null;
    _item = null;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  void _tick() {
    if (_host!._epoch != _epoch || _host!._clock.isCompleted) _release();
    markNeedsPaint();
  }

  @override
  void detach() {
    _release();
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing => _item != null;
  @override
  void paint(PaintingContext context, Offset offset) {
    final item = _item;
    if (item == null) {
      super.paint(context, offset);
      return;
    }
    final local = item.local && _mine;
    final elapsed =
        _host!._ms - (local ? 28 + item.index * 32 : item.index * 26);
    if (elapsed < 0) return;
    final p = AtlasMotion.out.transform(
      (elapsed / (local ? 305 : 205)).clamp(0, 1),
    );
    if (p == 1) {
      super.paint(context, offset);
      return;
    }
    final large = size.height > 125;
    final scale = local
        ? AtlasMotion.sample(p, [
            (0, large ? .956 : .78),
            (.71, large ? 1 : 1.018),
            (1, 1),
          ])
        : .975 + .025 * p;
    final y = local
        ? AtlasMotion.sample(p, const [(0, 16), (.71, -2), (1, 0)])
        : 8 * (1 - p);
    final alpha = local ? p : .25 + .75 * p;
    final x =
        size.width *
        (local
            ? .96
            : _mine
            ? 1
            : 0);
    final transform = Matrix4.identity()
      ..translateByDouble(x * (1 - scale), y + size.height * (1 - scale), 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    context.pushOpacity(offset, (alpha * 255).round(), (canvas, pos) {
      canvas.pushTransform(needsCompositing, pos, transform, super.paint);
    });
  }
}
